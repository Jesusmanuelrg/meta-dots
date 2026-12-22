import Foundation

/// One line of stdin. HelperCommand in protocol.ts.
enum Command {
    case pick(String)
    case act(BotAction, picture: Data?)

    init?(line: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        if let name = object["pick"] as? String {
            self = .pick(name)
        } else if let action = (object["act"] as? String).flatMap(BotAction.init(rawValue:)) {
            self = .act(action, picture: (object["picture"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(Picture.png))
        } else {
            return nil
        }
    }
}

/// BotAction in protocol.ts.
enum BotAction: String {
    case callStart = "call.start"
    case callEnd = "call.end"
    case callShow = "call.show"
    case messageStart = "message.start"
    case messageShow = "message.show"
    case messageSend = "message.send"
    case messageCancel = "message.cancel"
}
