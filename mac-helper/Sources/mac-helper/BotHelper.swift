import ApplicationServices
import Foundation

final class BotHelper: WindowCaptureDelegate {
    private static let environment = ProcessInfo.processInfo.environment
    private static let takesMic = environment["BOT_KEEP_MIC"] != "1"
    private static let pressesApp = environment["BOT_CONTROL"] != "0"
    private static let readsApp = pressesApp || KnownApp.current.hasDotPage
    private static let sightingsToJoin = 2
    private static let quietPeak: Float = 0.003
    private static let quietAfterNs: UInt64 = 300_000_000

    private let queue = DispatchQueue(label: "mac-helper.main")
    private let finderQueue = DispatchQueue(label: "mac-helper.finder")
    private let exiting = NSLock()
    private let writer = RecordWriter()
    private let capture: WindowCapture
    private let conversation: Conversation

    private var book = LookBook(for: .current)
    private var roster: [String] = []
    private var sightings: [String: Int] = [:]
    private var picked: String?
    private var dot: (name: String, face: CGRect)?
    private var working: Set<String> = []
    private var calling = false
    private var canCall = false
    private var sentBots: BotsStatus?
    private var sentLooks: [BotLook] = []

    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private var finding = false
    private var refreshing = false
    private var lastLoudAt: UInt64 = 0 // owned by the capture's audio queue

    init() {
        capture = WindowCapture(queue: queue, writer: writer)
        conversation = Conversation(queue: queue, writer: writer)
        capture.delegate = self
    }

    func start() {
        queue.async { [self] in
            if let problem = MicRoute.release() { writer.log(problem) }
            let seesScreen = CGRequestScreenCaptureAccess()
            let ask = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            let worksApp = !BotHelper.readsApp || AXIsProcessTrustedWithOptions(ask)
            writer.status(Status(needs: !seesScreen ? "Screen Recording" : !worksApp ? "Accessibility" : nil))
            sendBots()
            guard seesScreen else {
                return writer.log("Screen Recording is not granted. Grant it in System Settings, then restart the helper.")
            }
            if BotHelper.takesMic, let problem = MicRoute.engage() { writer.log(problem) }
            capture.start()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500), leeway: .milliseconds(100))
            timer.setEventHandler { [self] in tick() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Several things can end the helper at once. The first one does it, and the others wait here for the exit.
    func leave(_ code: Int32) -> Never {
        exiting.lock()
        conversation.close()
        MicRoute.release()
        exit(code)
    }

    func handle(_ command: Command) {
        queue.async { [self] in
            if case .pick(let name) = command {
                guard roster.contains(name) else { return }
                picked = name
                return sendBots()
            }
            guard BotHelper.pressesApp, case .act(let action, let picture) = command else { return }
            switch action {
            case .callStart: if let picked { conversation.startCall(with: picked) }
            case .callEnd: conversation.endCall()
            case .callShow: if KnownApp.current.takesPictures, calling, let picked, let picture { conversation.showInCall(picture, to: picked) }
            case .messageStart, .messageShow: if let picked { conversation.startMessage(to: picked, about: picture) }
            case .messageSend: conversation.sendMessage()
            case .messageCancel: conversation.cancelMessage()
            }
        }
    }

    func captureStarted() {
        if BotHelper.readsApp { conversation.appFound() }
    }

    func captureTook(first: Bool) {
        if first || capture.isSlow { find() }
    }

    func captureFailed() {
        DispatchQueue.global().async { [self] in leave(1) }
    }

    func captureHeard(_ samples: UnsafeBufferPointer<Float32>) {
        let now = DispatchTime.now().uptimeNanoseconds
        if samples.contains(where: { abs($0) > BotHelper.quietPeak }) { lastLoudAt = now }
        guard now - lastLoudAt < BotHelper.quietAfterNs else { return }
        writer.audio(samples.map { Int16(max(-1, min(1, $0)) * 32767) }.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    private func tick() {
        ticks += 1
        if BotHelper.readsApp, calling || conversation.isMoving || ticks % 4 == 0 { readPage() }
        if ticks % 3 == 0 {
            capture.follow(slowly: book.isSettled(for: roster))
            if !capture.isSlow { find() }
        }
    }

    private func readPage() {
        guard !refreshing else { return }
        refreshing = true
        conversation.refresh { [self] page in
            refreshing = false
            if let page {
                dot = page.face.flatMap { face in face.width > 8 ? page.openChat.map { ($0, face) } : nil }
                if let dot, roster != [dot.name] { (roster, picked) = ([dot.name], dot.name) }
                calling = page.callIsOpen
                working = Set(roster.filter { page.entry(named: $0)?.title.normalized.hasSuffix("working") ?? false })
            }
            canCall = BotHelper.pressesApp && page.map { $0.callIsOpen || $0.button(KnownApp.current.startCall) != nil } ?? false
            sendBots()
        }
    }

    private func find() {
        guard !finding, let shot = capture.shot else { return }
        finding = true
        let dot = dot, isDotPage = KnownApp.current.hasDotPage
        finderQueue.async { [self] in
            let found = isDotPage
                ? dot.flatMap { dot in BotFinder.background(around: dot.face, in: shot).map { [FoundBot(name: dot.name, rect: dot.face, background: $0)] } } ?? []
                : BotFinder.find(in: shot)
            let looks = found.map { BotLook.measured($0, in: shot, mayBeDressed: isDotPage) }
            queue.async { [self] in
                finding = false
                guard capture.isCurrent(shot) else { return }
                for (bot, look) in zip(found, looks) {
                    sightings[bot.name, default: 0] += 1
                    if !roster.contains(bot.name), sightings[bot.name]! >= BotHelper.sightingsToJoin { roster.append(bot.name) }
                    book.add(look, of: bot.name, scale: Double(shot.displayScale))
                }
                picked = picked ?? roster.first
                sendBots()
                sendLooks()
            }
        }
    }

    private func sendBots() {
        let now = BotsStatus(app: capture.appName, names: roster, picked: picked.flatMap(roster.firstIndex(of:)) ?? -1, working: roster.map(working.contains),
                             calling: calling, canCall: canCall, canShow: canCall && KnownApp.current.takesPictures, handsOff: !BotHelper.pressesApp)
        guard now != sentBots else { return }
        sentBots = now
        writer.bots(now)
    }

    private func sendLooks() {
        let now = book.looks(of: roster)
        guard now != sentLooks else { return }
        sentLooks = now
        writer.looks(now)
        book.save()
    }
}
