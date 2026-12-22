import CoreGraphics
import Vision

struct FoundBot {
    let name: String
    let rect: CGRect // in points of the window
    let background: Int // luma of what is around the character
}

/// Finds the bots in a captured window by what is drawn there: a list on the left whose entries are a flat
/// coloured character on a flat background, with the name as text to its right or under it.
/// Nothing is known about the app beyond that picture, so a new layout of the app can break this.
enum BotFinder {
    private static let listWidth: CGFloat = 280
    private static let characterSide: ClosedRange<CGFloat> = 24...90 // in points
    private static let lumaContrast = 50
    private static let chromaContrast = 22

    /// Luma of what a round character in `box` sits on: the corners of its box show it.
    static func background(around box: CGRect, in shot: WindowShot) -> Int? {
        shot.read { background(around: box, in: $0) }
    }

    private static func background(around box: CGRect, in pixels: WindowShot.Pixels) -> Int {
        let corners = [(box.minX, box.minY), (box.maxX, box.minY), (box.minX, box.maxY), (box.maxX, box.maxY)].map { x, y in
            pixels.luma(min(max(Int(x * pixels.scale), 0), pixels.width - 1), min(max(Int(y * pixels.scale), 0), pixels.height - 1))
        }.sorted()
        return (corners[1] + corners[2]) / 2
    }

    static func find(in shot: WindowShot) -> [FoundBot] {
        shot.read { pixels in
            let width = min(Int(listWidth * pixels.scale), pixels.width) & ~1, height = pixels.height & ~1
            guard width > 0, height > 0 else { return nil }
            let boxes = characters(in: pixels, width, height)
            guard !boxes.isEmpty else { return nil }
            let lines = textLines(in: pixels, width, height)
            return boxes.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }.compactMap { box in
                name(of: box, among: lines).map { FoundBot(name: $0, rect: box, background: background(around: box, in: pixels)) }
            }
        } ?? []
    }

    private static func characters(in pixels: WindowShot.Pixels, _ width: Int, _ height: Int) -> [CGRect] {
        var histogram = [Int](repeating: 0, count: 256)
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) { histogram[pixels.luma(x, y)] += 1 }
        }
        let background = histogram.indices.max { histogram[$0] < histogram[$1] }!
        let drawn = Mask(width: width, height: height) { at in
            let x = at % width, y = at / width, chroma = pixels.chroma(x, y)
            return abs(pixels.luma(x, y) - background) > lumaContrast || abs(chroma.cb - 128) > chromaContrast || abs(chroma.cr - 128) > chromaContrast
        }
        return drawn.parts().compactMap { part in
            let columns = part.map { $0 % width }, rows = part.map { $0 / width }
            let (minX, minY) = (columns.min()!, rows.min()!)
            let (across, down) = (columns.max()! - minX + 1, rows.max()! - minY + 1)
            let box = CGRect(x: CGFloat(minX) / pixels.scale, y: CGFloat(minY) / pixels.scale, width: CGFloat(across) / pixels.scale, height: CGFloat(down) / pixels.scale)
            let isCharacter = characterSide.contains(box.width) && characterSide.contains(box.height)
                && (0.6...1.67).contains(box.width / box.height) && Double(part.count) > 0.45 * Double(across * down)
            return isCharacter ? box : nil
        }
    }

    private static func name(of box: CGRect, among lines: [(text: String, rect: CGRect)]) -> String? {
        let beside = lines.filter { $0.rect.minX >= box.maxX - 4 && $0.rect.minX <= box.maxX + 30 && $0.rect.midY >= box.minY - 2 && $0.rect.midY <= box.midY + 2 }
        let under = lines.filter { abs($0.rect.midX - box.midX) < 20 && $0.rect.minY >= box.maxY - 2 && $0.rect.minY <= box.maxY + 26 }
        return (beside.isEmpty ? under : beside).min { $0.rect.minY < $1.rect.minY }?.text
    }

    /// Rects are in points of the window.
    private static func textLines(in pixels: WindowShot.Pixels, _ width: Int, _ height: Int) -> [(text: String, rect: CGRect)] {
        let grey = Data((0..<width * height).map { UInt8(pixels.luma($0 % width, $0 / width)) })
        guard let provider = CGDataProvider(data: grey as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { line in
            guard let text = line.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            let box = line.boundingBox // fractions of the image, from the bottom left
            return (text, CGRect(x: box.minX * CGFloat(width) / pixels.scale, y: (1 - box.maxY) * CGFloat(height) / pixels.scale,
                                 width: box.width * CGFloat(width) / pixels.scale, height: box.height * CGFloat(height) / pixels.scale))
        }
    }
}
