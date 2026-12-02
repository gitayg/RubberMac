import AppKit
import CryptoKit

// What the live tests of the fences and the Dock's grouping share: posting pointer moves and clicks (a click only where
// the window server has one of the test's own windows on top), bringing an auto-hidden Dock up by pushing the pointer at
// its edge as a hand does, pictures, the Dock's preferences file's md5, and the lines (DockMoveTrail, so a run cut short
// still shows how far it got). --selftest deskbar-live [folder] is dockgroup-live's read-only half.
final class DockLiveRig {
    // Marks the test's clicks, so RubberMAC's Dock handlers (in the app running beside it too) leave them alone.
    static let marker: Int64 = 0x5354_4754_5354  // "STGTST"
    static let plistURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/com.apple.dock.plist")

    let trail = DockMoveTrail()
    let dock = DockDimDock()
    let screens = DockDimmer.screens()
    let source = CGEventSource(stateID: .hidSystemState)
    let savedPointer = CGEvent(source: nil)?.location ?? .zero
    var bottomEdge: CGFloat { (screens.first?.maxY ?? 0) - 1 }
    var middle: CGPoint { CGPoint(x: (screens.first?.midX ?? 500).rounded(), y: (screens.first?.midY ?? 400).rounded()) }

    func say(_ line: String) { trail.add(line) }
    func check(_ ok: Bool, _ what: String) { trail.add("\(ok ? "ok  " : "FAIL") \(what)", failed: !ok) }

    func pump(_ seconds: TimeInterval) {
        let until = Date(timeIntervalSinceNow: seconds)
        repeat {
            if let event = NSApp.nextEvent(matching: .any, until: min(until, Date(timeIntervalSinceNow: 0.005)), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        } while Date() < until
    }

    // Milliseconds until the condition held, nil if it didn't within seconds.
    func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Int? {
        let begin = Date()
        while -begin.timeIntervalSinceNow < seconds {
            if condition() { return Int(-begin.timeIntervalSinceNow * 1000) }
            pump(0.02)
        }
        return condition() ? Int(seconds * 1000) : nil
    }

    func move(to point: CGPoint, dy: Int64 = 0) {
        let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventDeltaY, value: dy)
        event?.post(tap: .cghidEventTap)
    }

    func shown() -> CGRect? {
        dock.stripFrame().flatMap { DockDimModel.showing(strip: $0, screens: screens) == .fully ? $0 : nil }
    }

    // A Dock that has just hidden doesn't always come up for a push (seen in the Move-to test), so it's tried again,
    // arriving at the edge afresh from the middle of the screen. Milliseconds until it was up and still.
    @discardableResult
    func bringUp() -> Int? {
        let begin = Date()
        for attempt in 0..<4 where shown() == nil {
            guard let hidden = dock.stripFrame() else { break }
            if attempt > 0 {
                move(to: CGPoint(x: hidden.midX.rounded(), y: (bottomEdge / 2).rounded()))
                pump(0.8)
            }
            let edge = CGPoint(x: hidden.midX.rounded(), y: bottomEdge)
            _ = waitFor(2) {
                move(to: edge, dy: 6)
                pump(0.015)
                return shown() != nil
            }
        }
        var settled: CGRect?
        _ = waitFor(2) {
            let now = shown()
            defer { settled = now; pump(0.05) }
            return now != nil && now == settled
        }
        return shown() == nil ? nil : Int(-begin.timeIntervalSinceNow * 1000)
    }

    func away() {
        CGWarpMouseCursorPosition(middle)
        move(to: middle)
    }

    // Front to back, the windows on screen.
    func windows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    static func number(_ info: [String: Any]) -> CGWindowID? { (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    static func bounds(_ info: [String: Any]) -> CGRect? { (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }

    func onScreen(_ id: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              info[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }
        return Self.bounds(info)
    }

    // The window a click there would reach: the frontmost on screen containing the point, leaving out what's all but
    // invisible and the Dock's own screen-wide window (it draws only its name labels; clicks go through its clear parts).
    func top(at point: CGPoint) -> [String: Any]? {
        windows().first { info in
            guard let bounds = Self.bounds(info), bounds.contains(point), ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) >= 0.05
            else { return false }
            let dockWide = info[kCGWindowOwnerName as String] as? String == "Dock" && bounds.width >= (screens.first?.width ?? 0) - 1
            return !dockWide
        }
    }

    // A click only where one of these windows is on top; otherwise none, and why.
    @discardableResult
    func click(at point: CGPoint, mine: Set<CGWindowID>) -> Bool {
        guard let top = top(at: point), let id = Self.number(top), mine.contains(id) else {
            say("note: no click at \(point): on top there is \(top(at: point)?[kCGWindowOwnerName as String] ?? "nothing"), not the test's own window")
            return false
        }
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            event?.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            event?.post(tap: .cghidEventTap)
            pump(0.05)
        }
        return true
    }

    // The windows of another RubberMAC running beside this one (its own desktop bar's fences among them).
    func otherRubberMACWindows() -> [CGWindowID] {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .map(\.processIdentifier).filter { $0 != getpid() })
        return windows().filter { pids.contains(($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0) }.compactMap(Self.number)
    }

    func putPointerBack() {
        CGWarpMouseCursorPosition(savedPointer)
        move(to: savedPointer)
    }

    static func md5() -> String {
        (try? Data(contentsOf: plistURL)).map { Insecure.MD5.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "unreadable"
    }

    static func median(_ values: [Double]) -> String {
        let sorted = values.sorted()
        return sorted.isEmpty ? "-" : String(format: "%.2f ms (max %.2f, n %d)", sorted[sorted.count / 2], sorted.last!, sorted.count)
    }

    // Why a live run can't go ahead here, nil when it can.
    static func skipReason() -> String? {
        guard AX.isTrusted else { return "skipped: accessibility not trusted" }
        guard CGPreflightScreenCaptureAccess() else { return "skipped: Screen Recording isn't allowed, so the fences can't be looked at" }
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else { return "skipped: the screen is locked" }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle >= 20 else { return "skipped: the Mac was in use \(Int(idle)) s ago; run it after 20 s without typing or the mouse" }
        guard FullScreenDock.dockEdge() == .bottom else { return "skipped: the Dock isn't at the bottom, where this test looks for it" }
        guard Desktops.row() != nil else { return "skipped: the list of desktops can't be read" }
        return nil
    }
}

// A pid the live tests' watchdog thread reads.
final class DockLivePID: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    var value: pid_t {
        get { lock.lock(); defer { lock.unlock() }; return pid }
        set { lock.lock(); pid = newValue; lock.unlock() }
    }
}

extension DesktopBar {
    static func liveSelfTestReport(folder: URL?) -> String {
        DockGrouper.liveSelfTestReport(mode: "--no-dock-writes", folder: folder)
    }
}
