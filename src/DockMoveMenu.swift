import AppKit
import Synchronization

// A right-click (or ⌃-click) on an icon DockMoveModel offers to move: the press and its release are swallowed, so the
// Dock never opens its menu, and RubberMAC's own opens at the pointer. Every other click goes on untouched, and so does
// everything while that menu is open (a click outside it closes it, as with any menu). Runs on the pointer tap's thread.
final class DockMoveClicks: TapHandler {
    var isEnabled = false
    var isActive: Bool { isEnabled }

    var offerAt: (CGPoint) -> DockMoveModel.Offer? = { _ in nil }
    var isMenuOpen: () -> Bool = { false }
    // Main queue: the menu to open, at the press's point in CGEvent coordinates.
    var onMenu: (DockMoveModel.Offer, CGPoint) -> Void = { _, _ in }

    // A press taken, so its drags and its release are swallowed too.
    private var right = false
    private var left = false

    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        // Only real clicks: one that software posted and marked (RubberMAC's own hand-ons among them) goes on untouched.
        guard event.getIntegerValueField(.eventSourceUserData) == 0 else { return event }
        switch type {
        case .rightMouseDown, .leftMouseDown:
            if type == .rightMouseDown { right = false } else { left = false }
            guard isEnabled, DockMoveModel.opensMenu(type, flags: event.flags.rawValue), !isMenuOpen(),
                  let offer = offerAt(event.location) else { return event }
            if type == .rightMouseDown { right = true } else { left = true }
            let point = event.location
            DispatchQueue.main.async { [onMenu] in onMenu(offer, point) }
            return nil
        case .rightMouseDragged: return right ? nil : event
        case .leftMouseDragged: return left ? nil : event
        case .rightMouseUp:
            guard right else { return event }
            right = false
            return nil
        case .leftMouseUp:
            guard left else { return event }
            left = false
            return nil
        default:
            return event
        }
    }

    func tapWasDisabled() {
        right = false
        left = false
    }
}

// The menu itself: "Move to <desktop>" for each desktop of the icon's display (the one holding all of the app's windows
// checked and not to be chosen), Quit, and "Dock Menu…", which opens the Dock's own menu for the icon. It opens without
// bringing RubberMAC forward, so the app in front stays in front. Main thread.
final class DockMoveMenu: NSObject, NSMenuDelegate {
    let isOpen = Atomic<Bool>(false)
    var onMove: (DockMoveModel.Offer, UInt64) -> Void = { _, _ in }
    var onQuit: (DockMoveModel.Offer) -> Void = { _ in }
    // For the self-tests: the menu about to show, the row the pointer is on, and when it's gone.
    var onOpen: (NSMenu) -> Void = { _ in }
    var onHighlight: (NSMenuItem?) -> Void = { _ in }
    var onClose: () -> Void = {}
    private(set) var shown: NSMenu?

    // What an item stands for.
    final class Choice: NSObject {
        let offer: DockMoveModel.Offer
        let space: UInt64?
        init(_ offer: DockMoveModel.Offer, space: UInt64? = nil) {
            self.offer = offer
            self.space = space
        }
    }

    // Opens at the point (CGEvent coordinates) and returns once it's closed.
    func show(_ offer: DockMoveModel.Offer, at point: CGPoint) {
        guard !isOpen.load(ordering: .relaxed) else { return }
        let menu = build(DockMoveModel.menu(offer), offer: offer)
        menu.delegate = self
        shown = menu
        isOpen.store(true, ordering: .relaxed)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: primaryHeight - point.y), in: nil)
        isOpen.store(false, ordering: .relaxed)
        shown = nil
    }

    func build(_ items: [DockMoveModel.MenuItem], offer: DockMoveModel.Offer) -> NSMenu {
        let menu = NSMenu(title: offer.name)
        menu.autoenablesItems = false
        for item in items {
            switch item {
            case .move(let space, let title, let checked, let enabled):
                let row = NSMenuItem(title: title, action: #selector(move(_:)), keyEquivalent: "")
                row.target = self
                row.state = checked ? .on : .off
                row.isEnabled = enabled
                row.representedObject = Choice(offer, space: space)
                menu.addItem(row)
            case .separator:
                menu.addItem(.separator())
            case .quit(let title):
                let row = NSMenuItem(title: title, action: #selector(quit(_:)), keyEquivalent: "")
                row.target = self
                row.representedObject = Choice(offer)
                menu.addItem(row)
            case .dockMenu(let title):
                let row = NSMenuItem(title: title, action: #selector(dockMenu(_:)), keyEquivalent: "")
                row.target = self
                row.representedObject = Choice(offer)
                menu.addItem(row)
            }
        }
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) { onOpen(menu) }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) { onHighlight(item) }

    func menuDidClose(_ menu: NSMenu) {
        isOpen.store(false, ordering: .relaxed)
        onClose()
    }

    @objc func move(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice, let space = choice.space else { return }
        onMove(choice.offer, space)
    }

    @objc func quit(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice else { return }
        onQuit(choice.offer)
    }

    // Once this menu has gone, so the two are never open together.
    @objc func dockMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice else { return }
        DispatchQueue.main.async {
            guard let icon = Self.dockIcon(for: choice.offer.url) else { return log("desktops: the Dock's menu for \(choice.offer.name) can't be opened, its icon isn't found") }
            let error = AXUIElementPerformAction(icon, kAXShowMenuAction as CFString)
            if error != .success { log("desktops: the Dock didn't open its menu for \(choice.offer.name) (error \(error.rawValue))") }
        }
    }

    // The Dock's icon for an app, by its URL, wherever the Dock is now.
    static func dockIcon(for url: URL) -> AXUIElement? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AX.app(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let path = url.resolvingSymlinksInPath().path
        var lists: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &lists)
        for list in lists as? [AXUIElement] ?? [] {
            var items: CFTypeRef?
            AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &items)
            for item in items as? [AXUIElement] ?? [] where AX.string(item, kAXSubroleAttribute) == "AXApplicationDockItem" {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &value) == .success,
                      (value as? URL)?.resolvingSymlinksInPath().path == path else { continue }
                return item
            }
        }
        return nil
    }
}
