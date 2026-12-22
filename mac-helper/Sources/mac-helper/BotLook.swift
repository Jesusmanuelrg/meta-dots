import CoreGraphics
import CoreVideo
import Foundation

/// What a bot's character looks like, measured from the window's picture: its colour, its outline and its eyes.
/// The glasses draw the character from this, sharp at any size. BotLook in protocol.ts.
struct BotLook: Codable, Equatable {
    struct Eye: Codable, Equatable {
        let x: Double, y: Double // its middle, from the body's middle, y downwards
        let length: Double, width: Double
        let angle: Double // of its long side, in radians, clockwise from pointing right
    }

    let name: String
    let color: String // #rrggbb
    /// How far the body reaches from its middle in each of `BotLooks.angles` directions, clockwise from pointing
    /// right. Like every length here it is in halves of the square the character sits in.
    let outline: [Double]
    let eyes: [Eye]

    /// Whether both can be the same character, measured twice.
    func isLike(_ other: BotLook) -> Bool {
        eyes.count == other.eyes.count && !clearlyDiffers(from: other, by: 1) && zip(eyes, other.eyes).allSatisfy { abs($0.length - $1.length) < 0.04 }
    }

    /// `by` widens what counts as the same, for a look taken at fewer pixels per point.
    func clearlyDiffers(from other: BotLook, by slack: Double) -> Bool {
        let apart = zip(channels, other.channels).map { abs($0 - $1) }.max() ?? 0
        let moved = zip(outline, other.outline).map { abs($0 - $1) }.reduce(0, +) / Double(max(outline.count, 1))
        return Double(apart) > 12 * slack || moved > 0.03 * slack
    }

    private var channels: [Int] {
        let value = Int(color.dropFirst(), radix: 16) ?? 0
        return [value >> 16, value >> 8 & 255, value & 255]
    }
}

/// The looks taken so far, kept between runs with the pixels per point they were taken at. A character measured on
/// a display with one pixel per point is half as fine as on the Mac's own, and too coarse for its eyes. So a look is
/// replaced by one taken at fewer pixels per point only when the character has clearly changed.
enum LookCache {
    struct Kept: Codable {
        let look: BotLook
        let scale: Double
    }

    private static func file() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("mac-helper/looks-\(BotApp.bundleID).json")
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

enum BotLooks {
    static let angles = 128 // LOOK.angles in protocol.ts
    private static let room: CGFloat = 1.1 // the square's side, in sides of the character

    /// For a character that cannot be told from what is around it, such as a black one on black.
    static func plain(_ name: String) -> BotLook {
        let eyes = [-0.16, 0.16].map { BotLook.Eye(x: $0, y: -0.1, length: 0.28, width: 0.16, angle: Double.pi / 2) }
        return BotLook(name: name, color: "#000000", outline: [Double](repeating: 0.8, count: angles), eyes: eyes)
    }

    /// nil when the character cannot be told from what is around it. `eyes` is empty for one caught with its eyes shut.
    static func look(of bot: FoundBot, in buffer: CVPixelBuffer, windowSize: CGSize) -> BotLook? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2, windowSize.width > 0 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self), chroma = chromaBase.assumingMemoryBound(to: UInt8.self)
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let scale = CGFloat(CVPixelBufferGetWidth(buffer)) / windowSize.width
        let box = bot.rect.insetBy(dx: -2, dy: -2)
        let x0 = max(Int(box.minX * scale), 0), y0 = max(Int(box.minY * scale), 0)
        let width = min(Int(box.width * scale), CVPixelBufferGetWidth(buffer) - x0), height = min(Int(box.height * scale), CVPixelBufferGetHeight(buffer) - y0)
        guard width > 8, height > 8 else { return nil }

        // A character is one flat colour, or one flat grey, on a flat background. Whichever sets it apart is measured,
        // as a share of what the character itself has: 1 in its body, 0 around it, between the two on its edge.
        var colour = [Int](repeating: 0, count: width * height), grey = colour
        var light = colour // how much lighter than the background
        for y in 0..<height {
            for x in 0..<width {
                let c = ((y0 + y) / 2) * chromaRow + ((x0 + x) & ~1)
                colour[y * width + x] = max(abs(Int(chroma[c]) - 128), abs(Int(chroma[c + 1]) - 128))
                light[y * width + x] = Int(luma[(y0 + y) * lumaRow + x0 + x]) - Int(bot.background)
                grey[y * width + x] = abs(light[y * width + x])
            }
        }
        let byColour = colour.filter { $0 > 24 }.count * 4 > width * height
        let apart = byColour ? colour : grey
        let full = apart.sorted()[apart.count * 9 / 10]
        guard full > 16 else { return nil }
        // Dark eyes on a light body stand out more than the body itself when what is around it is light too.
        var share = apart.map { !byColour && $0 > 2 * full ? 0 : min(Double($0) / Double(full), 1) }
        var body = share.map { $0 > 0.5 }
        // On a dark body an eye is the one thing lighter than the background. A light body has dark eyes, and what
        // is lighter than the background beside it is the app's text.
        let darkBody = body.indices.reduce(0) { $0 + (body[$1] ? light[$1] : 0) } <= 0
        let lighter = light.map { darkBody && $0 > 6 }
        // ChatGPT lets the chat's text pass behind its character. Measured there, text is at most 0.53 as light as
        // the body and the body's own shade at least 0.89, so the edge of a light grey body is put between the two.
        if !darkBody, !byColour {
            share = share.map { min(max(($0 - 0.45) / 0.5, 0), 1) }
            body = share.map { $0 > 0.5 }
        }

        // A grey body can carry a small coloured badge on its edge, as the main bot in Grok Bot does. The badge is not
        // body, and where it covers the edge the outline is drawn across it.
        let badge = colour.map { !byColour && $0 > 24 }
        for at in body.indices where badge[at] {
            body[at] = false
            share[at] = 0
        }

        // Everything that is not body and reaches the edge is outside. What is left inside the body is its eyes.
        // An eye that touches the body's edge is still an eye: the way out does not lead through it.
        var outside = [Bool](repeating: false, count: width * height)
        var stack: [Int] = []
        for y in 0..<height { for x in 0..<width where x == 0 || y == 0 || x == width - 1 || y == height - 1 { stack.append(y * width + x) } }
        while let at = stack.popLast() {
            guard !body[at], !outside[at], !lighter[at] else { continue }
            outside[at] = true
            let x = at % width, y = at / width
            if x > 0 { stack.append(at - 1) }
            if x < width - 1 { stack.append(at + 1) }
            if y > 0 { stack.append(at - width) }
            if y < height - 1 { stack.append(at + width) }
        }
        var eye = [Bool](repeating: false, count: width * height)
        var sumX = 0.0, sumY = 0.0, sumL = 0, sumCb = 0, sumCr = 0, inside = 0, bodies = 0
        for y in 0..<height {
            for x in 0..<width where !outside[y * width + x] {
                let at = y * width + x
                sumX += Double(x); sumY += Double(y); inside += 1
                guard body[at] else { eye[at] = true; share[at] = 1; continue }
                let c = ((y0 + y) / 2) * chromaRow + ((x0 + x) & ~1)
                sumL += Int(luma[(y0 + y) * lumaRow + x0 + x]); sumCb += Int(chroma[c]); sumCr += Int(chroma[c + 1]); bodies += 1
            }
        }
        guard bodies > 0 else { return nil }
        let middleX = sumX / Double(inside) + 0.5, middleY = sumY / Double(inside) + 0.5
        let half = Double(max(width, height)) * Double(room) / 2

        let area = Area(width: width, height: height, middleX: middleX, middleY: middleY, half: half)
        let (outline, eyes) = standing(outline(of: share, badge: badge, in: area), eyes(in: eye, bodySize: inside, area))
        let color = hex(luma: Double(sumL) / Double(bodies), cb: Double(sumCb) / Double(bodies), cr: Double(sumCr) / Double(bodies))
        return BotLook(name: bot.name, color: color, outline: outline.map { ($0 * 1000).rounded() / 1000 }, eyes: eyes)
    }

    /// The pixels that were cut out, and the body in them. `half` is half the side of the square it sits in.
    private struct Area {
        let width: Int, height: Int
        let middleX: Double, middleY: Double
        let half: Double
    }

    /// From far out along each direction inwards to where the share crosses a half, between pixels.
    private static func outline(of share: [Double], badge: [Bool], in area: Area) -> [Double] {
        let (width, height, middleX, middleY, half) = (area.width, area.height, area.middleX, area.middleY, area.half)
        func shareAt(_ x: Double, _ y: Double) -> Double {
            let fx = x - 0.5, fy = y - 0.5
            let xa = Int(fx.rounded(.down)), ya = Int(fy.rounded(.down))
            func cell(_ cx: Int, _ cy: Int) -> Double { cx >= 0 && cx < width && cy >= 0 && cy < height ? share[cy * width + cx] : 0 }
            let tx = fx - Double(xa), ty = fy - Double(ya)
            return (cell(xa, ya) * (1 - tx) + cell(xa + 1, ya) * tx) * (1 - ty) + (cell(xa, ya + 1) * (1 - tx) + cell(xa + 1, ya + 1) * tx) * ty
        }
        var covered = [Bool](repeating: false, count: angles)
        var outline = (0..<angles).map { step -> Double in
            let angle = 2 * Double.pi * Double(step) / Double(angles)
            var radius = half, before = 0.0
            while radius > 0 {
                let x = middleX + cos(angle) * radius, y = middleY + sin(angle) * radius
                if x >= 0, y >= 0, Int(x) < width, Int(y) < height, badge[Int(y) * width + Int(x)] { covered[step] = true }
                let now = shareAt(x, y)
                if now >= 0.5 { return (radius + 0.5 * (now - 0.5) / max(now - before, 0.001)) / half }
                before = now
                radius -= 0.5
            }
            return 0
        }
        // Across a badge, and the ring around it, the edge runs straight from one side of it to the other.
        let ring = 3
        let hidden = (0..<angles).map { step in (-ring...ring).contains { covered[(step + $0 + angles) % angles] } }
        if hidden.contains(true), let free = hidden.firstIndex(of: false) {
            var from = free
            for offset in 1...angles {
                let step = (free + offset) % angles
                guard !hidden[step] else { continue }
                let gap = (step - from + angles) % angles
                if gap > 1 { for inside in 1..<gap { outline[(from + inside) % angles] = outline[from] + (outline[step] - outline[from]) * Double(inside) / Double(gap) } }
                from = step
            }
        }
        // One pixel of the picture is a visible step at the glasses' size. Neighbouring directions even it out.
        return outline.indices.map { (outline[($0 + angles - 1) % angles] + 2 * outline[$0] + outline[($0 + 1) % angles]) / 4 }
    }

    /// Each eye is a rounded bar: its middle, the direction it is longest in, and its two sizes.
    private static func eyes(in eye: [Bool], bodySize inside: Int, _ area: Area) -> [BotLook.Eye] {
        let (width, height, middleX, middleY, half) = (area.width, area.height, area.middleX, area.middleY, area.half)
        var eyes: [BotLook.Eye] = []
        var seen = [Bool](repeating: false, count: width * height)
        for start in eye.indices where eye[start] && !seen[start] {
            var cells: [(Double, Double)] = []
            var stack = [start]
            seen[start] = true
            while let at = stack.popLast() {
                let x = at % width, y = at / width
                cells.append((Double(x) + 0.5, Double(y) + 0.5))
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && nx < width && ny >= 0 && ny < height && eye[ny * width + nx] && !seen[ny * width + nx] {
                    seen[ny * width + nx] = true
                    stack.append(ny * width + nx)
                }
            }
            guard cells.count * 400 > inside else { continue } // a speck is not an eye
            let cx = cells.reduce(0) { $0 + $1.0 } / Double(cells.count), cy = cells.reduce(0) { $0 + $1.1 } / Double(cells.count)
            var xx = 0.0, yy = 0.0, xy = 0.0
            for (x, y) in cells { xx += (x - cx) * (x - cx); yy += (y - cy) * (y - cy); xy += (x - cx) * (y - cy) }
            let angle = 0.5 * atan2(2 * xy, xx - yy)
            let along = cells.map { ($0.0 - cx) * cos(angle) + ($0.1 - cy) * sin(angle) }, across = cells.map { -($0.0 - cx) * sin(angle) + ($0.1 - cy) * cos(angle) }
            eyes.append(BotLook.Eye(x: (cx - middleX) / half, y: (cy - middleY) / half, length: (along.max()! - along.min()! + 1) / half,
                                    width: (across.max()! - across.min()! + 1) / half, angle: angle))
        }
        return Array(eyes.sorted { $0.length * $0.width > $1.length * $1.width }.prefix(2)).sorted { $0.x < $1.x }
    }

    /// Grok Bot shows a bot that is not the open one leaning to a side. The glasses draw it standing: its outline is
    /// turned back by the angle its two eyes lean at.
    private static func standing(_ outline: [Double], _ eyes: [BotLook.Eye]) -> ([Double], [BotLook.Eye]) {
        guard eyes.count == 2 else { return (outline, eyes) }
        let lean = atan2(eyes[1].y - eyes[0].y, eyes[1].x - eyes[0].x)
        let standing = outline.indices.map { step in
            let at = Double(step) + lean / (2 * Double.pi) * Double(angles) + Double(angles)
            let low = Int(at.rounded(.down)), part = at - at.rounded(.down)
            return outline[low % angles] * (1 - part) + outline[(low + 1) % angles] * part
        }
        // A leaning bot also looks away. Standing, it looks at the wearer: its eyes are upright, either side of
        // its middle, and no higher than a bot that is open has them.
        let between = hypot(eyes[1].x - eyes[0].x, eyes[1].y - eyes[0].y)
        let height = max((-(eyes[0].x + eyes[1].x) * sin(lean) + (eyes[0].y + eyes[1].y) * cos(lean)) / 2, -0.15)
        let upright = [-1.0, 1.0].enumerated().map { index, side in
            BotLook.Eye(x: side * between / 2, y: height, length: eyes[index].length, width: eyes[index].width, angle: Double.pi / 2)
        }
        return (standing, upright)
    }

    /// BT.709, video range.
    private static func hex(luma: Double, cb: Double, cr: Double) -> String {
        let l = (luma - 16) * 255 / 219, b = (cb - 128) * 255 / 224, r = (cr - 128) * 255 / 224
        let rgb = [l + 1.5748 * r, l - 0.1873 * b - 0.4681 * r, l + 1.8556 * b].map { Int(min(max($0, 0), 255)) }
        return String(format: "#%02x%02x%02x", rgb[0], rgb[1], rgb[2])
    }
}
