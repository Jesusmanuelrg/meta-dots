import CoreGraphics
import CoreText
import CoreVideo
import Foundation

// Characters drawn as large as ChatGPT draws the Dot, at two pixels per point, on its background and with chat text behind.
let points = CGSize(width: 220, height: 160), scale: CGFloat = 2
let face = CGRect(x: 80, y: 40, width: 56, height: 56)
let middle = CGPoint(x: 108, y: 68)

func grey(_ v: CGFloat) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: 1) }
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: middle.x + x - w / 2, y: middle.y + y - h / 2, width: w, height: h) }

func body(_ c: CGContext, _ colour: CGColor) {
    c.setFillColor(colour)
    c.fillEllipse(in: oval(0, 0, 40, 40))
    for step in 0..<6 {
        let a = Double(step) * Double.pi / 3
        c.fillEllipse(in: oval(cos(a) * 11, sin(a) * 11, 26, 26))
    }
}

func eyes(_ c: CGContext, _ colour: CGColor) {
    c.setFillColor(colour)
    for x in [-5.0, 5] { c.fillEllipse(in: oval(x, -6, 5, 7)) }
}

func star(_ c: CGContext, at x: CGFloat) {
    c.beginPath()
    for step in 0..<10 {
        let a = Double(step) * Double.pi / 5 - Double.pi / 2, r = step % 2 == 0 ? 5.5 : 2.2
        let point = CGPoint(x: middle.x + x + r * cos(a), y: middle.y - 6 + r * sin(a))
        if step == 0 { c.move(to: point) } else { c.addLine(to: point) }
    }
    c.fillPath()
}

struct Case {
    let name: String
    let background: CGFloat
    let dressed: Bool
    let blinks: Bool // its eyes are two the glasses can shut
    let draw: (CGContext) -> Void
}

let white = grey(0.92), black = grey(0.05), orange = rgb(0.95, 0.45, 0.2), blue = rgb(0.25, 0.4, 0.95)
let cases = [
    Case(name: "white", background: 0.09, dressed: false, blinks: true) { body($0, white); eyes($0, black) },
    Case(name: "blue, light mode", background: 1, dressed: false, blinks: true) { body($0, blue); eyes($0, grey(1)) },
    Case(name: "glasses", background: 0.09, dressed: true, blinks: false) {
        body($0, white); eyes($0, black)
        $0.setStrokeColor(rgb(0.8, 0.1, 0.2)); $0.setLineWidth(2)
        for x in [-6.5, 6.5] { $0.strokeEllipse(in: oval(x, -6, 12, 12)) }
    },
    Case(name: "headphones", background: 0.09, dressed: true, blinks: true) {
        $0.setStrokeColor(rgb(0.2, 0.7, 0.4)); $0.setLineWidth(3.5)
        body($0, white); eyes($0, black)
        $0.addArc(center: middle, radius: 25, startAngle: .pi, endAngle: 0, clockwise: false); $0.strokePath()
        $0.setFillColor(rgb(0.2, 0.7, 0.4))
        for x in [-23.0, 23] { $0.fillEllipse(in: oval(x, 1, 8, 14)) }
    },
    Case(name: "black, light mode", background: 1, dressed: true, blinks: true) {
        body($0, black); eyes($0, grey(1))
        $0.setFillColor(rgb(0.2, 0.7, 0.4))
        for x in [-23.0, 23] { $0.fillEllipse(in: oval(x, 1, 8, 14)) }
    },
    Case(name: "hat, light mode", background: 1, dressed: true, blinks: true) {
        body($0, orange); eyes($0, grey(1))
        $0.setFillColor(rgb(0.3, 0.2, 0.6)); $0.fill(oval(0, -21, 22, 10)); $0.fill(oval(0, -16, 34, 3))
    },
    Case(name: "star eyes", background: 0.09, dressed: true, blinks: false) {
        body($0, blue); $0.setFillColor(grey(1)); star($0, at: -7); star($0, at: 7)
    },
    Case(name: "two colours", background: 0.09, dressed: true, blinks: true) {
        body($0, orange)
        $0.saveGState(); $0.clip(to: oval(0, 14, 60, 22)); body($0, blue); $0.restoreGState()
        eyes($0, grey(1))
    },
    Case(name: "cat", background: 0.09, dressed: true, blinks: false) {
        $0.setFillColor(rgb(0.85, 0.6, 0.35)); $0.fillEllipse(in: oval(0, 4, 44, 36))
        for x in [-1.0, 1] {
            $0.beginPath(); $0.move(to: CGPoint(x: middle.x + x * 20, y: middle.y + 2)); $0.addLine(to: CGPoint(x: middle.x + x * 17, y: middle.y - 26))
            $0.addLine(to: CGPoint(x: middle.x + x * 3, y: middle.y - 12)); $0.fillPath()
        }
        eyes($0, black)
        $0.setFillColor(rgb(0.95, 0.5, 0.6)); $0.fillEllipse(in: oval(0, 4, 5, 3))
        $0.setFillColor(grey(0.95)); $0.fillEllipse(in: oval(0, 14, 20, 10))
    },
]

/// The scene in the capture's own format, 4:2:0 BT.709 in video range.
func picture(of one: Case, shifted: CGFloat = 0) -> CVPixelBuffer {
    let width = Int(points.width * scale), height = Int(points.height * scale)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let c = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(height)); c.scaleBy(x: scale, y: -scale)
    c.setFillColor(grey(one.background)); c.fill(CGRect(origin: .zero, size: points))
    let font = CTFontCreateWithName("Helvetica" as CFString, 13, nil)
    let ink = grey(one.background > 0.5 ? 0.6 : 0.45)
    for row in 0..<8 {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "the text of the chat goes on", attributes: [kCTFontAttributeName as NSAttributedString.Key: font, kCTForegroundColorAttributeName as NSAttributedString.Key: ink]))
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: 10, y: 16 + CGFloat(row) * 19)
        CTLineDraw(line, c)
    }
    c.translateBy(x: shifted, y: 0)
    one.draw(c)

    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &made)
    let buffer = made!
    CVPixelBufferLockBaseAddress(buffer, [])
    let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self), lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    func at(_ x: Int, _ y: Int) -> (Double, Double, Double) {
        let p = (y * width + x) * 4
        let (r, g, b) = (Double(pixels[p]) / 255, Double(pixels[p + 1]) / 255, Double(pixels[p + 2]) / 255)
        let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (16 + 219 * l, 128 + 224 * (b - l) / 1.8556, 128 + 224 * (r - l) / 1.5748)
    }
    for y in 0..<height { for x in 0..<width { luma[y * lumaRow + x] = UInt8(at(x, y).0.rounded()) } }
    for y in 0..<height / 2 {
        for x in 0..<width / 2 {
            let four = [at(2 * x, 2 * y), at(2 * x + 1, 2 * y), at(2 * x, 2 * y + 1), at(2 * x + 1, 2 * y + 1)]
            chroma[y * chromaRow + 2 * x] = UInt8((four.map(\.1).reduce(0, +) / 4).rounded())
            chroma[y * chromaRow + 2 * x + 1] = UInt8((four.map(\.2).reduce(0, +) / 4).rounded())
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

var looks: [BotLook] = [], wrong = 0
for one in cases {
    let around = UInt8((16 + 219 * one.background).rounded())
    func look(shifted: CGFloat) -> BotLook? {
        BotLooks.look(of: FoundBot(name: one.name, rect: face, background: around), in: picture(of: one, shifted: shifted), windowSize: points, dressed: true)
    }
    guard let first = look(shifted: 0), let again = look(shifted: 0.5) else { print("WRONG \(one.name): no look"); wrong += 1; continue }
    looks.append(first)
    let right = (first.skin != nil) == one.dressed && (first.eyes.count == 2) == one.blinks && first.isLike(again)
    if !right { wrong += 1 }
    print("\(right ? "ok   " : "WRONG") \(one.name): \(first.color), \(first.eyes.count) eyes, dark \(first.darkEyes), skin \(first.skin?.count ?? 0) bytes, same when moved \(first.isLike(again))")
}
if CommandLine.arguments.count > 1 { try JSONEncoder().encode(looks).write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }
exit(wrong == 0 ? 0 : 1)
