import AppKit

// Where each running app is, for grouping the Dock and drawing its fences: the desktop of each app's most recently used
// window (DockArrange.places over Alt-Tab's windows, as Arrange reads them), every desktop's name, and the desktops
// showing. Read again on a desktop change, an app starting, quitting, hiding, showing or coming forward, a desktop
// renamed, and when a cheap look at the window server each second says a window moved, came or went. The reading itself
// (about 60 ms, measured for Arrange) runs on a queue of its own; listeners hear of it on the main thread, only when it
// changed. A window on another desktop is reached only once its element has been found, which a fresh look starts on
// (DockDimmer measured: none of 2 such windows at first, both a second later); so when the window server has windows on
// a desktop not showing that a look didn't reach, the reading is marked incomplete, the apps of those windows keep the
// desktop the last reading gave them, and it looks again a second later, three times at most. So too for an app that
// didn't answer Accessibility in time, wherever its windows are (Word, Excel, PowerPoint and Terminal on a loaded Mac,
// 2026-11-22, most seconds for minutes): it would otherwise look windowless, lose its group, and get it back on the next
// look, a regroup each way. Runs while anyone listens. Main thread.
final class DockPlaces {
    struct Reading: Equatable {
        var apps: [DockGroupModel.App] = []
        // Bundle ID → the Space of the app's most recently used window.
        var places: [String: UInt64] = [:]
        // Mission Control's order, display by display.
        var spaces: [UInt64] = []
        var names: [UInt64: String] = [:]
        var showing: Set<UInt64> = []
        // False while windows on other desktops weren't all reached: nothing is regrouped on such a reading.
        var complete = true
    }

    static let maxRetries = 3
    static let retryDelay: TimeInterval = 1

    // The bundle IDs of apps with windows the window server shows on a desktop not showing (ordered in: not minimized,
    // hidden or closed) that the reading didn't reach. On the desktop showing, a window Accessibility leaves out is
    // closed, but only if the app answered in time: one that didn't (unread) may have left out any of its windows, so
    // its ordered-in windows count wherever they are. A window the window server no longer has, or has closed, counts
    // nowhere, so an app that really closed its windows or quit still loses its place.
    static func unresolved(_ windows: [SpaceWindows.Window], showing: Set<UInt64>, listed: Set<CGWindowID>, unread: Set<pid_t>,
                           bundles: [pid_t: String?], orderedIn: (CGWindowID) -> Bool?) -> Set<String> {
        Set(windows.compactMap { window -> String? in
            guard !listed.contains(window.id), !window.spaces.isEmpty,
                  unread.contains(window.pid) || Set(window.spaces).isDisjoint(with: showing),
                  orderedIn(window.id) == true else { return nil }
            return bundles[window.pid] ?? nil
        })
    }

    // A reading that didn't reach some apps' windows: those apps keep the desktop the last reading gave them.
    static func merged(_ reading: Reading, previous: Reading?, unresolved: Set<String>) -> Reading {
        var reading = reading
        for id in unresolved where reading.places[id] == nil {
            if let place = previous?.places[id] { reading.places[id] = place }
        }
        reading.complete = unresolved.isEmpty
        return reading
    }

    static let checkInterval: TimeInterval = 1
    // Changes come in bursts (an app coming forward on another desktop: the desktop changes, then the app), so a look
    // waits this long for the rest.
    static let coalesce: TimeInterval = 0.15

    private(set) var latest: Reading?
    // Milliseconds each reading took, for the self-tests.
    private(set) var lookTimes: [Double] = []

    private var listeners: [(owner: ObjectIdentifier, heard: (Reading) -> Void)] = []
    private let queue = DispatchQueue(label: "dock places", qos: .utility)
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var signature: [String] = []
    private var generation = 0
    private var scheduled = false
    private var retries = 0
    private var retry: DispatchWorkItem?
    private var names: [String: String] = [:]

    var isRunning: Bool { timer != nil }

    func listen(_ owner: AnyObject, _ heard: @escaping (Reading) -> Void) {
        listeners.removeAll { $0.owner == ObjectIdentifier(owner) }
        listeners.append((ObjectIdentifier(owner), heard))
        if timer == nil { start() } else if let latest { heard(latest) }
    }

    func stopListening(_ owner: AnyObject) {
        listeners.removeAll { $0.owner == ObjectIdentifier(owner) }
        if listeners.isEmpty { stop() }
    }

    private func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didActivateApplicationNotification].map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.lookSoon() }
        }
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            guard let self, Settings.desktopNames != self.names else { return }
            self.lookSoon()
        })
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in self?.check() }
        timer?.tolerance = 0.3
        look()
    }

    private func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        timer?.invalidate()
        timer = nil
        generation += 1
        signature = []
        latest = nil
    }

    private func lookSoon() {
        guard timer != nil, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesce) { [weak self] in
            self?.scheduled = false
            self?.look()
        }
    }

    // Everything again.
    func look() {
        guard timer != nil else { return }
        generation += 1
        let generation = generation
        let regular = SwitcherSource.regularApps()
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier > 0 }
        let bundles = Dictionary(running.map { ($0.processIdentifier, $0.bundleIdentifier) }, uniquingKeysWith: { first, _ in first })
        let apps = running.compactMap { app -> DockGroupModel.App? in
            guard let url = app.bundleURL else { return nil }
            return DockGroupModel.App(bundleID: app.bundleIdentifier, path: url.resolvingSymlinksInPath().path, name: app.localizedName ?? url.deletingPathExtension().lastPathComponent)
        }
        let recent = Settings.focusHistory
        names = Settings.desktopNames
        let pids = Set(regular.map(\.pid))
        queue.async {
            let started = ProcessInfo.processInfo.systemUptime
            let signature = Self.signature(pids)
            let read = DockArranger.reading(of: regular, bundles: bundles, recent: recent)
            let server = DockDimmer.server(pids)
            let missing = read.map { read in
                Self.unresolved(server?.windows ?? [], showing: Set(read.showing), listed: read.listed, unread: read.unread,
                                bundles: bundles, orderedIn: SpaceWindows.isOrderedIn)
            } ?? []
            let took = (ProcessInfo.processInfo.systemUptime - started) * 1000
            DispatchQueue.main.async { [weak self] in
                guard let self, self.timer != nil, generation == self.generation else { return }
                self.signature = signature
                self.lookTimes.append(took)
                if self.lookTimes.count > 200 { self.lookTimes.removeFirst(100) }
                guard let read else { return }
                let fresh = Reading(apps: apps, places: DockArrange.places(read.windows, spaces: read.spaces), spaces: read.spaces,
                                    names: read.names, showing: Set(read.showing))
                var reading = Self.merged(fresh, previous: self.latest, unresolved: missing)
                self.retry?.cancel()
                if !reading.complete && self.retries < Self.maxRetries {
                    self.retries += 1
                    let work = DispatchWorkItem { [weak self] in self?.look() }
                    self.retry = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay, execute: work)
                } else {
                    // Looked at again enough: taken as it is, with the places kept.
                    reading.complete = true
                    self.retries = 0
                }
                guard reading != self.latest else { return }
                self.latest = reading
                self.listeners.forEach { $0.heard(reading) }
            }
        }
    }

    // Each second: the window server's windows of the running apps, by Space, and who's running; a full look only when
    // that changed.
    private func check() {
        let pids = Set(SwitcherSource.regularApps().map(\.pid))
        let generation = generation
        queue.async {
            let now = Self.signature(pids)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.timer != nil, generation == self.generation, now != self.signature else { return }
                self.look()
            }
        }
    }

    static func signature(_ pids: Set<pid_t>) -> [String] {
        ["apps \(pids.sorted())"] + DockDimmer.signature(DockDimmer.server(pids))
    }
}
