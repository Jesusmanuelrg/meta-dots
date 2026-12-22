import ApplicationServices

extension AXUIElement {
    func attribute<T>(_ name: String) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// Several at once, which takes the app about half the time. What an element lacks is given as an error value.
    func attributes(_ names: [String]) -> [AnyObject?] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, names as CFArray, [], &values) == .success,
              let read = values as? [AnyObject], read.count == names.count else { return names.map { _ in nil } }
        return read
    }

    /// In points of the desktop, from its top left. Zero when the element has none.
    var frame: CGRect {
        var rect = CGRect.zero
        if let position = value(kAXPositionAttribute) { AXValueGetValue(position, .cgPoint, &rect.origin) }
        if let size = value(kAXSizeAttribute) { AXValueGetValue(size, .cgSize, &rect.size) }
        return rect
    }

    private func value(_ name: String) -> AXValue? {
        guard let value: AnyObject = attribute(name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    var children: [AXUIElement] { attribute(kAXChildrenAttribute) ?? [] }
    var classes: [String] { attribute("AXDOMClassList") ?? [] }

    func set(_ name: String, _ value: CFTypeRef) {
        AXUIElementSetAttributeValue(self, name as CFString, value)
    }

    @discardableResult
    func press() -> Bool {
        AXUIElementPerformAction(self, kAXPressAction as CFString) == .success
    }
}
