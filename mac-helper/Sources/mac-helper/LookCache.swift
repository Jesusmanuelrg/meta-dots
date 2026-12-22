import Foundation

/// The looks taken so far, kept between runs with the pixels per point they were taken at. A character measured on
/// a display with one pixel per point is half as fine as on the Mac's own, and too coarse for its eyes. So a look is
/// replaced by one taken at fewer pixels per point only when the character has clearly changed.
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
