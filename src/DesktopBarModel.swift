import AppKit

// When the desktop bar's fences are up and where they stand by the Dock. Pure, so the self-test can hand it made-up
// Docks. Rectangles are in Accessibility's coordinates (origin at the top left of the primary screen), as the Dock's
// strip is read. What the fences are and where each goes along the strip: DesktopFenceModel.
enum DesktopBarModel {
    // Between the Dock's strip (or its magnified icons) and the fences.
    static let gap: CGFloat = 4
    // How long the fences stay up after the desktop changes, for a Dock that doesn't hide.
    static let afterChange: TimeInterval = 1.5

    // How far magnified icons stand out past the strip.
    static func lift(magnifies: Bool, tileSize: CGFloat, largeSize: CGFloat) -> CGFloat {
        magnifies ? max(0, largeSize - tileSize) : 0
    }

    // Where the strip stands in view: as it is if it's in view; else at the top it last had in view, centred where it is
    // now (a hidden strip can read a different height from a shown one, seen live, so its size isn't trusted); else moved
    // up from just past the screen's bottom to 10 points above it, where it stands here (measured: 997–999 to 1070 on a
    // 1080-point screen, hidden at 1080).
    static let dockMargin: CGFloat = 10

    static func shownStrip(_ strip: CGRect, lastShown: CGRect?, screen: CGRect?) -> CGRect {
        guard let screen else { return lastShown ?? strip }
        if screen.contains(strip) { return strip }
        if let lastShown { return CGRect(x: strip.midX - lastShown.width / 2, y: lastShown.minY, width: lastShown.width, height: lastShown.height) }
        return CGRect(x: strip.minX, y: screen.maxY - dockMargin - strip.height, width: strip.width, height: strip.height)
    }

    // A fence and the gap between it and the strip: on the way from the Dock to a fence, and on it, the fences stay put.
    static func reach(bar: CGRect, edge: FullScreenDock.Edge, lift: CGFloat = 0) -> CGRect {
        let away = gap + lift
        switch edge {
        case .bottom: return CGRect(x: bar.minX, y: bar.minY, width: bar.width, height: bar.height + away)
        case .left: return CGRect(x: bar.minX - away, y: bar.minY, width: bar.width + away, height: bar.height)
        case .right: return CGRect(x: bar.minX, y: bar.minY, width: bar.width + away, height: bar.height)
        }
    }

    struct State: Equatable {
        var stripShowing: DockDimModel.Showing
        // An auto-hidden Dock, or the Dock of a full-screen Space: in view only while used.
        var dockHides: Bool
        var pointerAtDock: Bool
        // The pointer on a fence or on its way there from the Dock, while they're up.
        var pointerHolding: Bool
        var sinceChange: TimeInterval
        var missionControl: Bool
        var hasFences: Bool
    }

    // The pointer on its way to a fence or on it holds the fences where they are, but only once they're up, and a hold
    // can't begin while the Dock slides into view: the fences then pass under a pointer still at the screen's edge, and
    // held there they would sit over the Dock's icons once they're up.
    static func holds(inReach: Bool, wasHolding: Bool, barUp: Bool, slidingIn: Bool) -> Bool {
        barUp && inReach && (wasHolding || !slidingIn)
    }

    // The strip moving away from its screen's edge, into view: by its side at that edge, so a strip that grows (seen:
    // 2 points taller, its bottom where it was) isn't taken for one sliding in.
    static func slidingIn(from old: CGRect, to new: CGRect, edge: FullScreenDock.Edge) -> Bool {
        switch edge {
        case .bottom: return new.maxY < old.maxY
        case .left: return new.minX > old.minX
        case .right: return new.maxX < old.maxX
        }
    }

    // A Dock that hides brings the fences with it; one that doesn't, only while the pointer is at it and for a moment
    // after the desktop changes, so they never cover the bottom of windows for good. Held up while the pointer is on one.
    static func shows(_ state: State) -> Bool {
        guard state.hasFences, !state.missionControl else { return false }
        if state.pointerHolding { return true }
        guard state.stripShowing != .hidden else { return false }
        return state.dockHides || state.pointerAtDock || state.sinceChange < afterChange
    }

    // From the desktop showing to another: which way and how many slides; nil for the one showing.
    static func steps(from current: Int, to target: Int) -> (direction: DesktopKeys.Direction, count: Int)? {
        guard target != current else { return nil }
        return (target > current ? .right : .left, abs(target - current))
    }
}
