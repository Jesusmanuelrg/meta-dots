import ApplicationServices
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Watches the window of the bots app, wherever it is, and tells the glasses which bots there are and
/// what each one's character looks like, so that they can draw it themselves. Sends what the app plays.
/// Unless BOT_CONTROL=0 it also calls and messages the bot the wearer picked.
final class BotHelper: NSObject, SCStreamOutput, SCStreamDelegate {
    /// BOT_KEEP_MIC=1 leaves the Mac's input alone, for runs that only look.
    private static let takesMic = ProcessInfo.processInfo.environment["BOT_KEEP_MIC"] != "1"
    /// The glasses act in the app: open a bot's chat, call it, dictate a message to it and send it.
    /// With BOT_CONTROL=0 the helper presses nothing in the app.
    private static let pressesApp = ProcessInfo.processInfo.environment["BOT_CONTROL"] != "0"
    /// ChatGPT's one bot is found through Accessibility, Grok Bot's in the picture.
    private static let readsApp = pressesApp || BotApp.isChatGPT
    /// The voice chat or dictation this helper started in the app. Written on `appQueue` only.
    /// closing: asked to end, and pressed again at every look until the app shows it gone.
    enum Voice { case none, open, closing }
    private(set) static var voice = Voice.none
    /// A picture this helper put in the message box is still there. Written on `appQueue` only.
    private static var attached = false
    /// Only ChatGPT was tried with pictures.
    private static let canShow = pressesApp && BotApp.isChatGPT
    /// Goes with a picture the wearer said nothing about.
    private static let pictureCaption = "This is what I see right now."

    /// What a helper that leaves owes the Mac: its own call or dictation ended, and the input device put back.
    static func leave() {
        if voice != .none { BotApp.endVoice() }
        if attached, let look = BotApp.look() { BotApp.clearMessageBox(in: look) }
        BotApp.letSleep()
        MicRoute.release()
    }

    private static let replyLimit = 6000 // characters
    private static let threadLimit = 30 // lines
    private static let sampleRate = 24_000 // APP_AUDIO in protocol.ts
    /// The picture is only read, to find and measure the bots. Once that is done it is looked at now and then, for a
    /// character the owner has changed.
    private static let secondsPerFrame = 0.5
    private static let secondsPerFrameSettled = 10.0
    private static let sightingsToJoin = 2 // a name read once may be a misreading
    private static let triesToSettle = 4
    private static let quietPeak: Float = 0.003
    private static let quietAfterNs: UInt64 = 300_000_000

    private let queue = DispatchQueue(label: "mac-helper.main")
    private let finderQueue = DispatchQueue(label: "mac-helper.finder")
    private let audioQueue = DispatchQueue(label: "mac-helper.audio")
    /// The app answers Accessibility when it gets to it, so it has a queue of its own.
    private let appQueue = DispatchQueue(label: "mac-helper.app")
    private let writer = RecordWriter()

    private var stream: SCStream?
    private var windowID: CGWindowID = 0
    private var windowSizePoints = CGSize.zero
    private var pixelScale: CGFloat = 1
    private var appName = ""
    private var windowMisses = 0
    private var lastBuffer: CVPixelBuffer?
    private var finding = false

    /// Every bot seen since the start, in the order first seen. The list in the app reorders itself, and an index
    /// the glasses hold must keep its meaning.
    private var roster: [String] = []
    private var sightings: [String: Int] = [:]
    private var looks: [String: LookCache.Kept] = [:]
    /// The last measurement of each bot. A look counts once two in a row agree: one alone may have caught a blink.
    private var measured: [String: BotLook] = [:]
    private var tries: [String: Int] = [:]
    private var looksSettled: Set<String> = []
    private var settled: Bool { !roster.isEmpty && looksSettled.isSuperset(of: roster) }
    private var slowFrames = false
    /// ChatGPT's one bot, as its page describes it, with where its picture is in the window. nil while another page is open.
    private var dot: (name: String, face: CGRect)?
    private var picked: String?
    private var working: Set<String> = []
    private var calling = false
    private var canCall = false
    private var refreshing = false
    private var errand = 0 // counts calls and messages, so that a dropped one reports nothing
    private var chat = ChatStatus(state: "idle", bot: "", heard: "", reply: "")
    private var sentBots: BotsStatus?
    private var sentLooks: [BotLook] = []

    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private var lastLoudAt: UInt64 = 0

    func start() {
        // Listing windows asserts in a process that has not talked to the window server yet. Asking for a display does that.
        _ = CGMainDisplayID()
        queue.async { [self] in
            // A helper that died left the input on the virtual microphone.
            if let problem = MicRoute.release() { writer.log(problem) }
            // Each asks the owner when it is missing.
            let seesScreen = CGRequestScreenCaptureAccess()
            let ask = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            let worksApp = !BotHelper.readsApp || AXIsProcessTrustedWithOptions(ask)
            writer.status(Status(needs: !seesScreen ? "Screen Recording" : !worksApp ? "Accessibility" : nil))
            for kept in LookCache.read() {
                looks[kept.look.name] = kept
            }
            sendBots()
            writer.chat(chat)
            guard seesScreen else {
                return writer.log("Screen Recording is not granted. Grant it in System Settings, then restart the helper.")
            }
            // The app's voice chat listens to the Mac's input, so that is the virtual microphone while this runs.
            if BotHelper.takesMic, let problem = MicRoute.engage() { writer.log(problem) }
            findWindow()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500), leeway: .milliseconds(100))
            timer.setEventHandler { [self] in tick() }
            timer.resume()
            self.timer = timer
        }
    }

    func handle(line: String) {
        guard let command = Command(line: line) else { return }
        queue.async { [self] in
            switch command {
            case .pick(let name):
                guard roster.contains(name) else { return }
                picked = name
                sendBots()
            case .act(.callStart, _): startCall()
            case .act(.callEnd, _): endCall()
            case .act(.callShow, let picture): showInCall(picture)
            case .act(.messageStart, _): startMessage(withPicture: false, nil)
            case .act(.messageShow, let picture): startMessage(withPicture: true, picture)
            case .act(.messageSend, _): sendMessage()
            case .act(.messageCancel, _): cancelMessage()
            }
        }
    }

    // MARK: The window

    private func findWindow() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [self] content, error in
            queue.async { [self] in
                let window = content?.windows
                    .filter { $0.owningApplication?.bundleIdentifier == BotApp.bundleID && $0.windowLayer == 0 && !($0.title ?? "").isEmpty && $0.frame.height > 200 }
                    .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
                guard let window else {
                    windowMisses += 1
                    if windowMisses % 15 == 1 { writer.log("no window of \(BotApp.bundleID) to capture\(error.map { ": \($0.localizedDescription)" } ?? ""). Looking again.") }
                    return queue.asyncAfter(deadline: .now() + 2) { [self] in findWindow() }
                }
                appName = window.owningApplication?.applicationName ?? ""
                if BotHelper.readsApp { appQueue.async { BotApp.wake() } }
                startStream(window)
            }
        }
    }

    private func configuration() -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = Int(windowSizePoints.width * pixelScale) & ~1
        config.height = Int(windowSizePoints.height * pixelScale) & ~1
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.minimumFrameInterval = CMTime(seconds: slowFrames ? BotHelper.secondsPerFrameSettled : BotHelper.secondsPerFrame, preferredTimescale: 600)
        config.showsCursor = false
        config.queueDepth = 3
        config.capturesAudio = true
        config.sampleRate = BotHelper.sampleRate
        config.channelCount = 1
        return config
    }

    private func startStream(_ window: SCWindow) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        windowID = window.windowID
        windowSizePoints = window.frame.size
        pixelScale = CGFloat(filter.pointPixelScale)
        let stream = SCStream(filter: filter, configuration: configuration(), delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        } catch {
            return writer.log("could not attach to the capture stream: \(error.localizedDescription)")
        }
        self.stream = stream
        stream.startCapture { [self] error in
            if let error { writer.log("capture did not start: \(error.localizedDescription)") }
        }
        writer.log("capturing the window of \(appName), \(Int(windowSizePoints.width))x\(Int(windowSizePoints.height)) points at \(pixelScale)x")
    }

    /// The capture is set up for the window's size and for the pixels per point of the display it is on. A window
    /// that was resized, or dragged to a display with another pixel density, would be scaled into the old picture,
    /// and every position in it would be wrong.
    private func followWindow() {
        guard let stream, let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[CFString: Any]])?.first,
              let bounds = (info[kCGWindowBounds] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }), bounds.width > 0 else { return }
        var display = CGDirectDisplayID(0)
        var found: UInt32 = 0
        var scale = pixelScale
        if CGGetDisplaysWithPoint(CGPoint(x: bounds.midX, y: bounds.midY), 1, &display, &found) == .success, found > 0,
           let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 {
            scale = CGFloat(mode.pixelWidth) / CGFloat(mode.width)
        }
        guard bounds.size != windowSizePoints || scale != pixelScale || slowFrames != settled else { return }
        slowFrames = settled
        if bounds.size != windowSizePoints || scale != pixelScale {
            windowSizePoints = bounds.size
            pixelScale = scale
            lastBuffer = nil
            writer.log("the window is now \(Int(windowSizePoints.width))x\(Int(windowSizePoints.height)) points at \(pixelScale)x")
        }
        stream.updateConfiguration(configuration()) { [self] error in
            if let error { writer.log("capture update failed: \(error.localizedDescription)") }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio { return audio(sampleBuffer) }
        guard sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let first = lastBuffer == nil
        lastBuffer = pixelBuffer
        if first || slowFrames { find() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        writer.log("capture stopped: \(error.localizedDescription)")
        BotHelper.leave()
        exit(1)
    }

    // MARK: The bots

    private func tick() {
        ticks += 1
        refreshApp()
        if ticks % 3 == 0 {
            followWindow()
            if !slowFrames { find() }
        }
    }

    /// Finds the bots in the last picture and measures them.
    private func find() {
        guard !finding, let buffer = lastBuffer else { return }
        finding = true
        let size = windowSizePoints, scale = Double(pixelScale), dot = dot
        finderQueue.async { [self] in
            var found: [FoundBot] = []
            if !BotApp.isChatGPT {
                found = BotFinder.find(in: buffer, windowSize: size)
            } else if let dot, let background = BotFinder.background(around: dot.face, in: buffer, windowSize: size) {
                found = [FoundBot(name: dot.name, rect: dot.face, background: background)]
            }
            let taken = found.map { ($0.name, BotLooks.look(of: $0, in: buffer, windowSize: size, dressed: BotApp.isChatGPT)) }
            queue.async { [self] in
                finding = false
                guard size == windowSizePoints, scale == Double(pixelScale) else { return }
                for bot in found where !roster.contains(bot.name) {
                    sightings[bot.name, default: 0] += 1
                    if sightings[bot.name]! >= BotHelper.sightingsToJoin { roster.append(bot.name) }
                }
                for (name, look) in taken { take(look, of: name, scale: scale) }
                if picked == nil { picked = roster.first }
                sendBots()
                let now = roster.compactMap { looks[$0]?.look }
                if now != sentLooks {
                    sentLooks = now
                    writer.looks(now)
                    LookCache.write(Array(looks.values))
                }
            }
        }
    }

    private func take(_ look: BotLook?, of name: String, scale: Double) {
        tries[name, default: 0] += 1
        let givenUp = tries[name]! >= BotHelper.triesToSettle
        guard let look else {
            guard givenUp else { return }
            if looks[name] == nil { looks[name] = LookCache.Kept(look: BotLooks.plain(name), scale: 0) }
            looksSettled.insert(name)
            return
        }
        let last = measured.updateValue(look, forKey: name)
        let agrees = last.map(look.isLike) ?? false
        guard let kept = looks[name] else {
            looks[name] = LookCache.Kept(look: look, scale: scale)
            return
        }
        guard agrees else {
            // A moving character never agrees with itself. It is looked at again with the next slow frames.
            if givenUp { looksSettled.insert(name) } else { looksSettled.remove(name) }
            return
        }
        // A look without two eyes, or taken at fewer pixels per point, is the poorer one unless the body has changed.
        let asGood = (look.eyes.count == 2 || look.skin != nil) && scale >= kept.scale
        if asGood ? scale > kept.scale || !look.isLike(kept.look) : look.clearlyDiffers(from: kept.look, by: 2) {
            looks[name] = LookCache.Kept(look: look, scale: scale)
        }
        tries[name] = 0
        looksSettled.insert(name)
    }

    private func sendBots() {
        let now = BotsStatus(app: stream == nil ? "" : appName, names: roster, picked: picked.flatMap(roster.firstIndex(of:)) ?? -1,
                             working: roster.map(working.contains), calling: calling, canCall: canCall, canShow: canCall && BotHelper.canShow)
        guard now != sentBots else { return }
        sentBots = now
        writer.bots(now)
    }

    // MARK: The app

    /// Whether a call is open, which bots work, what the app has heard of a message, and what the bot has answered.
    /// Asked twice a second while a call or a message is going on, and every two seconds otherwise: each look makes
    /// the app describe its window.
    private func refreshApp() {
        guard BotHelper.readsApp, !refreshing, calling || BotHelper.voice == .closing || !["idle", "replied", "failed"].contains(chat.state) || ticks % 4 == 0 else { return }
        refreshing = true
        let was = chat, names = roster
        appQueue.async { [self] in
            guard let look = BotApp.look() else {
                return queue.async { [self] in
                    refreshing = false
                    canCall = false
                    sendBots()
                }
            }
            let open = look.callIsOpen
            let reachable = open || look.button(BotApp.startCall) != nil
            if open || look.button(BotApp.endDictation) != nil {
                if BotHelper.voice == .closing { BotApp.endVoice() }
            } else if reachable {
                BotHelper.voice = .none
            }
            let busy = Set(names.filter { look.entry(named: $0).map { BotApp.normalized($0.title).hasSuffix("working") } ?? false })
            var now = was
            if was.state != "idle", look.has(open: was.bot) {
                let thread = BotApp.thread(in: look, with: was.bot)
                now.thread = Array(thread.suffix(BotHelper.threadLimit))
                if was.state == "listening" { now.heard = look.draft }
                if was.state == "waiting" || was.state == "replied", let reply = BotApp.reply(to: was.heard, in: thread), !reply.isEmpty {
                    now.reply = String(reply.prefix(BotHelper.replyLimit))
                    now.state = look.busy ? "waiting" : "replied"
                }
            }
            queue.async { [self] in
                refreshing = false
                dot = look.face.flatMap { face in face.width > 8 ? look.openChat.map { ($0, face) } : nil }
                // Its owner can give it another name at any time.
                if let dot, roster != [dot.name] { (roster, picked) = ([dot.name], dot.name) }
                calling = open
                canCall = reachable && BotHelper.pressesApp
                working = busy
                sendBots()
                if chat == was { setChat(now) }
            }
        }
    }

    private func setChat(_ now: ChatStatus) {
        guard now != chat else { return }
        chat = now
        writer.chat(now)
    }

    /// Starts a message, a picture in a call, or a call. What an earlier one still has to report no longer counts.
    private func begin(_ now: ChatStatus) -> Int {
        errand += 1
        setChat(now)
        return errand
    }

    private func report(_ now: ChatStatus, for mine: Int) {
        queue.async { [self] in if errand == mine { setChat(now) } }
    }

    private func fail(_ problem: String, with bot: String, for mine: Int) {
        writer.log(problem)
        report(ChatStatus(state: "failed", bot: bot, heard: "", reply: problem), for: mine)
    }

    /// Makes the chat of `bot` the open one. Runs on `appQueue`. nil, with the reason logged, when that failed.
    private func openChat(of bot: String) -> BotApp.Look? {
        guard var look = BotApp.look() else {
            writer.log("the app cannot be read. Grant Accessibility to whatever starts the bridge.")
            return nil
        }
        if look.has(open: bot) { return look }
        guard let entry = look.entry(named: bot) else {
            writer.log("no entry for \(bot) to open")
            return nil
        }
        BotApp.press(entry)
        // A window that is not in view answers slowly.
        for _ in 0..<15 {
            Thread.sleep(forTimeInterval: 0.4)
            look = BotApp.look() ?? look
            if look.has(open: bot) { return look }
        }
        writer.log("the chat of \(bot) did not open. Open is \(look.openChat ?? "nothing readable"), pressed \(entry.title)")
        return nil
    }

    private func startCall() {
        guard BotHelper.pressesApp, let bot = picked else { return }
        let mine = begin(ChatStatus(state: "idle", bot: bot, heard: "", reply: ""))
        appQueue.async { [self] in
            if BotApp.look()?.callIsOpen == true { return }
            guard let look = openChat(of: bot) else { return fail("Could not open the chat of \(bot)", with: bot, for: mine) }
            guard let start = look.button(BotApp.startCall), BotApp.press(start) else { return fail("\(bot) cannot be called now", with: bot, for: mine) }
            BotHelper.voice = .open
            // The app can put another bot's chat in front by itself, and the call then opens there. While a call's own
            // chat is open the app shows no name over it. With another chat open it names the call's bot on a button.
            for _ in 0..<20 {
                Thread.sleep(forTimeInterval: 0.4)
                guard let now = BotApp.look(), now.callIsOpen else { continue }
                let elsewhere = now.buttons.first { $0.title.hasPrefix(BotApp.backToCall) }?.title
                let wrong = elsewhere.map { !BotApp.normalized($0).hasSuffix(BotApp.normalized(bot)) } ?? (now.openChat != nil && !now.has(open: bot))
                if !wrong { return }
                BotHelper.voice = .closing
                BotApp.endVoice()
                return fail("The call opened with another bot than \(bot) and was ended", with: bot, for: mine)
            }
            BotHelper.voice = .closing
            fail("The call did not open", with: bot, for: mine)
        }
    }

    private func endCall() {
        guard BotHelper.pressesApp else { return }
        appQueue.async {
            guard BotHelper.voice == .open else { return }
            BotHelper.voice = .closing
            BotApp.endVoice()
        }
    }

    /// Sends a picture to the bot of the open call, as a message in its chat.
    private func showInCall(_ picture: Data?) {
        guard BotHelper.canShow, calling, let bot = picked else { return }
        let mine = begin(ChatStatus(state: "sending", bot: bot, heard: BotHelper.pictureCaption, reply: ""))
        appQueue.async { [self] in
            guard BotHelper.voice == .open, let look = BotApp.look(), look.has(open: bot) else { return fail("The chat of \(bot) is not open", with: bot, for: mine) }
            if let problem = attach(picture, in: look, of: bot) { return fail(problem, with: bot, for: mine) }
            if let box = BotApp.look()?.messageBox { BotApp.write(BotHelper.pictureCaption, in: box) }
            guard BotApp.sendWithPicture() else {
                clearMessageBox()
                return fail("The picture could not be sent", with: bot, for: mine)
            }
            BotHelper.attached = false
            report(ChatStatus(state: "waiting", bot: bot, heard: BotHelper.pictureCaption, reply: ""), for: mine)
        }
    }

    /// Runs on `appQueue`. Says what went wrong, or nil. A draft or a file of the owner's in the message box stays theirs.
    private func attach(_ picture: Data?, in look: BotApp.Look, of bot: String) -> String? {
        guard let picture else { return "The picture could not be read" }
        guard look.draft.isEmpty, look.attachments.isEmpty else { return "\(bot) has a draft in its message box" }
        BotHelper.attached = true
        if BotApp.attach(picture, in: look) { return nil }
        clearMessageBox()
        return "The app did not take the picture"
    }

    private func clearMessageBox() {
        if let look = BotApp.look() { BotApp.clearMessageBox(in: look) }
        BotHelper.attached = false
    }

    private func startMessage(withPicture: Bool, _ picture: Data?) {
        guard BotHelper.pressesApp, let bot = picked, chat.state != "sending" else { return }
        let mine = begin(ChatStatus(state: "opening", bot: bot, heard: "", reply: ""))
        appQueue.async { [self] in
            guard let look = openChat(of: bot) else { return fail("Could not open the chat of \(bot)", with: bot, for: mine) }
            // Dictation adds to what is in the box, and a cancelled message empties it. A draft of the owner's stays theirs.
            guard look.draft.isEmpty, look.attachments.isEmpty else { return fail("\(bot) has a draft in its message box", with: bot, for: mine) }
            guard !look.callIsOpen else { return fail("A call is open", with: bot, for: mine) }
            if withPicture, let problem = attach(picture, in: look, of: bot) { return fail(problem, with: bot, for: mine) }
            guard let start = look.button(BotApp.startDictation), BotApp.press(start) else {
                if withPicture { clearMessageBox() }
                return fail("No dictation in the app", with: bot, for: mine)
            }
            BotHelper.voice = .open
            // What the wearer says before the app listens is lost, so they are told when it does.
            for _ in 0..<15 where BotApp.look()?.button(BotApp.endDictation) == nil { Thread.sleep(forTimeInterval: 0.2) }
            queue.async { [self] in if errand == mine, chat.state == "opening" { setChat(ChatStatus(state: "listening", bot: bot, heard: "", reply: "")) } }
        }
    }

    private func sendMessage() {
        guard BotHelper.pressesApp, ["opening", "listening"].contains(chat.state) else { return }
        let bot = chat.bot, thread = chat.thread
        let mine = begin(ChatStatus(state: "sending", bot: bot, heard: chat.heard, reply: "", thread: thread))
        appQueue.async { [self] in
            guard BotHelper.voice == .open else { return fail("The message could not be started", with: bot, for: mine) }
            // From here the dictation is pressed shut at every look until the app shows it gone, also if this gives up.
            BotHelper.voice = .closing
            // The app writes the last words after the dictation ends, and late when its window is not in view.
            var draft = "", same = 0, settled: BotApp.Look?
            let until = Date(timeIntervalSinceNow: BotHelper.attached ? 6 : 20)
            while settled == nil, Date() < until {
                if let look = BotApp.look() {
                    if let stop = look.button(BotApp.endDictation) {
                        BotApp.press(stop)
                        Thread.sleep(forTimeInterval: 0.3)
                    } else if !look.draft.isEmpty {
                        same = look.draft == draft ? same + 1 : 0
                        draft = look.draft
                        if same == 3 { settled = look }
                    }
                }
                Thread.sleep(forTimeInterval: 0.15)
            }
            // A picture can go without a word about it.
            if settled == nil, BotHelper.attached, let look = BotApp.look(), let box = look.messageBox {
                draft = BotHelper.pictureCaption
                BotApp.write(draft, in: box)
                settled = look
            }
            guard let look = settled else { return fail("Nothing was heard", with: bot, for: mine) }
            guard look.has(open: bot) else { return fail("The chat of \(bot) is no longer open, so nothing was sent", with: bot, for: mine) }
            // Dropped in the meantime: cancelMessage empties the box.
            guard queue.sync(execute: { errand == mine }) else { return }
            if BotHelper.attached {
                guard BotApp.sendWithPicture() else {
                    clearMessageBox()
                    return fail("The picture could not be sent", with: bot, for: mine)
                }
                BotHelper.attached = false
            } else {
                guard let send = look.button(BotApp.send), BotApp.press(send) else { return fail("No button to send the message", with: bot, for: mine) }
            }
            report(ChatStatus(state: "waiting", bot: bot, heard: draft, reply: "", thread: thread), for: mine)
        }
    }

    private func cancelMessage() {
        guard BotHelper.pressesApp else { return }
        let was = chat
        _ = begin(ChatStatus(state: "idle", bot: was.bot, heard: "", reply: ""))
        guard ["opening", "listening", "sending"].contains(was.state) else { return }
        appQueue.async { [self] in
            // Sent before this ran, or never started.
            guard BotHelper.voice != .none else { return }
            BotHelper.voice = .closing
            if let look = BotApp.look(), let stop = look.button(BotApp.dropDictation) ?? look.button(BotApp.endDictation) { BotApp.press(stop) }
            Thread.sleep(forTimeInterval: 1.5)
            if BotApp.look()?.has(open: was.bot) == true { clearMessageBox() }
        }
    }

    // MARK: Sound

    /// What the app plays, as 16 bit samples in the Mac's byte order, which is the little endian the glasses expect.
    /// Silence is not sent, so the glasses play nothing between answers.
    private func audio(_ sampleBuffer: CMSampleBuffer) {
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let samples = list.first.map({ UnsafeBufferPointer<Float32>($0) }), !samples.isEmpty else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            if samples.contains(where: { abs($0) > BotHelper.quietPeak }) { lastLoudAt = now }
            guard now - lastLoudAt < BotHelper.quietAfterNs else { return }
            writer.audio(samples.map { Int16(max(-1, min(1, $0)) * 32767) }.withUnsafeBufferPointer { Data(buffer: $0) })
        }
    }
}
