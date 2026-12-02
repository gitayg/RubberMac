import AppKit
import ApplicationServices

struct SwitcherEntry: SwitcherOrderable {
    let window: AXUIElement
    let pid: pid_t
    let windowID: CGWindowID?
    let appName: String
    let title: String
    let isMinimized: Bool
    // In Accessibility coordinates (origin at the top left of the primary screen).
    let frame: CGRect?
    // False for a window on a Space the screen isn't showing (another desktop or a full-screen app).
    var isOnCurrentSpace = true
    // The Spaces the window server has it on; empty when it doesn't know.
    var spaces: [UInt64] = []
}

// Collects the switchable windows of every regular app, on every Space, in switch order.
enum SwitcherSource {
    struct App {
        let pid: pid_t
        let name: String
        let isHidden: Bool
    }

    // A hung app would otherwise block each AX call for the 6 s default.
    private static let timeout: Float = 0.25

    // recent: window IDs in the order they last had focus, most recent first.
    static func snapshot(recent: [CGWindowID] = []) -> [SwitcherEntry] {
        snapshot(of: regularApps(), recent: recent)
    }

    // Any thread: the windows of just these apps, in switch order.
    static func snapshot(of apps: [App], recent: [CGWindowID]) -> [SwitcherEntry] {
        reading(of: apps, recent: recent).entries
    }

    // Any thread: the same, and the apps that didn't answer in time for their window list or a window's details (busy
    // Office apps on a loaded Mac, 2026-11-22): any of their windows may be missing, so they aren't apps without them.
    static func reading(of apps: [App], recent: [CGWindowID]) -> (entries: [SwitcherEntry], unread: Set<pid_t>) {
        let read = collected(apps)
        return (SwitcherModel.ordered(read.entries, recent: recent, zOrder: zOrder()), read.unread)
    }

    // Main thread: Alt-Tab's windows by desktop, the one showing first, and the groups they make, named once there
    // are two.
    static func grouped(recent: [CGWindowID]) -> (entries: [SwitcherEntry], groups: [SwitcherGroups.Group]) {
        let displays = Desktops.managedDisplaySpaces() ?? []
        let z = zOrder()
        let ordered = SwitcherModel.ordered(collect(regularApps()), recent: recent, zOrder: z)
        let spaces = SwitcherGroups.spaces(in: displays)
        let (entries, groups) = SwitcherGroups.grouped(ordered, recent: recent, onScreen: Set(z), spaces: spaces)
        guard groups.count > 1 else { return (entries, groups) }
        let names = SwitcherGroups.names(in: displays, of: Set(groups.flatMap(\.spaces)), lookup: SwitcherGroups.boundedLookup)
        return (entries, SwitcherGroups.named(groups, spaces: spaces, names: names, screenName: SwitcherGroups.screenName))
    }

    // Main thread: who's running. Some listed apps have no process behind them (pid -1; seen for Preview and QuickTime).
    static func regularApps() -> [App] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier > 0 && $0.processIdentifier != me }
            .map { App(pid: $0.processIdentifier, name: $0.localizedName ?? "", isHidden: $0.isHidden) }
    }

    // Off the main thread: lists the windows so the elements of windows on other Spaces are found before Alt-Tab.
    static func warm(_ apps: [App]) {
        DispatchQueue.global(qos: .utility).async { _ = collect(apps) }
    }

    // Any thread. Accessibility only lists the current Space's windows (and minimized and hidden ones); the window
    // server knows the windows on every Space, and the ones Accessibility left out are reached through SpaceElements.
    static func collect(_ apps: [App]) -> [SwitcherEntry] {
        collected(apps).entries
    }

    private static func collected(_ apps: [App]) -> (entries: [SwitcherEntry], unread: Set<pid_t>) {
        let spaces = SpaceWindows.spaces()
        let server = spaces.flatMap { SpaceWindows.windows(of: Set(apps.map(\.pid)), on: $0.user) } ?? []
        let byApp = Dictionary(grouping: server, by: \.pid)
        // One app per thread, so the slowest app sets the cost rather than the sum of them all.
        var perApp = [(entries: [SwitcherEntry], answered: Bool)](repeating: ([], true), count: apps.count)
        perApp.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: apps.count) { i in
                out[i] = entries(of: apps[i], server: byApp[apps[i].pid] ?? [], current: spaces?.current)
            }
        }
        SpaceElements.keep(pids: Set(apps.map(\.pid)), windows: Set(server.map(\.id)))
        return (perApp.flatMap(\.entries), Set(apps.indices.filter { !perApp[$0].answered }.map { apps[$0].pid }))
    }

    private static func zOrder() -> [CGWindowID] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return SwitcherModel.layerZeroIDs(info as? [[String: Any]] ?? [])
    }

    // AX.windows(of:) builds its own app element, which can't carry our timeout, so ask directly.
    // server: the app's windows on every user Space; current: the Spaces on screen (nil without the window server).
    // answered: false when the app didn't list its windows, or didn't give a listed window's details before the timeout.
    private static func entries(of app: App, server: [SpaceWindows.Window],
                                current: Set<UInt64>?) -> (entries: [SwitcherEntry], answered: Bool) {
        let element = AX.app(app.pid)
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return ([], false) }
        let spacesOf = Dictionary(server.map { ($0.id, Set($0.spaces)) }, uniquingKeysWith: { first, _ in first })
        func onCurrentSpace(_ id: CGWindowID?) -> Bool {
            guard let current, let id, let spaces = spacesOf[id] else { return true }
            return !spaces.isDisjoint(with: current)
        }

        var listed: [CGWindowID: AXUIElement] = [:]
        var answered = true
        var result: [SwitcherEntry] = windows.compactMap { window in
            AXUIElementSetMessagingTimeout(window, timeout)
            let id = AX.windowID(of: window)
            if let id { listed[id] = window }
            let (subrole, minimized, title, frame, inTime) = attributes(of: window)
            if !inTime { answered = false }
            guard SwitcherModel.keeps(subrole: subrole, minimized: minimized, appHidden: app.isHidden) else { return nil }
            return SwitcherEntry(window: window, pid: app.pid, windowID: id, appName: app.name,
                                 title: SwitcherModel.displayTitle(title, appName: app.name), isMinimized: minimized,
                                 frame: frame, isOnCurrentSpace: onCurrentSpace(id),
                                 spaces: id.flatMap { spacesOf[$0] }.map { $0.sorted() } ?? [])
        }
        SpaceElements.remember(pid: app.pid, listed)

        // A window left out on the current Space is closed: Accessibility lists all the others there.
        guard let current else { return (result, answered) }
        var missing: [CGWindowID: Bool] = [:]
        for window in server where listed[window.id] == nil && Set(window.spaces).isDisjoint(with: current) {
            let orderedIn = SpaceWindows.isOrderedIn(window.id) ?? true
            guard let element = SpaceElements.element(pid: app.pid, window: window.id) else {
                missing[window.id] = orderedIn
                continue
            }
            AXUIElementSetMessagingTimeout(element, timeout)
            let (subrole, minimized, title, frame, _) = attributes(of: element)
            // No longer answering: closed, or shown again as a new element.
            if subrole == nil && AX.string(element, kAXRoleAttribute) == nil {
                SpaceElements.forget(pid: app.pid, window: window.id)
                missing[window.id] = orderedIn
                continue
            }
            // A hidden app's windows aren't ordered in, so there the rule is the one for windows Accessibility lists.
            let keeps = app.isHidden ? SwitcherModel.keeps(subrole: subrole, minimized: minimized, appHidden: true)
                : SwitcherModel.keepsElsewhere(subrole: subrole, minimized: minimized, orderedIn: orderedIn)
            guard keeps else { continue }
            result.append(SwitcherEntry(window: element, pid: app.pid, windowID: window.id, appName: app.name,
                                        title: SwitcherModel.displayTitle(title, appName: app.name),
                                        isMinimized: minimized, frame: frame, isOnCurrentSpace: false, spaces: window.spaces))
        }
        if !missing.isEmpty && SpaceWindows.canFindElements { SpaceElements.find(pid: app.pid, missing) }
        return (result, answered)
    }

    // One round trip for all the attributes; a failed one comes back as an AXError value, not the type asked for.
    // inTime: false when the app didn't answer before the timeout (a closed window's element is no longer valid instead).
    private static func attributes(of window: AXUIElement)
        -> (subrole: String?, minimized: Bool, title: String?, frame: CGRect?, inTime: Bool) {
        let names = [kAXSubroleAttribute, kAXMinimizedAttribute, kAXTitleAttribute, kAXPositionAttribute,
                     kAXSizeAttribute] as CFArray
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(window, names, [], &values)
        guard error == .success, let list = values as? [AnyObject], list.count == 5 else {
            return (nil, false, nil, nil, error != .cannotComplete)
        }
        var origin = CGPoint.zero, size = CGSize.zero
        let hasFrame = CFGetTypeID(list[3]) == AXValueGetTypeID() && CFGetTypeID(list[4]) == AXValueGetTypeID()
            && AXValueGetValue(list[3] as! AXValue, .cgPoint, &origin) && AXValueGetValue(list[4] as! AXValue, .cgSize, &size)
        return (list[0] as? String, (list[1] as? NSNumber)?.boolValue ?? false, list[2] as? String,
                hasFrame ? CGRect(origin: origin, size: size) : nil, true)
    }
}
