import AppKit
import ApplicationServices

/// The bots app as Accessibility describes it: its buttons, which chat is open, the message box and the chat's text.
/// Buttons are pressed and the box is written through Accessibility, without bringing the app forward, also while
/// its window is on another desktop Space. The titles and class names are the app's own, so a new version of the
/// app can break this.
///
/// Two apps are known. Grok Bot has many bots in a list. ChatGPT has one, its Dot, on a page of its own, and
/// describes that page only while its window is not minimized.
enum BotApp {
    static let isChatGPT = ProcessInfo.processInfo.environment["BOT_APP"] != "grok"
    static let bundleID = isChatGPT ? "com.openai.codex" : "com.anysphere.sand"
    static let startCall = isChatGPT ? "Start call" : "Start voice chat"
    static let endCall = "Hang up"
    static let backToCall = "Return to the voice chat" // followed by the bot's name. Shown instead of Hang up while another chat is open
    static let startDictation = isChatGPT ? "Dictate" : "Start voice input"
    static let endDictation = "Stop dictation"
    static let dropDictation = "Cancel dictation" // ChatGPT only. It leaves the message box as it was
    static let send = isChatGPT ? "Send" : "Send message"
    /// The button that holds the open chat's name. In ChatGPT it also holds the Dot's picture, above the name.
    private static let chatDetails = isChatGPT ? "Open your dot" : "View conversation details"
    private static let chatRow = isChatGPT ? "message-row" : "sand-transcript-row"
    private static let chatBusy = "sand-activity-slot"
    private static let pressed: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXPopUpButtonRole]
    private static let mostElements = 8000
    private static let attachment = #/Remove .+\.\w+/# // a file name follows

    struct Button {
        let title: String
        let element: AXUIElement
    }

    /// One entry of the open chat as it is drawn: its pieces of text, and how far they are from its two sides.
    struct Row {
        var sender = "" // ChatGPT names who wrote an entry. Grok Bot does not
        var pieces: [String] = []
        var left = CGFloat.infinity // of the leftmost piece, on the screen
        var right = -CGFloat.infinity
        var frame = CGRect.zero
    }

    /// One look at the app's main window.
    struct Look {
        var buttons: [Button] = []
        var openChat: String?
        /// Where the open chat's character is drawn, in points of the window. ChatGPT only.
        var face: CGRect?
        var messageBox: AXUIElement?
        var draft = ""
        /// The buttons that take an attachment out of the message box. ChatGPT only.
        var attachments: [Button] = []
        var transcript: [Row] = []
        var busy = false

        func button(_ title: String) -> Button? {
            buttons.first { $0.title == title }
        }

        var callIsOpen: Bool {
            buttons.contains { $0.title == BotApp.endCall || $0.title.hasPrefix(BotApp.backToCall) }
        }

        /// The entry of a bot in the list. The app adds what the bot is doing: "Name, working" in Grok Bot,
        /// "Name Paused" in ChatGPT.
        func entry(named name: String) -> Button? {
            let plain = BotApp.normalized(name), before = plain + (BotApp.isChatGPT ? " " : ",")
            return buttons.first { BotApp.normalized($0.title) == plain || BotApp.normalized($0.title).hasPrefix(before) }
        }

        func has(open name: String) -> Bool {
            openChat.map { BotApp.normalized($0) == BotApp.normalized(name) } ?? false
        }
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// Several at once, which takes the app about half the time. What an element lacks is given as an error value.
    private static func attributes(_ element: AXUIElement, _ names: [String]) -> [AnyObject?] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success,
              let read = values as? [AnyObject], read.count == names.count else { return names.map { _ in nil } }
        return read
    }

    private static func application() -> AXUIElement? {
        guard AXIsProcessTrusted(), let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5) // a hung app must not stall the helper
        return element
    }

    /// Either app describes its page to Accessibility only once it is asked to. ChatGPT's request is the one a screen
    /// reader makes. It answers with an error and complies a few seconds later.
    private static let request = (isChatGPT ? "AXEnhancedUserInterface" : "AXManualAccessibility") as CFString
    private static var asked = false

    static func wake() {
        guard let app = application(), attribute(app, request as String) != true else { return }
        asked = true
        AXUIElementSetAttributeValue(app, request, kCFBooleanTrue)
    }

    /// Withdraws the request `wake` made. One that was there before, such as VoiceOver's, stays.
    static func letSleep() {
        guard asked, let app = application() else { return }
        AXUIElementSetAttributeValue(app, request, kCFBooleanFalse)
    }

    private static func frame(_ element: AXUIElement) -> CGRect {
        var position: AnyObject?, size: AnyObject?
        var rect = CGRect.zero
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success, let position, CFGetTypeID(position) == AXValueGetTypeID() {
            AXValueGetValue(position as! AXValue, .cgPoint, &rect.origin)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success, let size, CFGetTypeID(size) == AXValueGetTypeID() {
            AXValueGetValue(size as! AXValue, .cgSize, &rect.size)
        }
        return rect
    }

    /// Every piece of text inside `element` that is not blank, in the order the app gives them.
    private static func eachText(in element: AXUIElement, seen: inout Int, _ visit: (String, AXUIElement) -> Void) {
        seen += 1
        guard seen < mostElements else { return }
        if attribute(element, kAXRoleAttribute) == kAXStaticTextRole {
            if let text: String = attribute(element, kAXValueAttribute), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { visit(text, element) }
            return
        }
        for child in attribute(element, kAXChildrenAttribute) ?? [AXUIElement]() { eachText(in: child, seen: &seen, visit) }
    }

    static func look() -> Look? {
        guard let app = application() else { return nil }
        // The list of windows leaves out a window on another desktop Space. The main window is given wherever it is,
        // but ChatGPT names none while another app is in front.
        var main: AnyObject?
        if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &main) != .success {
            main = (attribute(app, kAXWindowsAttribute) ?? [AXUIElement]()).first { attribute($0, kAXSubroleAttribute) == kAXStandardWindowSubrole }
        }
        guard let main, CFGetTypeID(main) == AXUIElementGetTypeID() else { return nil }
        var look = Look()
        let window = frame(main as! AXUIElement)
        var queue = [main as! AXUIElement]
        var next = 0, seen = 0
        while next < queue.count, seen < mostElements {
            let element = queue[next]
            next += 1
            seen += 1
            let read = attributes(element, [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXDOMClassList", kAXChildrenAttribute])
            let role = read[0] as? String ?? "", ownTitle = read[1] as? String ?? ""
            if pressed.contains(role) {
                let title = ownTitle.isEmpty ? read[2] as? String ?? "" : ownTitle
                look.buttons.append(Button(title: title, element: element))
                if title.wholeMatch(of: attachment) != nil { look.attachments.append(Button(title: title, element: element)) }
                // The name over the open chat is inside the button that opens the chat's details.
                if title.hasPrefix(chatDetails) {
                    // In ChatGPT the name stands beside the button, under the picture.
                    let holder: AXUIElement? = isChatGPT ? attribute(element, kAXParentAttribute) : element
                    if let holder { eachText(in: holder, seen: &seen) { text, _ in look.openChat = look.openChat ?? text } }
                    if isChatGPT {
                        // The picture is a square as wide as the button, at its top.
                        let button = frame(element)
                        look.face = CGRect(x: button.minX - window.minX, y: button.minY - window.minY, width: button.width, height: button.width)
                    }
                }
                continue
            }
            if role == kAXTextAreaRole {
                look.messageBox = element
                // ChatGPT gives the hint it shows in an empty box as the box's text.
                let hint = (attribute(element, kAXChildrenAttribute) ?? [AXUIElement]()).contains { (attribute($0, "AXDOMClassList") ?? [String]()).contains("placeholder") }
                look.draft = hint ? "" : (attribute(element, kAXValueAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }
            if role == kAXStaticTextRole { continue }
            let classes = read[3] as? [String] ?? []
            if classes.contains(chatBusy) {
                eachText(in: element, seen: &seen) { _, _ in look.busy = true }
            } else if classes.contains(chatRow) {
                var row = Row(sender: ownTitle, frame: frame(element))
                eachText(in: element, seen: &seen) { text, piece in
                    let box = frame(piece)
                    row.pieces.append(text)
                    row.left = min(row.left, box.minX)
                    row.right = max(row.right, box.maxX)
                }
                if !row.pieces.isEmpty { look.transcript.append(row) }
            } else {
                queue.append(contentsOf: read[4] as? [AXUIElement] ?? [])
            }
        }
        return look
    }

    static func normalized(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }

    @discardableResult
    static func press(_ button: Button) -> Bool {
        AXUIElementPerformAction(button.element, kAXPressAction as CFString) == .success
    }

    static func write(_ text: String, in box: AXUIElement) {
        AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, text as CFString)
    }

    /// Puts a picture into the message box of the open chat.
    static func attach(_ png: Data, in look: Look) -> Bool {
        guard let app = application(), let box = look.messageBox else { return false }
        return Picture.paste(png, into: box, of: app) { self.look()?.attachments.isEmpty == false }
    }

    /// Takes the text and the attachments out of the message box.
    static func clearMessageBox(in look: Look) {
        look.attachments.forEach { press($0) }
        if let box = look.messageBox, !look.draft.isEmpty { write("", in: box) }
    }

    /// Presses Send until the message box is empty: the app ignores it while a picture is still uploading.
    static func sendWithPicture() -> Bool {
        for _ in 0..<20 {
            guard let look = look() else { continue }
            if look.attachments.isEmpty { return true }
            if let send = look.button(send) { press(send) }
            Thread.sleep(forTimeInterval: 0.7)
        }
        return false
    }

    static func endVoice() {
        guard var look = look() else { return }
        if look.button(endCall) == nil, let back = look.buttons.first(where: { $0.title.hasPrefix(backToCall) }) {
            press(back)
            Thread.sleep(forTimeInterval: 1)
            look = self.look() ?? look
        }
        for title in [endCall, endDictation] { if let button = look.button(title) { press(button) } }
    }

    /// The open chat as lines, oldest first, each from the bot, from the owner ("me") or from the app itself ("note").
    /// The app draws the bot's entries from the left edge under the bot's name, the owner's against the right edge,
    /// and its own notes in the middle. The name and the times of day it prints with an entry are left out.
    static func thread(in look: Look, with bot: String) -> [ChatLine] {
        look.transcript.compactMap { row in
            var pieces = row.pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.wholeMatch(of: #/\d{1,2}:\d{2}(\s?[AP]M)?/#) == nil }
            let named = pieces.first.map { normalized($0) == normalized(bot) } ?? false
            if named || pieces.first.map({ normalized($0) == normalized(row.sender) }) == true { pieces.removeFirst() }
            guard !pieces.isEmpty, row.frame.width > 0 else { return nil }
            // An entry that says who wrote it is the bot's or the owner's.
            if !row.sender.isEmpty { return ChatLine(from: named ? "bot" : "me", text: pieces.joined(separator: " ")) }
            let fromLeft = (row.left - row.frame.minX) / row.frame.width, fromRight = (row.frame.maxX - row.right) / row.frame.width
            return ChatLine(from: named || fromLeft < 0.08 ? "bot" : fromRight < 0.08 ? "me" : "note", text: pieces.joined(separator: " "))
        }
    }

    /// What the bot answered: its lines after the last line that holds `sent`. nil when that line is not drawn.
    static func reply(to sent: String, in thread: [ChatLine]) -> String? {
        let wanted = lettersAndDigits(sent)
        guard !wanted.isEmpty, let at = thread.lastIndex(where: { lettersAndDigits($0.text).contains(wanted) }) else { return nil }
        return thread[(at + 1)...].filter { $0.from == "bot" }.map(\.text).joined(separator: "\n\n")
    }

    /// Letters and digits only, so that spacing and punctuation the app changes do not hide a match.
    private static func lettersAndDigits(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
