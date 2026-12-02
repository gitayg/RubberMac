import AppKit

// Which of the Dock's icons are dimmed, and where the dimming goes. Pure, so the self-test can hand it made-up Docks.
// An app is dimmed when it has windows and every one of them is on another desktop or full-screen Space. Never dimmed:
// an app with no windows (nothing of it is anywhere), one the window server can't place (it can't be told), Finder
// (its desktop is on every desktop), RubberMAC itself, apps not running, and folders, the Trash and separators. Copies
// of one app share an icon each but can't be told apart through the Dock, so they're dimmed only all together.
enum DockDimModel {
    struct Item: Equatable {
        let isApp: Bool
        // The app's bundle, symlinks resolved.
        let path: String?
        // In Accessibility coordinates (origin at the top left of the primary screen).
        let frame: CGRect
        let isRunning: Bool
    }

    struct App: Equatable {
        let pid: pid_t
        let path: String
        let bundleID: String?
    }

    static let finder = "com.apple.finder"

    // windows: for each process, whether each of its windows is on a Space showing now (true too when the window
    // server can't place it, as SwitcherEntry.isOnCurrentSpace has it).
    static func dimmed(_ items: [Item], apps: [App], windows: [pid_t: [Bool]], me: pid_t) -> [Int] {
        items.indices.filter { i in
            let item = items[i]
            guard item.isApp, item.isRunning, let path = item.path else { return false }
            let copies = apps.filter { $0.path == path }
            guard !copies.isEmpty, !copies.contains(where: { $0.pid == me || $0.bundleID == finder }) else { return false }
            let shown = copies.flatMap { windows[$0.pid] ?? [] }
            return !shown.isEmpty && !shown.contains(true)
        }
    }

    // The icon's rounded square inside its Dock item. Measured on macOS 27 at a 62-point tile: items are 66 × 82
    // with the icon centered and the running dot under it, outside this square. Apple's icon grid draws the shape at
    // 824 of 1024 points, rounded at 185.4 of them.
    static let tileMargin: CGFloat = 4
    static let shapeScale: CGFloat = 824.0 / 1024.0
    static let cornerScale: CGFloat = 185.4 / 824.0

    static func iconSquare(of item: CGRect) -> CGRect {
        let side = ((min(item.width, item.height) - tileMargin) * shapeScale).rounded()
        return CGRect(x: (item.midX - side / 2).rounded(), y: (item.midY - side / 2).rounded(), width: side, height: side)
    }

    static func cornerRadius(of square: CGRect) -> CGFloat { (square.width * cornerScale).rounded() }

    // Where the strip of icons is on the screens: none of it (hidden past an edge), part (sliding in or out) or all.
    enum Showing: Equatable { case hidden, partly, fully }

    static func showing(strip: CGRect, screens: [CGRect]) -> Showing {
        let visible = screens.map { $0.intersection(strip) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        guard let largest = visible.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return .hidden }
        return largest.width * largest.height >= strip.width * strip.height - 1 ? .fully : .partly
    }

    // Where the veils' window goes, in Accessibility's coordinates, or nil for none: nothing dimmed, the Dock hidden past
    // its edge, the pointer over a magnifying Dock, or a strip that has grown or shrunk since its items were read.
    static func overlayFrame(strip: CGRect?, itemsStrip: CGRect, screens: [CGRect], dimmed: Int, pointerOverDock: Bool) -> CGRect? {
        guard dimmed > 0, !pointerOverDock, let strip, strip.size == itemsStrip.size,
              showing(strip: strip, screens: screens) != .hidden else { return nil }
        return strip
    }

    // The dimmed icons' squares, relative to the strip, for drawing in a window that sits on the strip.
    static func squares(_ items: [Item], dimmed: [Int], strip: CGRect) -> [CGRect] {
        dimmed.map { iconSquare(of: items[$0].frame).offsetBy(dx: -strip.minX, dy: -strip.minY) }
    }

    // A window's frame in AppKit's coordinates (origin at the bottom left of the primary screen) for a rectangle in
    // Accessibility's.
    static func appKitFrame(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    // Where the pointer is at the Dock: its strip and a band around it, which takes in the screen's last points under a
    // hidden strip (where the pointer brings an auto-hidden Dock up) and the gap under one in view.
    static func revealZone(strip: CGRect, margin: CGFloat = 12) -> CGRect {
        strip.insetBy(dx: -margin, dy: -margin)
    }
}
