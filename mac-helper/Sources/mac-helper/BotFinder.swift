import CoreGraphics
import CoreVideo
import Vision

/// One character found in the app's window. `rect` is in points of the window.
struct FoundBot {
    let name: String
    let rect: CGRect
    /// Luma of the flat colour around the character, video range.
    let background: UInt8
}

/// Finds the bots in a captured window by what is drawn there: a list on the left whose entries are a flat
/// coloured character on a flat background, with the name as text to its right or under it.
/// Nothing is known about the app beyond that picture, so a new layout of the app can break this.
enum BotFinder {
    private static let listWidth: CGFloat = 280
    private static let characterSidePoints: ClosedRange<CGFloat> = 24...90
    private static let lumaContrast = 50
    private static let chromaContrast = 22

    /// Luma of what a round character in `box` sits on: the corners of its box show it.
    static func background(around box: CGRect, in buffer: CVPixelBuffer, windowSize: CGSize) -> UInt8? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2, windowSize.width > 0 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let luma = base.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let scale = CGFloat(CVPixelBufferGetWidth(buffer)) / windowSize.width
        return background(around: box, luma: luma, rowBytes: row, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), scale: scale)
    }

    private static func background(around box: CGRect, luma: UnsafePointer<UInt8>, rowBytes: Int, width: Int, height: Int, scale: CGFloat) -> UInt8 {
        let corners = [(box.minX, box.minY), (box.maxX, box.minY), (box.minX, box.maxY), (box.maxX, box.maxY)].map { x, y in
            Int(luma[min(max(Int(y * scale), 0), height - 1) * rowBytes + min(max(Int(x * scale), 0), width - 1)])
        }.sorted()
        return UInt8((corners[1] + corners[2]) / 2)
    }

    static func find(in buffer: CVPixelBuffer, windowSize: CGSize) -> [FoundBot] {
        guard CVPixelBufferGetPlaneCount(buffer) == 2, windowSize.width > 0 else { return [] }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return [] }
        let luma = lumaBase.assumingMemoryBound(to: UInt8.self), chroma = chromaBase.assumingMemoryBound(to: UInt8.self)
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let scale = CGFloat(CVPixelBufferGetWidth(buffer)) / windowSize.width
        let width = min(Int(listWidth * scale), CVPixelBufferGetWidth(buffer)) & ~1, height = CVPixelBufferGetHeight(buffer) & ~1
        guard width > 0, height > 0 else { return [] }

        var histogram = [Int](repeating: 0, count: 256)
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) { histogram[Int(luma[y * lumaRow + x])] += 1 }
        }
        let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 0

        var drawn = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let c = (y / 2) * chromaRow + (x & ~1)
                drawn[y * width + x] = abs(Int(luma[y * lumaRow + x]) - background) > lumaContrast
                    || abs(Int(chroma[c]) - 128) > chromaContrast || abs(Int(chroma[c + 1]) - 128) > chromaContrast
            }
        }

        var boxes: [CGRect] = []
        var stack: [Int] = []
        for start in 0..<drawn.count where drawn[start] {
            var minX = width, minY = height, maxX = 0, maxY = 0, count = 0
            drawn[start] = false
            stack.append(start)
            while let at = stack.popLast() {
                let x = at % width, y = at / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                count += 1
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && nx < width && ny >= 0 && ny < height && drawn[ny * width + nx] {
                    drawn[ny * width + nx] = false
                    stack.append(ny * width + nx)
                }
            }
            let w = CGFloat(maxX - minX + 1) / scale, h = CGFloat(maxY - minY + 1) / scale
            guard characterSidePoints.contains(w), characterSidePoints.contains(h), w / h > 0.6, w / h < 1.67,
                  CGFloat(count) > 0.45 * CGFloat((maxX - minX + 1) * (maxY - minY + 1)) else { continue }
            boxes.append(CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale, width: w, height: h))
        }
        guard !boxes.isEmpty else { return [] }

        let lines = textLines(luma: luma, rowBytes: lumaRow, width: width, height: height, scale: scale)
        var found: [FoundBot] = []
        for box in boxes.sorted(by: { ($0.minY, $0.minX) < ($1.minY, $1.minX) }) {
            let beside = lines.filter { $0.rect.minX >= box.maxX - 4 && $0.rect.minX <= box.maxX + 30 && $0.rect.midY >= box.minY - 2 && $0.rect.midY <= box.midY + 2 }
            let under = lines.filter { abs($0.rect.midX - box.midX) < 20 && $0.rect.minY >= box.maxY - 2 && $0.rect.minY <= box.maxY + 26 }
            guard let name = (beside.min { $0.rect.minY < $1.rect.minY } ?? under.min { $0.rect.minY < $1.rect.minY })?.text else { continue }
            found.append(FoundBot(name: name, rect: box, background: Self.background(around: box, luma: luma, rowBytes: lumaRow, width: width, height: height, scale: scale)))
        }
        return found
    }

    /// The text in the list, read on this Mac by Vision. Rects are in points of the window.
    private static func textLines(luma: UnsafePointer<UInt8>, rowBytes: Int, width: Int, height: Int, scale: CGFloat) -> [(text: String, rect: CGRect)] {
        var gray = Data(count: width * height)
        gray.withUnsafeMutableBytes { raw in
            for y in 0..<height { memcpy(raw.baseAddress! + y * width, luma + y * rowBytes, width) }
        }
        guard let provider = CGDataProvider(data: gray as CFData),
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
            return (text, CGRect(x: box.minX * CGFloat(width) / scale, y: (1 - box.maxY) * CGFloat(height) / scale,
                                 width: box.width * CGFloat(width) / scale, height: box.height * CGFloat(height) / scale))
        }
    }
}
