import CoreGraphics
import CoreMedia
import ScreenCaptureKit

/// All but `captureHeard` are called on the capture's queue.
protocol WindowCaptureDelegate: AnyObject {
    func captureStarted()
    func captureTook(first: Bool) // a new `shot`. first: since the window was found or changed
    func captureHeard(_ samples: UnsafeBufferPointer<Float32>) // mono at WindowCapture.sampleRate
    func captureFailed()
}

final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    static let sampleRate = 24_000 // APP_AUDIO.sampleRate in protocol.ts
    private static let secondsPerFrame = 0.5
    private static let secondsPerSlowFrame = 10.0

    weak var delegate: WindowCaptureDelegate?
    private(set) var appName = ""
    private(set) var shot: WindowShot?
    private(set) var isSlow = false

    private let queue: DispatchQueue
    private let audioQueue = DispatchQueue(label: "mac-helper.audio")
    private let writer: RecordWriter
    private var stream: SCStream?
    private var windowID: CGWindowID = 0
    private var size = CGSize.zero // in points
    private var scale: CGFloat = 1 // pixels per point
    private var misses = 0

    init(queue: DispatchQueue, writer: RecordWriter) {
        (self.queue, self.writer) = (queue, writer)
        // Listing windows asserts in a process that has not talked to the window server yet. Asking for a display does that.
        _ = CGMainDisplayID()
    }

    func start() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [self] content, error in
            queue.async { [self] in
                let bundleID = KnownApp.current.bundleID
                let window = content?.windows
                    .filter { $0.owningApplication?.bundleIdentifier == bundleID && $0.windowLayer == 0 && !($0.title ?? "").isEmpty && $0.frame.height > 200 }
                    .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
                if let window { return start(window) }
                misses += 1
                if misses % 15 == 1 { writer.log("no window of \(bundleID) to capture\(error.map { ": \($0.localizedDescription)" } ?? ""). Looking again.") }
                queue.asyncAfter(deadline: .now() + 2) { [self] in start() }
            }
        }
    }

    private func start(_ window: SCWindow) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        (windowID, size, scale) = (window.windowID, window.frame.size, CGFloat(filter.pointPixelScale))
        let stream = SCStream(filter: filter, configuration: configuration(), delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        } catch {
            return fail("could not attach to the capture stream", error)
        }
        self.stream = stream
        appName = window.owningApplication?.applicationName ?? ""
        stream.startCapture { [self] error in
            if let error { queue.async { [self] in fail("capture did not start", error) } }
        }
        writer.log("capturing the window of \(appName), \(measures)")
        delegate?.captureStarted()
    }

    private var measures: String { "\(Int(size.width))x\(Int(size.height)) points at \(scale)x" }

    private func fail(_ what: String, _ error: Error) {
        writer.log("\(what): \(error.localizedDescription)")
        delegate?.captureFailed()
    }

    private func configuration() -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = Int(size.width * scale) & ~1
        config.height = Int(size.height * scale) & ~1
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.minimumFrameInterval = CMTime(seconds: isSlow ? WindowCapture.secondsPerSlowFrame : WindowCapture.secondsPerFrame, preferredTimescale: 600)
        config.showsCursor = false
        config.queueDepth = 3
        config.capturesAudio = true
        config.sampleRate = WindowCapture.sampleRate
        config.channelCount = 1
        return config
    }

    /// A window that was resized, or dragged to a display with another pixel density, would be scaled into the old picture,
    /// and every position in it would be wrong.
    func follow(slowly: Bool) {
        guard let stream, let bounds = windowBounds() else { return }
        let nowScale = displayScale(at: bounds) ?? scale
        let changed = bounds.size != size || nowScale != scale
        guard changed || slowly != isSlow else { return }
        isSlow = slowly
        if changed {
            (size, scale, shot) = (bounds.size, nowScale, nil)
            writer.log("the window is now \(measures)")
        }
        stream.updateConfiguration(configuration()) { [self] error in
            if let error { writer.log("capture update failed: \(error.localizedDescription)") }
        }
    }

    private func windowBounds() -> CGRect? {
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[CFString: Any]])?.first
        return (info?[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }.flatMap { $0.width > 0 ? $0 : nil }
    }

    private func displayScale(at bounds: CGRect) -> CGFloat? {
        var display = CGDirectDisplayID(0)
        var found: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: bounds.midX, y: bounds.midY), 1, &display, &found) == .success, found > 0,
              let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 else { return nil }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    func isCurrent(_ shot: WindowShot) -> Bool {
        shot.size == size && shot.displayScale == scale
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            try? sampleBuffer.withAudioBufferList { list, _ in
                if let samples = list.first.map({ UnsafeBufferPointer<Float32>($0) }), !samples.isEmpty { delegate?.captureHeard(samples) }
            }
            return
        }
        guard sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: status) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return }
        let first = shot == nil
        shot = WindowShot(buffer: buffer, size: size, displayScale: scale)
        delegate?.captureTook(first: first)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in fail("capture stopped", error) }
    }
}
