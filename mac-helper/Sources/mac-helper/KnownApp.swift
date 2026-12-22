import Foundation

/// What the helper knows about an app it works. The titles and class names are the app's own, so a new version of the
/// app can break this.
struct KnownApp {
    let bundleID: String
    let startCall: String
    let startDictation: String
    let send: String
    let chatDetails: String // the button over the open chat, which leads to the bot's name
    let chatRow: String
    let beforeStatus: String // between a bot's name and what it is doing, in the list
    /// Either app describes its page to Accessibility only once this is set. ChatGPT's is the one a screen reader sets.
    /// It answers with an error and complies a few seconds later.
    let pageRequest: String
    /// One bot, its Dot, on a page of its own that also says where the Dot's face is. Otherwise many bots in a list.
    /// ChatGPT describes that page only while its window is not minimized.
    let hasDotPage: Bool
    let takesPictures: Bool

    static let chatGPT = KnownApp(
        bundleID: "com.openai.codex", startCall: "Start call", startDictation: "Dictate", send: "Send",
        chatDetails: "Open your dot", chatRow: "message-row", beforeStatus: " ",
        pageRequest: "AXEnhancedUserInterface", hasDotPage: true, takesPictures: true
    )
    static let grokBot = KnownApp(
        bundleID: "com.anysphere.sand", startCall: "Start voice chat", startDictation: "Start voice input", send: "Send message",
        chatDetails: "View conversation details", chatRow: "sand-transcript-row", beforeStatus: ",",
        pageRequest: "AXManualAccessibility", hasDotPage: false, takesPictures: false
    )
    static let current = ProcessInfo.processInfo.environment["BOT_APP"] == "grok" ? grokBot : chatGPT

    static let endCall = "Hang up"
    static let backToCall = "Return to the voice chat" // followed by the bot's name. Shown instead of Hang up while another chat is open
    static let endDictation = "Stop dictation"
    static let dropDictation = "Cancel dictation" // ChatGPT only. It leaves the message box as it was
    static let chatBusy = "sand-activity-slot"
}
