import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum DressedCharacter {
    private static let leastFill = 0.72 // of its bar. An oval eye fills 0.9, a star about half

    static func look(named name: String, in cut: Cutout, plain: PlainCharacter?) -> BotLook? {
        let shape = silhouette(cut)
        guard shape.count * 10 > cut.luma.count, let mean = cut.mean(of: shape), plain.map({ !describes($0, cut, shape) }) ?? true else { return nil }
        let square = CharacterSquare(around: shape)
        // This also evens out the letters that touch the character's edge.
        let share = (0..<3).reduce(shape.cells.map { $0 ? 1 : 0 }) { now, _ in averaged(now, cut.width) }
        guard let skin = skin(cut, shape, share, square) else { return nil }
        let eyes = plain.flatMap { eyesThatBlink($0, in: square) }
        return BotLook(name: name, color: (eyes == nil ? mean : plain!.colour).hex, outline: square.outline(of: share),
                       eyes: eyes ?? [], darkEyes: plain?.darkEyes ?? false, skin: skin)
    }

    /// Whether two skins show the same character. It moves a little, so they are compared small.
    static func alike(_ one: Data?, _ other: Data?) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        let a = thumbnail(one), b = thumbnail(other)
        return a.count == b.count && zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } < 10 * a.count
    }

    private static func silhouette(_ cut: Cutout) -> Mask {
        let corners = [0, cut.width - 1, (cut.height - 1) * cut.width, cut.height * cut.width - 1]
        func around(_ plane: [Int]) -> Int { corners.map { plane[$0] }.sorted()[1] }
        let (luma, cb, cr) = (around(cut.luma), around(cut.cb), around(cut.cr))
        let apart = Mask(width: cut.width, height: cut.height) { max(abs(cut.luma[$0] - luma), 2 * abs(cut.cb[$0] - cb), 2 * abs(cut.cr[$0] - cr)) > 40 }
        // The chat's text passes behind the character. Its strokes are thinner than anything a character wears.
        let stroke = Int((1.5 * cut.scale).rounded())
        let largest = Set(apart.shrunk(by: stroke).grown(by: stroke).parts().max { $0.count < $1.count } ?? [])
        return Mask(width: cut.width, height: cut.height) { !largest.contains($0) }.reachedFromBorder().inverted
    }

    private static func describes(_ plain: PlainCharacter, _ cut: Cutout, _ shape: Mask) -> Bool {
        guard plain.eyeFill > leastFill else { return false }
        let (body, square) = (plain.colour, plain.square)
        let slack = 3 / square.half
        let inner = shape.shrunk(by: 2).indices // the edge is mixed with the background
        let strays = inner.filter { at in
            let pixel = cut.colour(at), shade = (pixel.luma - 16) / max(body.luma - 16, 1)
            if abs(pixel.cb - body.cb) < 12, abs(pixel.cr - body.cr) < 12, shade > 0.7, shade < 1.4 { return false }
            let x = (Double(at % cut.width) + 0.5 - square.middleX) / square.half, y = (Double(at / cut.width) + 0.5 - square.middleY) / square.half
            let isEye = cut.saturation(at) < 24 && plain.eyes.contains { eye in
                let (dx, dy, c, s) = (x - eye.x, y - eye.y, cos(eye.angle), sin(eye.angle))
                return abs(dx * c + dy * s) < eye.length / 2 + slack && abs(dy * c - dx * s) < eye.width / 2 + slack
            }
            return !isEye
        }
        return Double(strays.count) < 0.03 * Double(inner.count)
    }

    /// The eyes when they are two ordinary ones, placed in `square`. The glasses can shut those.
    private static func eyesThatBlink(_ plain: PlainCharacter, in square: CharacterSquare) -> [BotLook.Eye]? {
        let eyes = plain.eyes.map { eye in
            BotLook.Eye(x: eye.x + (plain.square.middleX - square.middleX) / square.half, y: eye.y + (plain.square.middleY - square.middleY) / square.half,
                        length: eye.length, width: eye.width, angle: eye.angle)
        }
        let ordinary = eyes.count == 2 && plain.eyeFill > leastFill && abs(eyes[0].y - eyes[1].y) < 0.12
            && eyes.allSatisfy { $0.length < 0.4 } && abs(eyes[0].length - eyes[1].length) < 0.08
        return ordinary ? eyes : nil
    }

    private static func averaged(_ values: [Double], _ width: Int) -> [Double] {
        values.indices.map { at in
            var sum = 0.0, count = 0.0
            for row in [at - width, at, at + width] where values.indices.contains(row) {
                for near in row - 1...row + 1 where near >= 0 && near / width == row / width {
                    sum += values[near]
                    count += 1
                }
            }
            return sum / count
        }
    }

    /// The square as PNG, with `share` as its alpha. Its colours run on past the edge, so that no background shows when
    /// the glasses enlarge it.
    private static func skin(_ cut: Cutout, _ shape: Mask, _ share: [Double], _ square: CharacterSquare) -> Data? {
        let inner = shape.shrunk(by: 3)
        var colours = inner.cells.indices.map { inner[$0] ? cut.colour($0).rgb : nil }
        for _ in 0..<6 {
            let now = colours
            for at in now.indices where now[at] == nil {
                Mask.eachNeighbour(of: at, cut.width, now.count) { colours[at] = colours[at] ?? now[$0] }
            }
        }
        let side = Int((2 * square.half).rounded())
        let left = Int((square.middleX - square.half).rounded()), top = Int((square.middleY - square.half).rounded())
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side where (0..<cut.height).contains(top + y) {
            for x in 0..<side where (0..<cut.width).contains(left + x) {
                let from = (top + y) * cut.width + left + x, to = (y * side + x) * 4
                guard let colour = colours[from] else { continue }
                bytes.replaceSubrange(to..<to + 4, with: colour + [UInt8(max(share[from] * 255, 1))])
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)?.png
    }

    private static func thumbnail(_ png: Data) -> [UInt8] {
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

extension CGImage {
    var png: Data? {
        let out = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, self, nil)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }
}
