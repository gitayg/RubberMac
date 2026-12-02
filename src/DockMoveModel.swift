import CoreGraphics
import Foundation

// What a press on a Dock icon leads to, worked out from facts handed in, so the self-test can make them up. A running
// app's icon can be moved to another desktop when it has a window shown on an ordinary desktop of the icon's display
// and that display has two desktops or more. Never offered: RubberMAC itself, the Dock, Finder (its desktop is a window
// of the same process, and the move is per process), an app with a window in full screen (what the move does to a
// full-screen window wasn't measured), an app with a window on every desktop, and one with windows on another display.
enum DockMoveModel {
    struct App: Equatable {
        let pid: pid_t
        let name: String
        let bundleID: String?
        let isHidden: Bool
    }

    struct Desktop: Equatable {
        let space: UInt64
        let name: String
    }

    // A window as the window server has it: on which Spaces, and whether it's shown there (not minimized or closed).
    struct Window: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let spaces: [UInt64]
        let isOrderedIn: Bool
    }

    // The icon's app can be moved: its running copies, the desktops of the icon's display in Mission Control's order,
    // and its windows on them.
    struct Offer: Equatable {
        let url: URL
        let apps: [App]
        let desktops: [Desktop]
        let windows: [Window]

        var name: String { apps.first?.name ?? url.deletingPathExtension().lastPathComponent }
        // The desktops its windows are on.
        var holding: Set<UInt64> { Set(windows.flatMap(\.spaces)) }
    }

    enum Pass: Error, Equatable {
        case off, notRunningApp, unknownApp, itself, finder, dock, unreadable, oneDesktop, fullScreen, everyDesktop,
             otherDisplay, noWindows
    }

    enum MenuItem: Equatable {
        case move(space: UInt64, title: String, checked: Bool, enabled: Bool)
        case separator
        case quit(title: String)
        case dockMenu(title: String)
    }

    enum Drag: Equatable {
        case undecided, up, sideways
    }

    // A press moved this far has been dragged; held still this long, it's held (the Dock's own menu opens for that).
    static let dragDistance: CGFloat = 6
    static let holdTime: TimeInterval = 0.25

    static let desktopType = 0
    static let fullScreenType = 4

    // spaces: the icon's display's Spaces, as the window server lists them; fullScreen: full-screen Spaces on every
    // display; windows: the app's normal-layer windows on every desktop and full-screen Space. Nil when unreadable.
    static func offer(enabled: Bool, url: URL?, apps: [App], me: pid_t, spaces: [[String: Any]]?, fullScreen: Set<UInt64>,
                      windows: [Window]?, name: (UInt64, [[String: Any]]) -> String) -> Result<Offer, Pass> {
        guard enabled else { return .failure(.off) }
        guard let url else { return .failure(.notRunningApp) }
        guard !apps.isEmpty else { return .failure(.unknownApp) }
        if apps.contains(where: { $0.pid == me }) { return .failure(.itself) }
        if apps.contains(where: { $0.bundleID == "com.apple.finder" }) { return .failure(.finder) }
        if apps.contains(where: { $0.bundleID == "com.apple.dock" }) { return .failure(.dock) }
        guard let spaces, let windows else { return .failure(.unreadable) }
        let desktops = spaces.compactMap { space -> Desktop? in
            guard (space["type"] as? NSNumber)?.intValue == desktopType, let id = spaceID(space) else { return nil }
            return Desktop(space: id, name: name(id, spaces))
        }
        guard desktops.count >= 2 else { return .failure(.oneDesktop) }
        let hidden = Set(apps.filter(\.isHidden).map(\.pid))
        // A hidden app's windows aren't ordered in; all of them count.
        let shown = windows.filter { $0.isOrderedIn || hidden.contains($0.pid) }
        if shown.contains(where: { !fullScreen.isDisjoint(with: $0.spaces) }) { return .failure(.fullScreen) }
        if shown.contains(where: { $0.spaces.count > 1 }) { return .failure(.everyDesktop) }
        let here = Set(desktops.map(\.space))
        if shown.contains(where: { !Set($0.spaces).isSubset(of: here) }) { return .failure(.otherDisplay) }
        let onDesktops = shown.filter { !$0.spaces.isEmpty }
        guard !onDesktops.isEmpty else { return .failure(.noWindows) }
        return .success(Offer(url: url, apps: apps, desktops: desktops, windows: onDesktops))
    }

    // A desktop holding all of the app's windows is checked, and can't be chosen.
    static func menu(_ offer: Offer) -> [MenuItem] {
        let holding = offer.holding
        let moves = offer.desktops.map { desktop -> MenuItem in
            let all = holding == [desktop.space]
            return .move(space: desktop.space, title: "Move to \(desktop.name)", checked: all, enabled: !all)
        }
        return moves + [.separator, .quit(title: "Quit \(offer.name)"), .dockMenu(title: "Dock Menu…")]
    }

    // A right-click, ⌃ allowed, or a ⌃-click opens the menu; with ⌘, ⌥ or ⇧ it's the Dock's (⌥ gives its Force Quit).
    static func opensMenu(_ type: CGEventType, flags: UInt64) -> Bool {
        let held = flags & (Modifiers.control | Modifiers.command | Modifiers.option | Modifiers.shift)
        switch type {
        case .rightMouseDown: return held & ~Modifiers.control == 0
        case .leftMouseDown: return held == Modifiers.control
        default: return false
        }
    }

    // Where a press has gone, in CGEvent coordinates (y grows downward): undecided within dragDistance, then up when
    // it went more up than sideways, else sideways (down counts as sideways: the Dock has it).
    static func drag(from start: CGPoint, to point: CGPoint) -> Drag {
        let dx = point.x - start.x, up = start.y - point.y
        guard hypot(dx, up) >= dragDistance else { return .undecided }
        return up > abs(dx) ? .up : .sideways
    }

    // The Spaces of the display a point is on: the only list when there's one (or displays share Spaces), else the one
    // named by the point's screen.
    static func spaces(of identifier: String?, in displays: [[String: Any]]) -> [[String: Any]]? {
        let display = displays.count == 1 ? displays.first
            : displays.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(identifier ?? "") == .orderedSame }
        return display.map { $0["Spaces"] as? [[String: Any]] ?? [] }
    }

    static func fullScreenSpaces(in displays: [[String: Any]]) -> Set<UInt64> {
        Set(displays.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
            .filter { ($0["type"] as? NSNumber)?.intValue == fullScreenType }.compactMap(spaceID))
    }

    static func spaceID(_ space: [String: Any]) -> UInt64? {
        ((space["ManagedSpaceID"] ?? space["id64"]) as? NSNumber)?.uint64Value
    }
}
