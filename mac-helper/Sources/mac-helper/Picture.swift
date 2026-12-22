import AppKit
import ImageIO
import UniformTypeIdentifiers

enum Picture {
    private static let mostPixelsPerSide = 4096
    private static let keyV: CGKeyCode = 9

    static func png(fromJPEG data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let sizes = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = sizes[kCGImagePropertyPixelWidth] as? Int, let height = sizes[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) <= mostPixelsPerSide,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return image.png
    }

    /// The app takes a paste only while it is in front, so it comes forward for about half a second.
    static func paste(_ png: Data, into box: AXUIElement, of app: AXUIElement, arrived: () throws -> Bool) rethrows -> Bool {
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
        app.set(kAXFrontmostAttribute, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.15)
        box.set(kAXFocusedAttribute, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.08)
        var pid: pid_t = 0
        AXUIElementGetPid(app, &pid)
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: keyV, keyDown: down)
            key?.flags = .maskCommand
            key?.postToPid(pid)
        }
        Thread.sleep(forTimeInterval: 0.25)
        before?.set(kAXFrontmostAttribute, kCFBooleanTrue)

        for _ in 0..<10 {
            if try arrived() { return true }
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
