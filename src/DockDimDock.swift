import AppKit

// The Dock's strip of icons and its items, read through Accessibility (34 items in about 1.8 ms; the strip alone in
// one call). Its list element is kept and found again when the Dock restarts. Not thread-safe: one queue only.
final class DockDimDock {
    private static let timeout: Float = 0.1
    private var list: (pid: pid_t, element: AXUIElement)?

    private func strip() -> AXUIElement? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        else { list = nil; return nil }
        if let list, list.pid == pid { return list.element }
        let app = AX.app(pid)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &value) == .success,
              let element = (value as? [AXUIElement])?.first(where: { AX.string($0, kAXRoleAttribute) == kAXListRole }) else { return nil }
        AXUIElementSetMessagingTimeout(element, Self.timeout)
        list = (pid, element)
        return element
    }

    // In Accessibility coordinates; while hidden it sits just past its screen's edge.
    func stripFrame() -> CGRect? {
        guard let element = strip() else { return nil }
        if let frame = AX.frame(of: element) { return frame }
        list = nil
        return strip().flatMap(AX.frame(of:))
    }

    func items() -> (strip: CGRect, items: [DockDimModel.Item])? {
        guard let element = strip(), let frame = AX.frame(of: element) else { list = nil; return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let icons = value as? [AXUIElement] else { return nil }
        let names = [kAXSubroleAttribute, kAXURLAttribute, kAXPositionAttribute, kAXSizeAttribute, "AXIsApplicationRunning"] as CFArray
        let items = icons.compactMap { icon -> DockDimModel.Item? in
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(icon, names, [], &values) == .success,
                  let list = values as? [AnyObject], list.count == 5 else { return nil }
            var origin = CGPoint.zero, size = CGSize.zero
            guard CFGetTypeID(list[2]) == AXValueGetTypeID(), CFGetTypeID(list[3]) == AXValueGetTypeID(),
                  AXValueGetValue(list[2] as! AXValue, .cgPoint, &origin), AXValueGetValue(list[3] as! AXValue, .cgSize, &size)
            else { return nil }
            let isApp = list[0] as? String == "AXApplicationDockItem"
            let path = (list[1] as? URL).map { $0.resolvingSymlinksInPath().path }
            return DockDimModel.Item(isApp: isApp, path: isApp ? path : nil, frame: CGRect(origin: origin, size: size),
                                     isRunning: (list[4] as? NSNumber)?.boolValue ?? false)
        }
        return (frame, items)
    }
}
