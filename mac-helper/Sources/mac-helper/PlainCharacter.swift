import Foundation

struct PlainCharacter {
    let square: CharacterSquare
    let colour: Colour
    let outline: [Double]
    let eyes: [BotLook.Eye]
    let darkEyes: Bool
    let eyeFill: Double // the least any of the eyes fills of the bar it is taken for

    init?(_ cut: Cutout, background: Int) {
        guard let body = Body(cut, background: background) else { return nil }
        // What is left inside the body is its eyes. An eye that touches the body's edge is still an eye.
        let inside = Mask(width: cut.width, height: cut.height) { !body.mask[$0] && !body.lighter[$0] }.reachedFromBorder().inverted
        guard let colour = cut.mean(of: Mask(width: cut.width, height: cut.height) { inside[$0] && body.mask[$0] }) else { return nil }
        let eyeCells = Mask(width: cut.width, height: cut.height) { inside[$0] && !body.mask[$0] }
        square = CharacterSquare(around: inside)
        self.colour = colour
        outline = square.outline(of: body.share.indices.map { eyeCells[$0] ? 1 : body.share[$0] }, hidden: body.badge)
        darkEyes = cut.mean(of: eyeCells).map { $0.luma < colour.luma } ?? true
        let found = PlainCharacter.eyes(in: eyeCells, of: square, bodySize: inside.count)
        eyes = found.map(\.eye).sorted { $0.x < $1.x }
        eyeFill = found.map(\.fill).min() ?? 1
    }

    /// A character is one flat colour, or one flat grey, on a flat background. Whichever sets it apart is measured.
    private struct Body {
        let share: [Double] // of what the body has: 1 in it, 0 around it, between the two on its edge
        let mask: Mask
        let badge: Mask
        let lighter: Mask // the eyes of a dark body

        init?(_ cut: Cutout, background: Int) {
            let saturation = cut.luma.indices.map(cut.saturation), lightness = cut.luma.map { $0 - background }
            let byColour = saturation.filter { $0 > 24 }.count * 4 > saturation.count
            let apart = byColour ? saturation : lightness.map(abs)
            let full = apart.sorted()[apart.count * 9 / 10]
            guard full > 16 else { return nil }
            // Dark eyes on a light body stand out more than the body itself when what is around it is light too.
            let share = apart.map { !byColour && $0 > 2 * full ? 0 : min(Double($0) / Double(full), 1) }
            let isDark = share.indices.reduce(0) { $0 + (share[$1] > 0.5 ? lightness[$1] : 0) } <= 0
            // ChatGPT lets the chat's text pass behind its character. Measured there, text is at most 0.53 as light as
            // the body and the body's own shade at least 0.89, so the edge of a light grey body is put between the two.
            let edged = isDark || byColour ? share : share.map { min(max(($0 - 0.45) / 0.5, 0), 1) }
            // A grey body can carry a small coloured badge on its edge, as the main bot in Grok Bot does.
            let badge = Mask(width: cut.width, cells: saturation.map { !byColour && $0 > 24 })
            self.badge = badge
            self.share = edged.indices.map { badge[$0] ? 0 : edged[$0] }
            mask = Mask(width: cut.width, cells: self.share.map { $0 > 0.5 })
            lighter = Mask(width: cut.width, cells: lightness.map { isDark && $0 > 6 })
        }
    }

    private static func eyes(in cells: Mask, of square: CharacterSquare, bodySize: Int) -> [(eye: BotLook.Eye, fill: Double)] {
        let bars = cells.parts().filter { $0.count * 400 > bodySize }.map { part in
            let places = part.map { (x: Double($0 % cells.width) + 0.5, y: Double($0 / cells.width) + 0.5) }
            let n = Double(part.count)
            let cx = places.reduce(0) { $0 + $1.x } / n, cy = places.reduce(0) { $0 + $1.y } / n
            var xx = 0.0, yy = 0.0, xy = 0.0
            for (x, y) in places { xx += (x - cx) * (x - cx); yy += (y - cy) * (y - cy); xy += (x - cx) * (y - cy) }
            let angle = 0.5 * atan2(2 * xy, xx - yy)
            let along = places.map { ($0.x - cx) * cos(angle) + ($0.y - cy) * sin(angle) }
            let across = places.map { ($0.y - cy) * cos(angle) - ($0.x - cx) * sin(angle) }
            let length = along.max()! - along.min()! + 1, width = across.max()! - across.min()! + 1
            let eye = BotLook.Eye(x: (cx - square.middleX) / square.half, y: (cy - square.middleY) / square.half,
                                  length: length / square.half, width: width / square.half, angle: angle)
            return (eye: eye, fill: n / (width * max(length - width, 0) + .pi / 4 * width * width))
        }
        return Array(bars.sorted { $0.eye.length * $0.eye.width > $1.eye.length * $1.eye.width }.prefix(2))
    }

    /// Grok Bot shows a bot that is not the open one leaning to a side and looking away. The glasses draw it standing.
    func standing(named name: String) -> BotLook {
        guard eyes.count == 2 else { return BotLook(name: name, color: colour.hex, outline: outline, eyes: eyes, darkEyes: darkEyes) }
        let (left, right) = (eyes[0], eyes[1]), angles = outline.count
        let lean = atan2(right.y - left.y, right.x - left.x)
        let turned = outline.indices.map { step in
            let at = Double(step) + lean / (2 * .pi) * Double(angles) + Double(angles)
            let low = Int(at.rounded(.down)), part = at - at.rounded(.down)
            return outline[low % angles] * (1 - part) + outline[(low + 1) % angles] * part
        }
        let apart = hypot(right.x - left.x, right.y - left.y)
        let height = max((-(left.x + right.x) * sin(lean) + (left.y + right.y) * cos(lean)) / 2, -0.15) // no higher than an open bot has them
        let upright = [(left, -0.5), (right, 0.5)].map { eye, side in
            BotLook.Eye(x: side * apart, y: height, length: eye.length, width: eye.width, angle: .pi / 2)
        }
        return BotLook(name: name, color: colour.hex, outline: turned, eyes: upright, darkEyes: darkEyes)
    }
}
