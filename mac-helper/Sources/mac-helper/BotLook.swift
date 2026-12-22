import Foundation

/// BotLook in protocol.ts, which has the units.
struct BotLook: Codable, Equatable {
    static let angles = 128 // LOOK.angles in protocol.ts

    struct Eye: Codable, Equatable {
        let x: Double, y: Double
        let length: Double, width: Double
        let angle: Double
    }

    let name: String
    let color: String
    let outline: [Double]
    let eyes: [Eye]
    let darkEyes: Bool
    var skin: Data?

    init(name: String, color: String, outline: [Double], eyes: [Eye], darkEyes: Bool, skin: Data? = nil) {
        (self.name, self.color, self.eyes, self.darkEyes, self.skin) = (name, color, eyes, darkEyes, skin)
        self.outline = outline.map { ($0 * 1000).rounded() / 1000 }
    }

    /// For a character that cannot be told from what is around it, such as a black one on black.
    static func placeholder(named name: String) -> BotLook {
        let eyes = [-0.16, 0.16].map { Eye(x: $0, y: -0.1, length: 0.28, width: 0.16, angle: .pi / 2) }
        return BotLook(name: name, color: "#000000", outline: [Double](repeating: 0.8, count: angles), eyes: eyes, darkEyes: false)
    }

    /// nil when the character cannot be told from what is around it. `eyes` is empty for one caught with its eyes shut.
    /// `mayBeDressed`: a colour, an outline and two eyes may not describe it.
    static func measured(_ bot: FoundBot, in shot: WindowShot, mayBeDressed: Bool) -> BotLook? {
        guard let cut = Cutout(of: bot.rect, in: shot) else { return nil }
        let plain = PlainCharacter(cut, background: bot.background)
        if mayBeDressed, let look = DressedCharacter.look(named: bot.name, in: cut, plain: plain) { return look }
        return plain?.standing(named: bot.name)
    }

    func isLike(_ other: BotLook) -> Bool {
        guard eyes.count == other.eyes.count, !clearlyDiffers(from: other, by: 1) else { return false }
        if skin != nil || other.skin != nil { return DressedCharacter.alike(skin, other.skin) }
        return zip(eyes, other.eyes).allSatisfy { abs($0.length - $1.length) < 0.04 }
    }

    /// `slack` widens what counts as the same, for a look taken at fewer pixels per point.
    func clearlyDiffers(from other: BotLook, by slack: Double) -> Bool {
        let apart = zip(channels, other.channels).map { abs($0 - $1) }.max()!
        let moved = zip(outline, other.outline).map { abs($0 - $1) }.reduce(0, +) / Double(BotLook.angles)
        return Double(apart) > 12 * slack || moved > 0.03 * slack
    }

    private var channels: [Int] {
        let value = Int(color.dropFirst(), radix: 16) ?? 0
        return [value >> 16, value >> 8 & 255, value & 255]
    }
}

/// Where a character is in the pixels cut out around it. `half` of the square's side is the unit of every length in a look.
struct CharacterSquare {
    let width: Int, height: Int
    let middleX: Double, middleY: Double
    let half: Double

    init(around character: Mask) {
        let within = character.indices
        (width, height) = (character.width, character.height)
        middleX = Double(within.reduce(0) { $0 + $1 % character.width }) / Double(within.count) + 0.5
        middleY = Double(within.reduce(0) { $0 + $1 / character.width }) / Double(within.count) + 0.5
        half = Double(max(width, height)) * 1.1 / 2
    }

    /// From far out along each direction inwards to where the share crosses a half, between pixels. Where the edge is
    /// `hidden` it is drawn straight across.
    func outline(of share: [Double], hidden: Mask? = nil) -> [Double] {
        let angles = BotLook.angles
        var covered = [Bool](repeating: false, count: angles)
        var outline = (0..<angles).map { step -> Double in
            let angle = 2 * Double.pi * Double(step) / Double(angles)
            var radius = half, before = 0.0
            while radius > 0 {
                let x = middleX + cos(angle) * radius, y = middleY + sin(angle) * radius
                if let hidden, x >= 0, y >= 0, Int(x) < width, Int(y) < height, hidden[Int(y) * width + Int(x)] { covered[step] = true }
                let now = between(share, x, y)
                if now >= 0.5 { return (radius + 0.5 * (now - 0.5) / max(now - before, 0.001)) / half }
                before = now
                radius -= 0.5
            }
            return 0
        }
        bridge(&outline, over: covered)
        // One pixel of the picture is a visible step at the glasses' size. Neighbouring directions even it out.
        return outline.indices.map { (outline[($0 + angles - 1) % angles] + 2 * outline[$0] + outline[($0 + 1) % angles]) / 4 }
    }

    private func between(_ share: [Double], _ x: Double, _ y: Double) -> Double {
        func cell(_ cx: Int, _ cy: Int) -> Double { cx >= 0 && cx < width && cy >= 0 && cy < height ? share[cy * width + cx] : 0 }
        let fx = x - 0.5, fy = y - 0.5
        let xa = Int(fx.rounded(.down)), ya = Int(fy.rounded(.down))
        let tx = fx - Double(xa), ty = fy - Double(ya)
        return (cell(xa, ya) * (1 - tx) + cell(xa + 1, ya) * tx) * (1 - ty) + (cell(xa, ya + 1) * (1 - tx) + cell(xa + 1, ya + 1) * tx) * ty
    }

    /// Draws the outline straight from one side of the covered directions, and a margin around them, to the other.
    private func bridge(_ outline: inout [Double], over covered: [Bool]) {
        let angles = covered.count, margin = -3...3
        let unknown = (0..<angles).map { step in margin.contains { covered[(step + $0 + angles) % angles] } }
        guard unknown.contains(true), let known = unknown.firstIndex(of: false) else { return }
        var from = known
        for offset in 1...angles {
            let step = (known + offset) % angles
            guard !unknown[step] else { continue }
            let gap = (step - from + angles) % angles
            for inside in 1..<max(gap, 1) { outline[(from + inside) % angles] = outline[from] + (outline[step] - outline[from]) * Double(inside) / Double(gap) }
            from = step
        }
    }
}
