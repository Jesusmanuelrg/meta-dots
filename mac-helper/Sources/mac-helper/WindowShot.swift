import CoreGraphics
import CoreVideo

/// One picture of the app's window, 4:2:0 BT.709 in video range.
struct WindowShot {
    let buffer: CVPixelBuffer
    let size: CGSize // in points
    let displayScale: CGFloat // pixels per point of the display the window is on

    struct Pixels {
        let width: Int, height: Int
        let scale: CGFloat // pixels per point of the window
        fileprivate let lumaPlane: UnsafePointer<UInt8>, lumaRow: Int
        fileprivate let chromaPlane: UnsafePointer<UInt8>, chromaRow: Int

        func luma(_ x: Int, _ y: Int) -> Int {
            Int(lumaPlane[y * lumaRow + x])
        }

        func chroma(_ x: Int, _ y: Int) -> (cb: Int, cr: Int) {
            let at = (y / 2) * chromaRow + (x & ~1)
            return (Int(chromaPlane[at]), Int(chromaPlane[at + 1]))
        }
    }

    /// The pixels are valid inside `body` only.
    func read<Result>(_ body: (Pixels) -> Result?) -> Result? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2, size.width > 0 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        return body(Pixels(
            width: width, height: CVPixelBufferGetHeight(buffer), scale: CGFloat(width) / size.width,
            lumaPlane: luma.assumingMemoryBound(to: UInt8.self), lumaRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
            chromaPlane: chroma.assumingMemoryBound(to: UInt8.self), chromaRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        ))
    }
}

/// BT.709 in video range.
struct Colour {
    let luma: Double, cb: Double, cr: Double

    var rgb: [UInt8] {
        let l = (luma - 16) * 255 / 219, b = (cb - 128) * 255 / 224, r = (cr - 128) * 255 / 224
        return [l + 1.5748 * r, l - 0.1873 * b - 0.4681 * r, l + 1.8556 * b].map { UInt8(min(max($0, 0), 255)) }
    }

    var hex: String {
        "#" + rgb.map { String(format: "%02x", $0) }.joined()
    }
}

struct Cutout {
    let width: Int, height: Int
    let scale: Double // pixels per point
    let luma: [Int], cb: [Int], cr: [Int]

    init?(of rect: CGRect, in shot: WindowShot) {
        let cut = shot.read { pixels -> Cutout? in
            let box = rect.insetBy(dx: -2, dy: -2)
            let x0 = max(Int(box.minX * pixels.scale), 0), y0 = max(Int(box.minY * pixels.scale), 0)
            let width = min(Int(box.width * pixels.scale), pixels.width - x0), height = min(Int(box.height * pixels.scale), pixels.height - y0)
            guard width > 8, height > 8 else { return nil }
            let places = (y0..<y0 + height).flatMap { y in (x0..<x0 + width).map { ($0, y) } }
            let chroma = places.map(pixels.chroma)
            return Cutout(width: width, height: height, scale: Double(pixels.scale), luma: places.map(pixels.luma), cb: chroma.map(\.cb), cr: chroma.map(\.cr))
        }
        guard let cut else { return nil }
        self = cut
    }

    private init(width: Int, height: Int, scale: Double, luma: [Int], cb: [Int], cr: [Int]) {
        (self.width, self.height, self.scale) = (width, height, scale)
        (self.luma, self.cb, self.cr) = (luma, cb, cr)
    }

    /// How far a pixel is from grey.
    func saturation(_ at: Int) -> Int {
        max(abs(cb[at] - 128), abs(cr[at] - 128))
    }

    func colour(_ at: Int) -> Colour {
        Colour(luma: Double(luma[at]), cb: Double(cb[at]), cr: Double(cr[at]))
    }

    func mean(of mask: Mask) -> Colour? {
        let within = mask.indices
        guard !within.isEmpty else { return nil }
        func mean(_ plane: [Int]) -> Double { Double(within.reduce(0) { $0 + plane[$1] }) / Double(within.count) }
        return Colour(luma: mean(luma), cb: mean(cb), cr: mean(cr))
    }
}
