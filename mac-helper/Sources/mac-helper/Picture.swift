import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A picture from the glasses' camera, put into ChatGPT's message box.
enum Picture {
    private static let mostPixelsPerSide = 4096
    private static let keyV: CGKeyCode = 9

    /// The same picture as PNG, drawn anew: only pixels reach the clipboard, whatever the glasses sent.
    static func png(fromJPEG data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let sizes = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = sizes[kCGImagePropertyPixelWidth] as? Int, let height = sizes[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) <= mostPixelsPerSide,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let png = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(png, image, nil)
        return CGImageDestinationFinalize(png) ? out as Data : nil
    }

    /// Pastes `png` into `box` of `app`, then calls `arrived` until it is true. The app takes a paste only while it is
    /// in front, so it comes forward for about half a second. The clipboard gets back what it held.
    static func paste(_ png: Data, into box: AXUIElement, of app: AXUIElement, arrived: () -> Bool) -> Bool {
        let clipboard = NSPasteboard.general
        let held = (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        clipboard.prepareForNewContents(with: .currentHostOnly)
        clipboard.setData(png, forType: .png)
        clipboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) // clipboard managers skip it
        let mine = clipboard.changeCount
        defer {
            if clipboard.changeCount == mine {
                clipboard.clearContents()
                clipboard.writeObjects(held)
            }
        }

        let before = frontApplication()
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.15)
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.08)
        var pid: pid_t = 0
        AXUIElementGetPid(app, &pid)
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: keyV, keyDown: down)
            key?.flags = .maskCommand
            key?.postToPid(pid)
        }
        Thread.sleep(forTimeInterval: 0.25)
        if let before { AXUIElementSetAttributeValue(before, kAXFrontmostAttribute as CFString, kCFBooleanTrue) }

        for _ in 0..<10 {
            if arrived() { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    /// The owner of the frontmost ordinary window. NSWorkspace knows it too, but only in a process with a run loop.
    private static func frontApplication() -> AXUIElement? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]]
        return windows?.first { $0[kCGWindowLayer] as? Int == 0 }.flatMap { $0[kCGWindowOwnerPID] as? pid_t }.map(AXUIElementCreateApplication)
    }
}
