import AppKit

// Which windows were on the extra screen, kept for each computer, so they go back to it when it connects, whatever
// other screens the Mac has by then. LayoutKeeper remembers whole setups; these screens come and go on their own.
final class ExtraScreenWindows {
    struct Entry: Codable, Equatable {
        // For a window on the extra screen, the frame is measured from that screen's corner, so the screen can move.
        var window: LayoutWindow
        var pid: Int32
        var id: UInt32?
        var wasOn: Bool
    }

    struct Live {
        var window: LayoutWindow
        var pid: Int32
        var id: UInt32?
        var element: AXUIElement?
    }

    // After a screen comes or goes macOS shuffles windows, some onto this one; that isn't where anyone put them.
    var quiet: TimeInterval = 15
    var now: () -> Date = Date.init
    var displays: () -> [CGDirectDisplayID] = ExtraScreenDisplay.active
    var live: () -> [Live] = ExtraScreenWindows.liveWindows
    var move: (Live, CGRect) -> Void = { window, frame in window.element.map { AX.setFrame($0, frame) } }

    private let file: URL
    private var saved: [String: [Entry]]
    private var known: [CGDirectDisplayID] = []
    private var changed = Date.distantPast
    // What goes back to each computer's screen that's on, and which of it has.
    private var pending: [String: [Entry]] = [:]
    private var done: [String: Set<Int>] = [:]

    init(file: URL) {
        self.file = file
        saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: [Entry]].self, from: $0) } ?? [:]
    }

    func entries(_ device: String) -> [Entry] { saved[device] ?? [] }

    // Call when the Mac's screens may have changed.
    func screensChanged() {
        let current = displays().sorted()
        guard current != known else { return }
        known = current
        changed = now()
    }

    // False when it isn't a good moment, and what was saved before stays.
    @discardableResult
    func save(_ device: String, screen: CGRect) -> Bool {
        screensChanged()
        guard now().timeIntervalSince(changed) >= quiet else { return false }
        let all = live()
        // None at all means the Mac is locked or the apps aren't answering.
        guard !all.isEmpty else { return false }
        // An app that isn't open now keeps its places for when it is, as after the Mac restarts.
        let open = Set(all.map(\.window.bundleID))
        let closed = entries(device).filter { $0.wasOn && !open.contains($0.window.bundleID) }
        let entries = closed + all.map { item in
            let on = screen.contains(CGPoint(x: item.window.frame.midX, y: item.window.frame.midY))
            var window = item.window
            if on { window.frame = window.frame.offsetBy(dx: -screen.minX, dy: -screen.minY) }
            return Entry(window: window, pid: item.pid, id: item.id, wasOn: on)
        }
        guard entries != saved[device] else { return true }
        saved[device] = entries
        write()
        return true
    }

    func forget(_ device: String) {
        saved[device] = nil
        pending[device] = nil
        write()
    }

    private func write() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }

    // From now on putBack takes this computer's windows back to its screen, each one once: moved elsewhere after that,
    // it's left there.
    func connected(_ device: String) {
        pending[device] = entries(device)
        done[device] = []
    }

    func again(_ device: String) { done[device] = [] }

    // Whether this app, just opened, had windows on the screen that haven't come back yet.
    func wants(_ bundleID: String, _ device: String) -> Bool {
        waiting(device).contains { $0.window.bundleID == bundleID }
    }

    private func waiting(_ device: String) -> [Entry] {
        (pending[device] ?? []).enumerated().filter { $1.wasOn && done[device]?.contains($0) != true }.map(\.element)
    }

    // Returns how many windows were moved.
    @discardableResult
    func putBack(_ device: String, screen: CGRect) -> Int {
        guard !waiting(device).isEmpty, let pending = pending[device] else { return 0 }
        let current = live()
        var moved = 0
        for (s, c) in Self.pairs(pending, current) where pending[s].wasOn && done[device, default: []].insert(s).inserted && !current[c].window.minimized {
            let target = Self.fit(pending[s].window.frame.offsetBy(dx: screen.minX, dy: screen.minY), in: screen)
            guard !LayoutMatcher.isSame(current[c].window.frame, target) else { continue }
            move(current[c], target)
            moved += 1
        }
        return moved
    }

    // Which window now is which saved one. The window server's number says so exactly for as long as its app runs, so
    // one that's gone from a running app was closed, and no other takes its place. An app opened again since goes by
    // title, or by being its app's only window then and now; anything less sure stays where it is.
    static func pairs(_ saved: [Entry], _ current: [Live]) -> [(saved: Int, current: Int)] {
        var free = Array(current.indices), pairs: [(saved: Int, current: Int)] = [], left: [Int] = []
        let running = Set(current.map(\.pid))
        func pair(_ s: Int, where isIt: (Live) -> Bool) -> Bool {
            guard let i = free.firstIndex(where: { current[$0].window.bundleID == saved[s].window.bundleID && isIt(current[$0]) }) else { return false }
            pairs.append((s, free.remove(at: i)))
            return true
        }
        for (s, entry) in saved.enumerated() {
            if let id = entry.id, pair(s, where: { $0.id == id && $0.pid == entry.pid }) { continue }
            if entry.id == nil || !running.contains(entry.pid) { left.append(s) }
        }
        for s in left {
            let window = saved[s].window
            if !window.title.isEmpty, pair(s, where: { $0.window.title == window.title }) { continue }
            let only = saved.filter { $0.window.bundleID == window.bundleID }.count == 1
                && current.filter { $0.window.bundleID == window.bundleID }.count == 1
            if only { _ = pair(s) { _ in true } }
        }
        return pairs
    }

    // The other screen may be smaller than it was.
    static func fit(_ frame: CGRect, in screen: CGRect) -> CGRect {
        guard !screen.contains(frame), !LayoutMatcher.isOnScreen(frame, screens: [screen.insetBy(dx: 60, dy: 60)]) else { return frame }
        let size = CGSize(width: min(frame.width, screen.width), height: min(frame.height, screen.height))
        return CGRect(origin: CGPoint(x: min(max(frame.minX, screen.minX), screen.maxX - size.width),
                                      y: min(max(frame.minY, screen.minY), screen.maxY - size.height)), size: size)
    }

    private static func liveWindows() -> [Live] {
        guard AX.isTrusted else { return [] }
        return LayoutWindows.appsByBundle().flatMap { bundleID, apps in
            LayoutWindows.windows(of: apps).map {
                Live(window: LayoutWindow(bundleID: bundleID, appName: apps[0].localizedName ?? bundleID, title: $0.title, index: $0.index,
                                          frame: $0.frame, minimized: $0.minimized),
                     pid: $0.pid, id: AX.windowID(of: $0.element), element: $0.element)
            }
        }
    }
}
