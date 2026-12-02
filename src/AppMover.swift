import AppKit

// Moves every window of an app to another desktop at once, as the Dock's "Assign To" does: the window server is told the
// app's process belongs to that desktop (SLSProcessAssignToSpace), which takes all its windows there in a few
// milliseconds, without switching desktop or changing the app in front, and then that it belongs to none (0) again, so
// its new windows open on the desktop showing, as before. The windows stay where they were taken. Another app's windows
// can't be moved one by one (each way of doing that was measured to do nothing), so it's the whole app: windows on
// several desktops all go to the one chosen, and so do its minimized ones. Only an ordinary desktop is a target. Then
// the windows' Spaces are read again to see they got there, and the outcome goes to the log. Main thread.
enum AppMover {
    enum Outcome: Equatable {
        case moved(windows: Int, ms: Int)
        case alreadyThere
        case refused(String)
        case failed(String)
    }

    // The system's side, swapped out by the self-test.
    struct System {
        var assign: (pid_t, UInt64) -> Int32? = { AppMover.assign($0, to: $1) }
        var spaces: (CGWindowID) -> [UInt64]? = { AppMover.spaces(of: $0) }
        var displays: () -> [[String: Any]]? = Desktops.managedDisplaySpaces
        var windows: (Set<pid_t>, Set<UInt64>) -> [DockMoveModel.Window]? = { AppMover.windows(of: $0, on: $1) }
        var name: (UInt64, [[String: Any]]) -> String = { AppMover.name(of: $0, among: $1) }
        var wait: (TimeInterval) -> Void = { usleep(useconds_t($0 * 1_000_000)) }
        var now: () -> Date = Date.init
        var report: (String) -> Void = { log($0) }
    }

    // How long the windows get to arrive, and how often they're looked at meanwhile.
    static let arrival: TimeInterval = 1
    static let step: TimeInterval = 0.01

    @discardableResult
    static func move(_ apps: [DockMoveModel.App], name: String, to space: UInt64, system: System = System()) -> Outcome {
        func done(_ outcome: Outcome, _ target: String) -> Outcome {
            switch outcome {
            case .moved(let windows, let ms):
                system.report("desktops: moved \(name) to \(target) (\(windows) window\(windows == 1 ? "" : "s") in \(ms) ms)")
            case .alreadyThere: system.report("desktops: \(name) is already on \(target)")
            case .refused(let why): system.report("desktops: didn't move \(name) to \(target): \(why)")
            case .failed(let why): system.report("desktops: couldn't move \(name) to \(target): \(why)")
            }
            return outcome
        }
        guard let displays = system.displays() else { return done(.failed("the list of desktops can't be read"), "Space \(space)") }
        let all = displays.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
        guard let row = displays.first(where: { ($0["Spaces"] as? [[String: Any]] ?? []).contains { DockMoveModel.spaceID($0) == space } }),
              let listed = all.first(where: { DockMoveModel.spaceID($0) == space }) else {
            return done(.refused("there's no such desktop"), "Space \(space)")
        }
        let target = system.name(space, row["Spaces"] as? [[String: Any]] ?? [])
        if apps.contains(where: { $0.pid == getpid() }) { return done(.refused("it's RubberMAC itself"), target) }
        if apps.contains(where: { $0.bundleID == "com.apple.finder" || $0.bundleID == "com.apple.dock" }) {
            return done(.refused("its desktop windows would go too"), target)
        }
        guard (listed["type"] as? NSNumber)?.intValue == DockMoveModel.desktopType else {
            return done(.refused("that's a full-screen app's Space, not a desktop"), target)
        }
        let fullScreen = DockMoveModel.fullScreenSpaces(in: displays)
        let user = Set(all.filter { [DockMoveModel.desktopType, DockMoveModel.fullScreenType].contains(($0["type"] as? NSNumber)?.intValue) }
            .compactMap(DockMoveModel.spaceID))
        guard let windows = system.windows(Set(apps.map(\.pid)), user) else { return done(.failed("its windows can't be read"), target) }
        let hidden = Set(apps.filter(\.isHidden).map(\.pid))
        let counted = windows.filter { $0.isOrderedIn || hidden.contains($0.pid) }
        if counted.contains(where: { !fullScreen.isDisjoint(with: $0.spaces) }) { return done(.refused("a window of it is in full screen"), target) }
        if counted.contains(where: { $0.spaces.count > 1 }) { return done(.refused("a window of it is on every desktop"), target) }
        guard !counted.isEmpty else { return done(.refused("it has no window on a desktop"), target) }
        if counted.allSatisfy({ $0.spaces == [space] }) { return done(.alreadyThere, target) }

        let started = system.now()
        var assigned: [pid_t] = []
        defer { for pid in assigned { _ = system.assign(pid, 0) } }
        for pid in Set(apps.map(\.pid)).sorted() {
            guard let rc = system.assign(pid, space) else { return done(.failed("the window server can't be asked (SLSProcessAssignToSpace missing)"), target) }
            assigned.append(pid)
            guard rc == 0 else { return done(.failed("the window server said \(rc)"), target) }
        }
        var arrived = false
        repeat {
            arrived = counted.allSatisfy { system.spaces($0.id) == [space] }
            if arrived { break }
            system.wait(step)
        } while system.now().timeIntervalSince(started) < arrival
        let ms = Int((system.now().timeIntervalSince(started) * 1000).rounded())
        guard arrived else {
            let still = counted.filter { system.spaces($0.id) != [space] }.count
            return done(.failed("\(still) of \(counted.count) windows still elsewhere after \(ms) ms"), target)
        }
        return done(.moved(windows: counted.count, ms: ms), target)
    }

    // A desktop's name as the name card and the Desktops page give it: renamed in RubberMAC, or "Desktop N".
    static func name(of space: UInt64, among spaces: [[String: Any]], store: DesktopNameStore = DesktopNameStore()) -> String {
        var lookup = DesktopNames.Lookup()
        lookup.app = { _ in nil }
        lookup.title = { _, _ in nil }
        lookup.windowOwners = { _ in [] }
        guard let found = DesktopNames.space(space, among: spaces, lookup: lookup) else { return "Space \(space)" }
        return DesktopNames.key(found).flatMap(store.name) ?? DesktopNames.defaultName(found)
    }

    // Any thread: the apps' normal-layer windows on these Spaces, and whether each is shown there.
    static func windows(of pids: Set<pid_t>, on spaces: Set<UInt64>) -> [DockMoveModel.Window]? {
        SpaceWindows.windows(of: pids, on: spaces)?.map {
            DockMoveModel.Window(id: $0.id, pid: $0.pid, spaces: $0.spaces.sorted(), isOrderedIn: SpaceWindows.isOrderedIn($0.id) ?? $0.isOnScreen)
        }
    }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias ProcessAssign = @convention(c) (Int32, Int32, UInt64) -> Int32
    private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let connection = dlsym(skyLight, "SLSMainConnectionID").map { unsafeBitCast($0, to: MainConnection.self)() }
    private static let processAssign = dlsym(skyLight, "SLSProcessAssignToSpace").map { unsafeBitCast($0, to: ProcessAssign.self) }
    private static let copySpacesForWindows = dlsym(skyLight, "SLSCopySpacesForWindows").map { unsafeBitCast($0, to: CopySpacesForWindows.self) }
    // Every kind of Space a window can be on.
    private static let allSpaces: Int32 = 7

    static var canMove: Bool { connection != nil && processAssign != nil && copySpacesForWindows != nil }

    // 0 for the window server's yes; nil when it can't be asked.
    static func assign(_ pid: pid_t, to space: UInt64) -> Int32? {
        guard let connection, let processAssign else { return nil }
        return processAssign(connection, pid, space)
    }

    static func spaces(of window: CGWindowID) -> [UInt64]? {
        guard let connection, let copySpacesForWindows,
              let array = copySpacesForWindows(connection, allSpaces, [NSNumber(value: window)] as CFArray)?.takeRetainedValue() as? [NSNumber]
        else { return nil }
        return array.map(\.uint64Value).sorted()
    }
}
