import CoreGraphics
import CoreVideo

/// A colour as the capture has it: BT.709, video range.
struct Colour {
    let luma: Double, cb: Double, cr: Double

    var rgb: [UInt8] {
        let l = (luma - 16) * 255 / 219, b = (cb - 128) * 255 / 224, r = (cr - 128) * 255 / 224
        return [l + 1.5748 * r, l - 0.1873 * b - 0.4681 * r, l + 1.8556 * b].map { UInt8(min(max($0, 0), 255)) }
    }
}

/// The pixels of one rectangle of the window's picture, row by row, and two points around it.
struct Cutout {
    let width: Int, height: Int
    let pixelsPerPoint: Double
    private(set) var luma: [Int] = [], cb: [Int] = [], cr: [Int] = []

    init?(of rect: CGRect, in buffer: CVPixelBuffer, windowSize: CGSize) {
        guard CVPixelBufferGetPlaneCount(buffer) == 2, windowSize.width > 0 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let lumaPlane = lumaBase.assumingMemoryBound(to: UInt8.self), chromaPlane = chromaBase.assumingMemoryBound(to: UInt8.self)
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let scale = CGFloat(CVPixelBufferGetWidth(buffer)) / windowSize.width
        let box = rect.insetBy(dx: -2, dy: -2)
        let x0 = max(Int(box.minX * scale), 0), y0 = max(Int(box.minY * scale), 0)
        width = min(Int(box.width * scale), CVPixelBufferGetWidth(buffer) - x0)
        height = min(Int(box.height * scale), CVPixelBufferGetHeight(buffer) - y0)
        pixelsPerPoint = Double(scale)
        guard width > 8, height > 8 else { return nil }
        for y in y0..<y0 + height {
            for x in x0..<x0 + width {
                let c = (y / 2) * chromaRow + (x & ~1)
                luma.append(Int(lumaPlane[y * lumaRow + x]))
                cb.append(Int(chromaPlane[c]))
                cr.append(Int(chromaPlane[c + 1]))
            }
        }
    }
}
