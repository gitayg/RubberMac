import AppKit

// Finds a screen's open windows and moves them into its tiles, through Accessibility. Off the main thread, and each app
// on a thread of its own, so one that hangs holds up only its own windows. Nothing is raised or activated.
enum WindowTilesMover {
    // A hung app would otherwise hold each question for the 6 s default.
    private static let timeout: Float = 1

    private struct Window {
        let app: Int
        // 0 is the frontmost on the screen.
        let depth: Int
        let element: AXUIElement
        let frame: CGRect
    }

    enum Placing: Equatable {
        case placed(tooBig: Bool)
        case stuck
        case silent
    }

    // Only apps with a window on this screen are asked, so a hung app elsewhere costs nothing.
    static func arrange(on index: Int, of areas: [ScreenArea], grid: SnapGrid, apps: [WindowResetMover.App]) -> WindowTilesOutcome {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let seen = WindowTilesPlan.seen(info).filter { WindowTilesPlan.screen(of: $0.frame, in: areas) == index }
        let depths = Dictionary(seen.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let owners = Set(seen.map(\.pid))
        let asked = apps.filter { owners.contains($0.pid) }

        var outcome = WindowTilesOutcome()
        let read = atOnce(asked.count) { windows(of: asked[$0], number: $0, depths: depths) }
        outcome.silent = zip(asked, read).filter { !$1.answered }.map(\.0.name)

        let windows = read.flatMap(\.windows).sorted { $0.depth < $1.depth }
        let tiles = WindowTilesPlan.tiles(areas[index], grid), visible = areas[index].visible
        let targets = zip(windows, WindowTilesPlan.assign(windows.map(\.frame), to: tiles, within: visible)).map { ($0, tiles[$1]) }
        let placed = atOnce(asked.count) { app in
            var results: [Placing] = []
            for (window, tile) in targets where window.app == app && results.last != .silent {
                results.append(place(window.frame, in: tile, within: visible, frame: { AX.frame(of: window.element) },
                                     set: { AX.setFrame(window.element, $0) }))
            }
            return results
        }
        for (app, results) in zip(asked, placed) {
            for result in results {
                switch result {
                case .placed(let tooBig):
                    outcome.arranged += 1
                    if tooBig { outcome.tooBig.append(app.name) }
                case .stuck: outcome.stuck.append(app.name)
                case .silent: outcome.silent.append(app.name)
                }
            }
        }
        return outcome
    }

    // Moves one window from `start` into its tile. frame and set are the window's own, so the self-test can stand in.
    static func place(_ start: CGRect, in tile: CGRect, within visible: CGRect, frame: () -> CGRect?, set: (CGRect) -> Void) -> Placing {
        var now = start
        // Shrunk where it is first: how small the app lets it go decides where it goes, so it's moved only once.
        if now.width > tile.width || now.height > tile.height {
            set(CGRect(origin: now.origin, size: tile.size))
            guard let shrunk = frame() else { return .silent }
            now = shrunk
        }
        var goal: CGRect { CGRect(origin: WindowTilesPlan.origin(of: now.size, in: tile, within: visible), size: tile.size) }
        // A second time only if its size came out so that it belongs somewhere else.
        var asked: CGRect?
        for _ in 0..<2 where now != goal && asked != goal {
            asked = goal
            set(goal)
            guard let moved = frame() else { return .silent }
            now = moved
        }
        let off = max(abs(now.minX - goal.minX), abs(now.minY - goal.minY))
        guard off <= WindowResetGeometry.slack else { return .stuck }
        return .placed(tooBig: now.width > tile.width + WindowResetGeometry.slack || now.height > tile.height + WindowResetGeometry.slack)
    }

    // The app's ordinary windows among those on the screen. answered is false once it's too slow to answer: its windows
    // are then left where they are, and it isn't asked anything more.
    private static func windows(of app: WindowResetMover.App, number: Int, depths: [CGWindowID: Int]) -> (windows: [Window], answered: Bool) {
        let element = AX.app(app.pid)
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success else { return ([], false) }
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute, "AXFullScreen", kAXPositionAttribute, kAXSizeAttribute]
        var result: [Window] = []
        for window in value as? [AXUIElement] ?? [] {
            AXUIElementSetMessagingTimeout(window, timeout)
            guard let depth = AX.windowID(of: window).flatMap({ depths[$0] }) else { continue }
            var values: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(window, names as CFArray, [], &values)
            guard status != .cannotComplete else { return ([], false) }
            guard status == .success, let list = values as? [AnyObject], list.count == names.count,
                  WindowTilesPlan.isOrdinary(role: list[0] as? String, subrole: list[1] as? String,
                                             minimized: (list[2] as? NSNumber)?.boolValue == true,
                                             fullScreen: (list[3] as? NSNumber)?.boolValue == true),
                  let frame = frame(list[4], list[5]), frame.width > 0, frame.height > 0 else { continue }
            result.append(Window(app: number, depth: depth, element: window, frame: frame))
        }
        return (result, true)
    }

    // An attribute the window doesn't have comes back as an error value instead.
    private static func frame(_ position: AnyObject, _ size: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin), AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }

    private static func atOnce<T>(_ count: Int, _ body: (Int) -> T) -> [T] {
        var results = [T?](repeating: nil, count: count)
        results.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: count) { out[$0] = body($0) }
        }
        return results.map { $0! }
    }
}
