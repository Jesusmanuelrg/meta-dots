import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A character that one colour, one outline and two bars do not describe: it wears glasses, headphones or a hat, has
/// other eyes, more colours, or is a pet. The glasses get a small picture of it, cut out of the window's picture, and
/// lay that over the body they draw.
enum BotSkin {
    private static let unlike = 12.0 // how far a colour may be from another, per channel, and still be the same
    private static let strayShare = 0.03 // of the character's pixels
    private static let barFill = 0.72 // an oval fills 0.9 of its bar, a star about half

    /// nil when `plain` says it all.
    static func look(named name: String, in cut: Cutout, plain: BotLooks.Plain?) -> BotLook? {
        let shape = silhouette(cut)
        let size = shape.lazy.filter { $0 }.count
        guard size * 10 > shape.count, plain.map({ !describes($0, cut, shape) }) ?? true else { return nil }

        var sumX = 0, sumY = 0, sumL = 0, sumCb = 0, sumCr = 0
        for at in shape.indices where shape[at] {
            sumX += at % cut.width; sumY += at / cut.width
            sumL += cut.luma[at]; sumCb += cut.cb[at]; sumCr += cut.cr[at]
        }
        let n = Double(size)
        let area = BotLooks.Area(width: cut.width, height: cut.height, middleX: Double(sumX) / n + 0.5, middleY: Double(sumY) / n + 0.5)
        // Averaged three times, which also evens out the letters that touch the character's edge.
        let soft = (0..<3).reduce(shape.map { $0 ? 1 : 0 }) { now, _ in averaged(now, cut.width) }
        // Eyes that are two ordinary ones can blink: the glasses cover them with the body's colour.
        let eyes = plain.map { plain in plain.eyes.map { moved($0, from: plain.area, to: area) } } ?? []
        let ordinary = eyes.count == 2 && plain!.eyeFill > barFill && abs(eyes[0].y - eyes[1].y) < 0.12
            && eyes.allSatisfy { $0.length < 0.4 } && abs(eyes[0].length - eyes[1].length) < 0.08
        let mean = Colour(luma: Double(sumL) / n, cb: Double(sumCb) / n, cr: Double(sumCr) / n)
        guard let picture = png(cut, shape, soft, area) else { return nil }
        return BotLook(name: name, color: BotLooks.hex(ordinary ? plain!.colour : mean), outline: BotLooks.rounded(BotLooks.outline(of: soft, badge: [], in: area)),
                       eyes: ordinary ? eyes : [], darkEyes: plain?.darkEyes ?? false, skin: picture)
    }

    /// Whether two pictures show the same character. A character moves a little, so they are compared small.
    static func alike(_ one: Data?, _ other: Data?) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        let a = small(one), b = small(other)
        return a.count == b.count && zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } < 10 * a.count
    }

    // MARK: Finding the character

    /// Everything that stands out from the background and hangs together, with what it encloses.
    private static func silhouette(_ cut: Cutout) -> [Bool] {
        let (width, height) = (cut.width, cut.height)
        let corners = [0, width - 1, (height - 1) * width, height * width - 1]
        func around(_ plane: [Int]) -> Int { corners.map { plane[$0] }.sorted()[1] }
        let (luma, cb, cr) = (around(cut.luma), around(cut.cb), around(cut.cr))
        let apart = cut.luma.indices.map { max(abs(cut.luma[$0] - luma), 2 * abs(cut.cb[$0] - cb), 2 * abs(cut.cr[$0] - cr)) > 40 }
        // The chat's text passes behind the character. Its strokes are thinner than anything a character wears.
        let stroke = Int((1.5 * cut.pixelsPerPoint).rounded())
        let solid = grown(shrunk(apart, width, by: stroke), width, by: stroke)

        var largest: [Int] = []
        var seen = [Bool](repeating: false, count: solid.count)
        for start in solid.indices where solid[start] && !seen[start] {
            let part = flood(from: [start], width, &seen) { solid[$0] }
            if part.count > largest.count { largest = part }
        }
        var shape = [Bool](repeating: false, count: solid.count)
        for at in largest { shape[at] = true }
        var outside = [Bool](repeating: false, count: solid.count)
        let border = shape.indices.filter { $0 < width || $0 >= solid.count - width || $0 % width == 0 || $0 % width == width - 1 }
        _ = flood(from: border, width, &outside) { !shape[$0] }
        return outside.map { !$0 }
    }

    /// Whether a colour with some shading and two eye bars account for the pixels of the character.
    private static func describes(_ plain: BotLooks.Plain, _ cut: Cutout, _ shape: [Bool]) -> Bool {
        guard plain.eyeFill > barFill else { return false }
        let (body, area) = (plain.colour, plain.area)
        let inner = shrunk(shape, cut.width, by: 2) // the edge is mixed with the background
        let bars = plain.eyes.map { eye in (eye, cos(eye.angle), sin(eye.angle)) }
        let slack = 3 / area.half
        var strays = 0, all = 0
        for at in inner.indices where inner[at] {
            all += 1
            let x = (Double(at % cut.width) + 0.5 - area.middleX) / area.half, y = (Double(at / cut.width) + 0.5 - area.middleY) / area.half
            let colourless = max(abs(cut.cb[at] - 128), abs(cut.cr[at] - 128)) < 24
            let onEye = bars.contains { eye, c, s in
                let (dx, dy) = (x - eye.x, y - eye.y)
                return abs(dx * c + dy * s) < eye.length / 2 + slack && abs(dy * c - dx * s) < eye.width / 2 + slack
            }
            let shade = (Double(cut.luma[at]) - 16) / max(body.luma - 16, 1)
            let ofBody = abs(Double(cut.cb[at]) - body.cb) < unlike && abs(Double(cut.cr[at]) - body.cr) < unlike && shade > 0.7 && shade < 1.4
            if !ofBody, !(onEye && colourless) { strays += 1 }
        }
        return Double(strays) < strayShare * Double(all)
    }

    private static func moved(_ eye: BotLook.Eye, from: BotLooks.Area, to: BotLooks.Area) -> BotLook.Eye {
        BotLook.Eye(x: eye.x + (from.middleX - to.middleX) / to.half, y: eye.y + (from.middleY - to.middleY) / to.half,
                    length: eye.length, width: eye.width, angle: eye.angle)
    }

    // MARK: Shapes, as one flag per pixel

    private static func flood(from starts: [Int], _ width: Int, _ seen: inout [Bool], where open: (Int) -> Bool) -> [Int] {
        var reached: [Int] = [], stack = starts
        while let at = stack.popLast() {
            guard !seen[at], open(at) else { continue }
            seen[at] = true
            reached.append(at)
            if at % width > 0 { stack.append(at - 1) }
            if at % width < width - 1 { stack.append(at + 1) }
            if at >= width { stack.append(at - width) }
            if at + width < seen.count { stack.append(at + width) }
        }
        return reached
    }

    private static func grown(_ shape: [Bool], _ width: Int, by steps: Int) -> [Bool] {
        (0..<steps).reduce(shape) { now, _ in
            now.indices.map { at in
                now[at] || at % width > 0 && now[at - 1] || at % width < width - 1 && now[at + 1] || at >= width && now[at - width] || at + width < now.count && now[at + width]
            }
        }
    }

    private static func shrunk(_ shape: [Bool], _ width: Int, by steps: Int) -> [Bool] {
        grown(shape.map { !$0 }, width, by: steps).map { !$0 }
    }

    /// Each value averaged with its eight neighbours.
    private static func averaged(_ values: [Double], _ width: Int) -> [Double] {
        values.indices.map { at in
            var sum = 0.0, count = 0.0
            for dy in -1...1 {
                for dx in -1...1 where (0..<width).contains(at % width + dx) && values.indices.contains(at + dy * width) {
                    count += 1
                    sum += values[at + dy * width + dx]
                }
            }
            return sum / count
        }
    }

    // MARK: The picture

    /// The square the look's lengths are measured in, as PNG with how much of each pixel is the character. Its colours
    /// run on past the edge, so that no background shows when the glasses enlarge it.
    private static func png(_ cut: Cutout, _ shape: [Bool], _ soft: [Double], _ area: BotLooks.Area) -> Data? {
        let width = cut.width
        let inner = shrunk(shape, width, by: 3)
        var colours = inner.indices.map { inner[$0] ? Colour(luma: Double(cut.luma[$0]), cb: Double(cut.cb[$0]), cr: Double(cut.cr[$0])).rgb : nil }
        for _ in 0..<6 {
            let now = colours
            for at in now.indices where now[at] == nil {
                let beside = [at % width > 0 ? at - 1 : nil, at % width < width - 1 ? at + 1 : nil, at >= width ? at - width : nil, at + width < now.count ? at + width : nil]
                colours[at] = beside.lazy.compactMap { $0.flatMap { now[$0] } }.first
            }
        }
        let side = Int((2 * area.half).rounded())
        let left = Int((area.middleX - area.half).rounded()), top = Int((area.middleY - area.half).rounded())
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side where (0..<width).contains(left + x) && (0..<cut.height).contains(top + y) {
                let from = (top + y) * width + left + x, to = (y * side + x) * 4
                guard let colour = colours[from] else { continue }
                bytes.replaceSubrange(to..<to + 4, with: colour + [UInt8(max(soft[from] * 255, 1))])
            }
        }
        let out = NSMutableData()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let file = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }

    private static func small(_ png: Data) -> [UInt8] {
        let side = 12
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return bytes
    }
}
