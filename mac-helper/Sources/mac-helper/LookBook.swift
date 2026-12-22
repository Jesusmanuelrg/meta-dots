import Foundation

/// The look of every bot seen, also those of earlier runs. A look is measured again and again until two in a row agree.
struct LookBook {
    private struct Kept: Codable {
        let look: BotLook
        let scale: Double // pixels per point it was measured at
    }

    private static let triesToSettle = 4

    private var kept: [String: Kept]
    private var lastMeasured: [String: BotLook] = [:]
    private var tries: [String: Int] = [:]
    private var settled: Set<String> = []
    private let file: URL

    init(for app: KnownApp) {
        file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("meta-dots/looks-\(app.bundleID).json")
        let saved = (try? JSONDecoder().decode([Kept].self, from: Data(contentsOf: file))) ?? []
        kept = Dictionary(saved.map { ($0.look.name, $0) }) { $1 }
    }

    func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(kept.values)).write(to: file, options: .atomic)
    }

    func looks(of names: [String]) -> [BotLook] {
        names.compactMap { kept[$0]?.look }
    }

    func isSettled(for names: [String]) -> Bool {
        !names.isEmpty && settled.isSuperset(of: names)
    }

    mutating func add(_ look: BotLook?, of name: String, scale: Double) {
        tries[name, default: 0] += 1
        let isGivenUp = tries[name]! >= LookBook.triesToSettle
        guard let look else {
            guard isGivenUp else { return }
            if kept[name] == nil { kept[name] = Kept(look: .placeholder(named: name), scale: 0) }
            settled.insert(name)
            return
        }
        let last = lastMeasured.updateValue(look, forKey: name)
        guard let best = kept[name] else {
            kept[name] = Kept(look: look, scale: scale)
            return
        }
        guard let last, look.isLike(last) else {
            if isGivenUp { settled.insert(name) } else { settled.remove(name) }
            return
        }
        let isAsGood = (look.eyes.count == 2 || look.skin != nil) && scale >= best.scale
        if isAsGood ? scale > best.scale || !look.isLike(best.look) : look.clearlyDiffers(from: best.look, by: 2) {
            kept[name] = Kept(look: look, scale: scale)
        }
        tries[name] = 0
        settled.insert(name)
    }
}
