import Foundation
import os

/// Everything here is called on `queue`, which also owns `chat`. What takes time in the app runs on `appQueue`, one
/// errand after another.
final class Conversation {
    private struct Refusal: Error { let words: String }
    private struct Leaving: Error {}
    private enum Voice { case none, open, closing }

    private static let pictureCaption = "This is what I see right now."
    private static let longestReply = 6000
    private static let longestThread = 30

    private let queue: DispatchQueue
    private let appQueue = DispatchQueue(label: "mac-helper.app")
    private let writer: RecordWriter
    private let leaving = OSAllocatedUnfairLock(initialState: false)

    private var chat = ChatStatus(state: .idle, bot: "")
    private var latestErrand = 0
    private var isClosingVoice = false // `voice` as it was after the last errand

    // Owned by appQueue.
    private var voice = Voice.none // a call or a dictation that was started here
    private var pictureIn: String? // the bot whose message box holds a picture put there
    private var askedForPage = false

    init(queue: DispatchQueue, writer: RecordWriter) {
        (self.queue, self.writer) = (queue, writer)
        writer.chat(chat)
    }

    var isMoving: Bool { isClosingVoice || ![.idle, .replied, .failed].contains(chat.state) }

    func appFound() {
        appQueue.async { [self] in if AppPage.request() { askedForPage = true } }
    }

    /// Leaves the app as it was found. It waits for the errand that is running, which stops at its next look at the app.
    func close() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        leaving.withLock { $0 = true }
        appQueue.sync {
            if voice != .none { endVoice() }
            if let bot = pictureIn { clearMessageBox(of: bot) }
            if askedForPage { AppPage.withdrawRequest() }
        }
    }

    func refresh(then: @escaping (AppPage?) -> Void) {
        let was = chat
        appQueue.async { [self] in
            let page = try? self.page()
            if let page { settleVoice(page) }
            let now = page.map { followed(was, on: $0) } ?? was
            let isClosing = voice == .closing
            queue.async { [self] in
                isClosingVoice = isClosing
                then(page)
                if chat == was { set(now) }
            }
        }
    }

    func startCall(with bot: String) {
        run(ChatStatus(state: .idle, bot: bot)) { [self] _ in
            if try page()?.callIsOpen == true {
                if voice == .closing { throw Refusal(words: "The last call is still ending") }
                return nil
            }
            guard let start = try openChat(of: bot).button(KnownApp.current.startCall), start.element.press() else { throw Refusal(words: "\(bot) cannot be called now") }
            voice = .open
            // The app can put another bot's chat in front by itself, and the call then opens there. While a call's own
            // chat is open the app shows no name over it. With another chat open it names the call's bot on a button.
            for _ in 0..<20 {
                Thread.sleep(forTimeInterval: 0.4)
                guard let now = try page(), now.callIsOpen else { continue }
                let isWrong = now.backToCall.map { !$0.title.normalized.hasSuffix(bot.normalized) } ?? (now.openChat != nil && !now.has(open: bot))
                guard isWrong else { return nil }
                voice = .closing
                endVoice()
                throw Refusal(words: "The call opened with another bot than \(bot) and was ended")
            }
            voice = .closing
            throw Refusal(words: "The call did not open")
        }
    }

    func endCall() {
        appQueue.async { [self] in
            guard voice == .open else { return }
            voice = .closing
            endVoice()
        }
    }

    func showInCall(_ picture: Data, to bot: String) {
        run(ChatStatus(state: .sending, bot: bot, heard: Conversation.pictureCaption)) { [self] _ in
            guard voice == .open, let page = try page(), page.has(open: bot) else { throw Refusal(words: "The chat of \(bot) is not open") }
            try attach(picture, on: page, to: bot)
            try self.page()?.write(Conversation.pictureCaption)
            try sendPicture(to: bot)
            return ChatStatus(state: .waiting, bot: bot, heard: Conversation.pictureCaption)
        }
    }

    func startMessage(to bot: String, about picture: Data?) {
        guard chat.state != .sending else { return }
        run(ChatStatus(state: .opening, bot: bot)) { [self] _ in
            let page = try openChat(of: bot)
            // Dictation adds to what is in the box, and a cancelled message empties it. A draft of the owner's stays theirs.
            try refuseDraft(on: page, of: bot)
            guard !page.callIsOpen else { throw Refusal(words: "A call is open") }
            if let picture { try attach(picture, on: page, to: bot) }
            guard let start = page.button(KnownApp.current.startDictation), start.element.press() else {
                if picture != nil { clearMessageBox(of: bot) }
                throw Refusal(words: "No dictation in the app")
            }
            voice = .open
            for _ in 0..<15 {
                if try self.page()?.button(KnownApp.endDictation) != nil { break }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return ChatStatus(state: .listening, bot: bot)
        }
    }

    func sendMessage() {
        guard [.opening, .listening].contains(chat.state) else { return }
        let bot = chat.bot, thread = chat.thread
        run(ChatStatus(state: .sending, bot: bot, heard: chat.heard, thread: thread)) { [self] isLatest in
            guard voice == .open else { throw Refusal(words: "The message could not be started") }
            voice = .closing
            guard let page = try endDictation() else { throw Refusal(words: "Nothing was heard") }
            guard page.has(open: bot) else { throw Refusal(words: "The chat of \(bot) is no longer open, so nothing was sent") }
            guard isLatest() else { return nil }
            var heard = page.draft
            if pictureIn != nil {
                if heard.isEmpty {
                    heard = Conversation.pictureCaption
                    page.write(heard)
                }
                try sendPicture(to: bot)
            } else {
                guard let send = page.button(KnownApp.current.send), send.element.press() else { throw Refusal(words: "No button to send the message") }
            }
            return ChatStatus(state: .waiting, bot: bot, heard: heard, thread: thread)
        }
    }

    func cancelMessage() {
        let was = chat
        run(ChatStatus(state: .idle, bot: was.bot)) { [self] _ in
            guard [.opening, .listening, .sending].contains(was.state), voice != .none else { return nil }
            voice = .closing
            if let page = try page() { (page.button(KnownApp.dropDictation) ?? page.button(KnownApp.endDictation))?.element.press() }
            Thread.sleep(forTimeInterval: 1.5)
            clearMessageBox(of: was.bot)
            return nil
        }
    }

    private func set(_ now: ChatStatus) {
        guard now != chat else { return }
        chat = now
        writer.chat(now)
    }

    /// Shows `first`, then what the steps come to, unless something newer began meanwhile. `isLatest` tells the steps.
    private func run(_ first: ChatStatus, steps: @escaping (_ isLatest: () -> Bool) throws -> ChatStatus?) {
        latestErrand += 1
        let errand = latestErrand
        set(first)
        appQueue.async { [self] in
            var end: ChatStatus?
            do {
                end = try steps { queue.sync { errand == latestErrand } }
            } catch let refusal as Refusal {
                writer.log(refusal.words)
                end = ChatStatus(state: .failed, bot: first.bot, reply: refusal.words)
            } catch {
                return
            }
            let isClosing = voice == .closing
            queue.async { [self] in
                isClosingVoice = isClosing
                if let end, errand == latestErrand { set(end) }
            }
        }
    }
}

/// The steps. All run on `appQueue`.
private extension Conversation {
    func page() throws -> AppPage? {
        if leaving.withLock({ $0 }) { throw Leaving() }
        return AppPage.read()
    }

    func settleVoice(_ page: AppPage) {
        if page.callIsOpen || page.button(KnownApp.endDictation) != nil {
            if voice == .closing { endVoice() }
        } else if page.button(KnownApp.current.startCall) != nil {
            voice = .none
        }
    }

    func followed(_ was: ChatStatus, on page: AppPage) -> ChatStatus {
        guard was.state != .idle, page.has(open: was.bot) else { return was }
        let thread = page.thread(with: was.bot)
        var now = was
        now.thread = Array(thread.suffix(Conversation.longestThread))
        if was.state == .listening { now.heard = page.draft }
        if [.waiting, .replied].contains(was.state), let reply = thread.reply(to: was.heard), !reply.isEmpty {
            now.reply = String(reply.prefix(Conversation.longestReply))
            now.state = page.isBusy ? .waiting : .replied
        }
        return now
    }

    func openChat(of bot: String) throws -> AppPage {
        let refusal = Refusal(words: "Could not open the chat of \(bot)")
        guard var page = try page() else {
            writer.log("the app cannot be read. Grant Accessibility to whatever starts the bridge.")
            throw refusal
        }
        if page.has(open: bot) { return page }
        guard let entry = page.entry(named: bot) else {
            writer.log("no entry for \(bot) to open")
            throw refusal
        }
        entry.element.press()
        // A window that is not in view answers slowly.
        for _ in 0..<15 {
            Thread.sleep(forTimeInterval: 0.4)
            page = try self.page() ?? page
            if page.has(open: bot) { return page }
        }
        writer.log("the chat of \(bot) did not open. Open is \(page.openChat ?? "nothing readable"), pressed \(entry.title)")
        throw refusal
    }

    /// Hangs up, or stops a dictation. Also while the helper is leaving.
    func endVoice() {
        guard var page = AppPage.read() else { return }
        if page.button(KnownApp.endCall) == nil, let back = page.backToCall {
            back.element.press()
            Thread.sleep(forTimeInterval: 1)
            page = AppPage.read() ?? page
        }
        for title in [KnownApp.endCall, KnownApp.endDictation] { page.button(title)?.element.press() }
    }

    /// The page once the dictated text stands still. The app writes the last words after the dictation ends, and late
    /// when its window is not in view. nil when no text came. With a picture that is fine, and comes back sooner.
    func endDictation() throws -> AppPage? {
        let until = Date(timeIntervalSinceNow: pictureIn == nil ? 20 : 6)
        var draft = "", same = 0
        while Date() < until {
            if let page = try page() {
                if let stop = page.button(KnownApp.endDictation) {
                    stop.element.press()
                    Thread.sleep(forTimeInterval: 0.3)
                } else if !page.draft.isEmpty {
                    same = page.draft == draft ? same + 1 : 0
                    draft = page.draft
                    if same == 3 { return page }
                }
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return pictureIn == nil ? nil : try page()
    }

    func refuseDraft(on page: AppPage, of bot: String) throws {
        if page.hasDraft { throw Refusal(words: "\(bot) has a draft in its message box") }
    }

    func attach(_ jpeg: Data, on page: AppPage, to bot: String) throws {
        guard let png = Picture.png(fromJPEG: jpeg) else { throw Refusal(words: "The picture could not be read") }
        try refuseDraft(on: page, of: bot)
        pictureIn = bot
        if let app = AppPage.application(), let box = page.messageBox,
           try Picture.paste(png, into: box, of: app, arrived: { try self.page()?.attachments.isEmpty == false }) { return }
        clearMessageBox(of: bot)
        throw Refusal(words: "The app did not take the picture")
    }

    /// Presses Send until the message box is empty: the app ignores it while a picture is still uploading.
    func sendPicture(to bot: String) throws {
        for _ in 0..<20 {
            guard let page = try page() else { continue }
            if page.attachments.isEmpty {
                pictureIn = nil
                return
            }
            page.button(KnownApp.current.send)?.element.press()
            Thread.sleep(forTimeInterval: 0.7)
        }
        clearMessageBox(of: bot)
        throw Refusal(words: "The picture could not be sent")
    }

    func clearMessageBox(of bot: String) {
        if let page = AppPage.read(), page.has(open: bot) { page.clearMessageBox() }
        pictureIn = nil
    }
}
