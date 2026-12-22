import Foundation

enum LookCache {
    struct Kept: Codable {
        let look: BotLook
        let scale: Double
    }

    private static func file() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("meta-dots/looks-\(BotApp.bundleID).json")
    }

    static func read() -> [Kept] {
        (try? JSONDecoder().decode([Kept].self, from: Data(contentsOf: file()))) ?? []
    }

    static func write(_ kept: [Kept]) {
        let file = file()
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(kept).write(to: file, options: .atomic)
    }
}
