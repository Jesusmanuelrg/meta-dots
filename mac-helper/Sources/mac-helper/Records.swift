import Foundation

// Mirrors shared/protocol.ts. Stdout carries records only: u32 bodyLength | u8 type | body.

let exitBusy: Int32 = 75

enum RecordType: UInt8 {
    case status = 1
    case log = 2
    case bots = 3
    case audio = 4
    case chat = 5
    case looks = 6
}

struct Status: Encodable {
    let needs: String?

    private enum Key: CodingKey { case needs }

    /// Written by hand because the derived version leaves out a nil.
    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(needs, forKey: .needs)
    }
}

enum ChatState: String, Encodable {
    case idle, opening, listening, sending, waiting, replied, failed
}

struct ChatStatus: Encodable, Equatable {
    var state: ChatState
    var bot: String
    var heard = ""
    var reply = ""
    var thread: [ChatLine] = []
}

struct ChatLine: Encodable, Equatable {
    enum Sender: String, Encodable { case me, bot, note }

    let from: Sender
    let text: String
}

struct BotsStatus: Encodable, Equatable {
    let app: String
    let names: [String]
    let picked: Int
    let working: [Bool]
    let calling: Bool
    let canCall: Bool
    let canShow: Bool
    let handsOff: Bool
}

final class RecordWriter {
    private let lock = NSLock()

    func status(_ status: Status) { json(.status, status) }
    func bots(_ bots: BotsStatus) { json(.bots, bots) }
    func chat(_ chat: ChatStatus) { json(.chat, chat) }
    func looks(_ looks: [BotLook]) { json(.looks, looks) }
    func audio(_ pcm: Data) { write(.audio, pcm) }
    func log(_ text: String) { write(.log, Data(text.utf8)) }

    private func json(_ type: RecordType, _ value: some Encodable) {
        guard let body = try? JSONEncoder().encode(value) else { return }
        write(type, body)
    }

    private func write(_ type: RecordType, _ body: Data) {
        var record = Data(capacity: 5 + body.count)
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { record.append(contentsOf: $0) }
        record.append(type.rawValue)
        record.append(body)
        lock.lock()
        defer { lock.unlock() }
        record.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(STDOUT_FILENO, raw.baseAddress! + offset, raw.count - offset)
                if n > 0 {
                    offset += n
                } else if errno != EINTR && errno != EAGAIN {
                    return // the reader is gone. Then stdin ends too, and that ends the helper
                }
            }
        }
    }
}
