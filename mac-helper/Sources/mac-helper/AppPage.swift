import AppKit
import ApplicationServices

struct AppPage {
    struct Button {
        let title: String
        let element: AXUIElement
    }

    struct Row {
        var sender = "" // ChatGPT names who wrote an entry. Grok Bot does not
        var pieces: [String] = []
        var left = CGFloat.infinity
        var right = -CGFloat.infinity
        var frame = CGRect.zero
    }

    private(set) var buttons: [Button] = []
    private(set) var openChat: String?
    private(set) var face: CGRect? // in points of the window
    private(set) var messageBox: AXUIElement?
    private(set) var draft = ""
    private(set) var isBusy = false
    private var rows: [Row] = []

    private static let pressable: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXPopUpButtonRole]
    private static let mostElements = 8000

    var attachments: [Button] {
        buttons.filter { $0.title.wholeMatch(of: #/Remove .+\.\w+/#) != nil }
    }

    var hasDraft: Bool {
        !draft.isEmpty || !attachments.isEmpty
    }

    var callIsOpen: Bool {
        button(KnownApp.endCall) != nil || backToCall != nil
    }

    var backToCall: Button? {
        buttons.first { $0.title.hasPrefix(KnownApp.backToCall) }
    }

    func button(_ title: String) -> Button? {
        buttons.first { $0.title == title }
    }

    func entry(named name: String) -> Button? {
        let plain = name.normalized
        return buttons.first { $0.title.normalized == plain || $0.title.normalized.hasPrefix(plain + KnownApp.current.beforeStatus) }
    }

    func has(open name: String) -> Bool {
        openChat?.normalized == name.normalized
    }

    func clearMessageBox() {
        attachments.forEach { $0.element.press() }
        if !draft.isEmpty { write("") }
    }

    func write(_ text: String) {
        messageBox?.set(kAXValueAttribute, text as CFString)
    }

    /// The app draws the bot's entries from the left edge under the bot's name, the owner's against the right edge,
    /// and its own notes in the middle.
    func thread(with bot: String) -> [ChatLine] {
        rows.compactMap { row in
            var pieces = row.pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.wholeMatch(of: #/\d{1,2}:\d{2}(\s?[AP]M)?/#) == nil }
            let named = pieces.first?.normalized == bot.normalized
            if named || pieces.first?.normalized == row.sender.normalized { pieces.removeFirst() }
            guard !pieces.isEmpty, row.frame.width > 0 else { return nil }
            let fromLeft = (row.left - row.frame.minX) / row.frame.width, fromRight = (row.frame.maxX - row.right) / row.frame.width
            let sender: ChatLine.Sender = named ? .bot : !row.sender.isEmpty ? .me : fromLeft < 0.08 ? .bot : fromRight < 0.08 ? .me : .note
            return ChatLine(from: sender, text: pieces.joined(separator: " "))
        }
    }
}

extension AppPage {
    /// nil when the app is not running, has no window, or Accessibility is not granted.
    static func read() -> AppPage? {
        guard let app = application() else { return nil }
        // The list of windows leaves out a window on another desktop Space. The main window is given wherever it is,
        // but ChatGPT names none while another app is in front.
        let windows: () -> [AXUIElement] = { app.attribute(kAXWindowsAttribute) ?? [] }
        guard let main: AnyObject = app.attribute(kAXMainWindowAttribute) ?? windows().first(where: { $0.attribute(kAXSubroleAttribute) == kAXStandardWindowSubrole }),
              CFGetTypeID(main) == AXUIElementGetTypeID() else { return nil }
        var page = AppPage()
        page.read(window: main as! AXUIElement)
        return page
    }

    private mutating func read(window: AXUIElement) {
        let app = KnownApp.current, corner = window.frame.origin
        var queue = [window]
        var next = 0, seen = 0
        while next < queue.count, seen < AppPage.mostElements {
            let element = queue[next]
            next += 1
            seen += 1
            let read = element.attributes([kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXDOMClassList", kAXChildrenAttribute])
            let role = read[0] as? String ?? "", ownTitle = read[1] as? String ?? "", classes = read[3] as? [String] ?? []
            if AppPage.pressable.contains(role) {
                let title = ownTitle.isEmpty ? read[2] as? String ?? "" : ownTitle
                buttons.append(Button(title: title, element: element))
                if title.hasPrefix(app.chatDetails) { readChatDetails(element, corner, &seen) }
            } else if role == kAXTextAreaRole {
                messageBox = element
                // ChatGPT gives the hint it shows in an empty box as the box's text.
                let showsHint = element.children.contains { $0.classes.contains("placeholder") }
                draft = showsHint ? "" : (element.attribute(kAXValueAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            } else if role == kAXStaticTextRole {
                continue
            } else if classes.contains(KnownApp.chatBusy) {
                AppPage.eachText(in: element, &seen) { _, _ in isBusy = true }
            } else if classes.contains(app.chatRow) {
                var row = Row(sender: ownTitle, frame: element.frame)
                AppPage.eachText(in: element, &seen) { text, piece in
                    let box = piece.frame
                    row.pieces.append(text)
                    row.left = min(row.left, box.minX)
                    row.right = max(row.right, box.maxX)
                }
                if !row.pieces.isEmpty { rows.append(row) }
            } else {
                queue.append(contentsOf: read[4] as? [AXUIElement] ?? [])
            }
        }
    }

    /// The name over the open chat is inside the button. In ChatGPT it stands beside the button, under the face, which
    /// is a square as wide as the button and at its top.
    private mutating func readChatDetails(_ button: AXUIElement, _ corner: CGPoint, _ seen: inout Int) {
        let isDotPage = KnownApp.current.hasDotPage
        let holder: AXUIElement? = isDotPage ? button.attribute(kAXParentAttribute) : button
        if let holder { AppPage.eachText(in: holder, &seen) { text, _ in openChat = openChat ?? text } }
        if isDotPage {
            let box = button.frame
            face = CGRect(x: box.minX - corner.x, y: box.minY - corner.y, width: box.width, height: box.width)
        }
    }

    private static func eachText(in element: AXUIElement, _ seen: inout Int, _ visit: (String, AXUIElement) -> Void) {
        seen += 1
        guard seen < mostElements else { return }
        if element.attribute(kAXRoleAttribute) == kAXStaticTextRole {
            if let text: String = element.attribute(kAXValueAttribute), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { visit(text, element) }
        } else {
            for child in element.children { eachText(in: child, &seen, visit) }
        }
    }

    static func application() -> AXUIElement? {
        guard AXIsProcessTrusted(), let app = NSRunningApplication.runningApplications(withBundleIdentifier: KnownApp.current.bundleID).first else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.5)
        return element
    }

    /// Asks the app to describe its page. false when it already did, for someone else such as VoiceOver.
    static func request() -> Bool {
        guard let app = application(), app.attribute(KnownApp.current.pageRequest) != true else { return false }
        app.set(KnownApp.current.pageRequest, kCFBooleanTrue)
        return true
    }

    static func withdrawRequest() {
        application()?.set(KnownApp.current.pageRequest, kCFBooleanFalse)
    }
}

extension [ChatLine] {
    func reply(to sent: String) -> String? {
        let wanted = sent.lettersAndDigits
        guard !wanted.isEmpty, let at = lastIndex(where: { $0.text.lettersAndDigits.contains(wanted) }) else { return nil }
        return self[(at + 1)...].filter { $0.from == .bot }.map(\.text).joined(separator: "\n\n")
    }
}

extension String {
    var normalized: String {
        folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }

    /// The app changes the spacing and punctuation of what it is given.
    fileprivate var lettersAndDigits: String {
        String(lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
