import AppKit

// Dims the Dock by desktop: a running app whose windows are all on other desktops or full-screen Spaces looks faded in
// the Dock, so the Dock reads as the desktop you're on. It's a window over the Dock (DockDimPanel); the Dock itself is
// never changed or restarted. Which apps: DockDimModel, from the same window list as Alt-Tab. Looked at again when the
// desktop changes, an app starts, quits, hides, shows or comes forward, and every two seconds, when a cheap look at the
// window server says a window moved or the Dock's icons changed. The veils follow the Dock as it slides in and out of
// view: from when the pointer reaches the Dock until it has stood still for a moment, and all the while an auto-hidden
// Dock is in view, so they leave with it. Main thread.
final class DockDimmer {
    static let checkInterval: TimeInterval = 2
    static let trackInterval: TimeInterval = 1.0 / 60
    // Following the Dock stops once it has been still this long, the pointer is away from it and it isn't an auto-hidden
    // Dock in view.
    static let settleTime: TimeInterval = 0.6

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            isEnabled ? start() : stop()
        }
    }

    // What's dimmed now, for the self-tests: the Dock's items as last read, and which of them.
    private(set) var items: [DockDimModel.Item] = []
    private(set) var dimmed: [Int] = []
    private(set) var itemsStrip: CGRect = .zero
    private(set) var strip: CGRect?
    let panel = DockDimPanel()

    private let computeQueue = DispatchQueue(label: "dock dim", qos: .utility)
    private let trackQueue = DispatchQueue(label: "dock dim track", qos: .userInteractive)
    private let computeDock = DockDimDock()
    private let trackDock = DockDimDock()
    private var observers: [NSObjectProtocol] = []
    private var pointerMonitor: Any?
    private var checkTimer: Timer?
    private var trackTimer: Timer?
    private var lastMove: TimeInterval = 0
    private var pointerNearDock = false
    private var pointerOverDock = false
    // An auto-hidden Dock, or the Dock of a full-screen app's Space: in view only while used, so followed while in view.
    private var dockHides = false
    private var magnifies = false
    private var signature: [String] = []
    // Bumped by each look, so a slower earlier one doesn't land after a later one.
    private var generation = 0

    private func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        let changes = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didLaunchApplicationNotification,
                       NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                       NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didActivateApplicationNotification]
        observers = changes.map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.name == NSWorkspace.activeSpaceDidChangeNotification { self?.follow() }
                self?.look()
            }
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.look() })
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.pointer(at: NSEvent.mouseLocation)
        }
        checkTimer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in self?.check() }
        checkTimer?.tolerance = 0.5
        look()
    }

    private func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
        checkTimer?.invalidate()
        checkTimer = nil
        trackTimer?.invalidate()
        trackTimer = nil
        generation += 1
        retry?.cancel()
        retries = 0
        dimmed = []
        signature = []
        panel.orderOut(nil)
    }

    // Everything again: the apps, their windows' Spaces, the Dock's items.
    func look() {
        guard isEnabled else { return }
        generation += 1
        let generation = generation
        let regular = SwitcherSource.regularApps()
        let apps = Self.runningApps()
        let me = ProcessInfo.processInfo.processIdentifier
        dockHides = DockScreenDock.autohide || (SpaceWindows.spaces().map { !$0.current.isDisjoint(with: $0.fullScreen) } ?? false)
        magnifies = CFPreferencesCopyAppValue("magnification" as CFString, "com.apple.dock" as CFString) as? Bool == true
        computeQueue.async { [computeDock] in
            let entries = SwitcherSource.collect(regular)
            let windows = Dictionary(grouping: entries, by: \.pid).mapValues { $0.map(\.isOnCurrentSpace) }
            let server = Self.server(Set(regular.map(\.pid)))
            let signature = Self.signature(server)
            let unresolved = Self.unresolvedElsewhere(server, listed: Set(entries.compactMap(\.windowID)))
            let read = computeDock.items()
            let dimmed = read.map { DockDimModel.dimmed($0.items, apps: apps, windows: windows, me: me) } ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled, generation == self.generation else { return }
                self.signature = signature + Self.itemSignature(read?.items ?? [])
                self.items = read?.items ?? []
                self.itemsStrip = read?.strip ?? .zero
                self.strip = read?.strip
                self.dimmed = dimmed
                self.place()
                self.lookAgainIfUnresolved(unresolved)
            }
        }
    }

    // The window list reaches a window on another desktop only once it has found its element, which it starts looking
    // for the first time it meets it (measured: a fresh list had none of the 2 windows elsewhere; a second later, both).
    // So when the window server shows a window elsewhere the list hasn't got, a look again in a second, three times at most.
    private var retries = 0
    private var retry: DispatchWorkItem?

    private func lookAgainIfUnresolved(_ unresolved: Bool) {
        retry?.cancel()
        guard unresolved, retries < Self.maxRetries else { retries = 0; return }
        retries += 1
        let work = DispatchWorkItem { [weak self] in self?.look() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay, execute: work)
    }

    static let maxRetries = 3
    static let retryDelay: TimeInterval = 1

    // Shown on its Space (not minimized, hidden or closed), on a Space not showing, and not in the window list.
    static func unresolvedElsewhere(_ server: (spaces: SpaceWindows.Spaces, windows: [SpaceWindows.Window])?, listed: Set<CGWindowID>) -> Bool {
        guard let server else { return false }
        return server.windows.contains {
            !listed.contains($0.id) && Set($0.spaces).isDisjoint(with: server.spaces.current) && SpaceWindows.isOrderedIn($0.id) == true
        }
    }

    // Every two seconds: the window server's windows and the Dock's items, read cheaply; a full look only when either
    // changed. Also catches the Dock having moved without the pointer (⌥⌘D, a setting).
    private func check() {
        let pids = Set(SwitcherSource.regularApps().map(\.pid))
        let generation = generation
        computeQueue.async { [computeDock] in
            let read = computeDock.items()
            let now = Self.signature(Self.server(pids)) + Self.itemSignature(read?.items ?? [])
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled, generation == self.generation else { return }
                if now != self.signature { return self.look() }
                if let strip = read?.strip, strip != self.strip { self.follow() }
            }
        }
    }

    static func runningApps() -> [DockDimModel.App] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier > 0, let url = app.bundleURL else { return nil }
            return DockDimModel.App(pid: app.processIdentifier, path: url.resolvingSymlinksInPath().path, bundleID: app.bundleIdentifier)
        }
    }

    // The window server's windows of these apps on every Space; one call per Space (0.6 ms measured).
    static func server(_ pids: Set<pid_t>) -> (spaces: SpaceWindows.Spaces, windows: [SpaceWindows.Window])? {
        guard let spaces = SpaceWindows.spaces(), let windows = SpaceWindows.windows(of: pids, on: spaces.user) else { return nil }
        return (spaces, windows)
    }

    // Which Spaces each window is on, and which Spaces show.
    static func signature(_ server: (spaces: SpaceWindows.Spaces, windows: [SpaceWindows.Window])?) -> [String] {
        guard let server else { return [] }
        return ["showing \(server.spaces.current.sorted())"] + server.windows.map { "\($0.id)@\($0.spaces.sorted())" }.sorted()
    }

    static func itemSignature(_ items: [DockDimModel.Item]) -> [String] {
        items.map { "\($0.path ?? "-") \($0.isRunning) \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" }
    }

    // The pointer, in AppKit's coordinates. Near the Dock's edge it may bring the Dock up, so the veils follow it; over
    // a magnifying Dock the icons grow under it, so the veils step aside until it leaves.
    private func pointer(at location: NSPoint) {
        pointerEvents += 1
        guard isEnabled, !dimmed.isEmpty, let strip = strip ?? (itemsStrip == .zero ? nil : itemsStrip) else { return }
        let point = CGPoint(x: location.x, y: Self.primaryHeight - location.y)
        let near = DockDimModel.revealZone(strip: strip).contains(point)
        let over = magnifies && strip.insetBy(dx: -4, dy: -4).contains(point)
        if over != pointerOverDock {
            pointerOverDock = over
            if !over { look() }
            place()
        }
        pointerNearDock = near
        if near { follow() }
    }

    // Follows the Dock's strip at the screen's rate until it stops moving.
    private func follow() {
        lastMove = ProcessInfo.processInfo.systemUptime
        guard trackTimer == nil, isEnabled else { return }
        let timer = Timer(timeInterval: Self.trackInterval, repeats: true) { [weak self] _ in self?.track() }
        RunLoop.main.add(timer, forMode: .common)
        trackTimer = timer
    }

    private var tracking = false

    private func track() {
        guard !tracking else { return }
        tracking = true
        trackQueue.async { [trackDock] in
            let frame = trackDock.stripFrame()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tracking = false
                let now = ProcessInfo.processInfo.systemUptime
                if let frame, frame != self.strip {
                    self.strip = frame
                    self.lastMove = now
                    if frame.size != self.itemsStrip.size { self.look() }
                    self.place()
                }
                let inView = self.strip.map { DockDimModel.showing(strip: $0, screens: Self.screens()) != .hidden } ?? false
                if now - self.lastMove > Self.settleTime && !self.pointerNearDock && !(inView && self.dockHides) {
                    self.trackTimer?.invalidate()
                    self.trackTimer = nil
                }
            }
        }
    }

    var isFollowing: Bool { trackTimer != nil }
    // Pointer moves seen, for the live self-test.
    private(set) var pointerEvents = 0

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    // The screens in Accessibility's coordinates.
    static func screens() -> [CGRect] {
        NSScreen.screens.map { DockDimModel.appKitFrame($0.frame, primaryHeight: primaryHeight) }
    }

    // Puts the veils over the dimmed icons where the strip is now, or takes them away.
    private func place() {
        guard isEnabled, let strip = DockDimModel.overlayFrame(strip: strip, itemsStrip: itemsStrip, screens: Self.screens(),
                                                               dimmed: dimmed.count, pointerOverDock: pointerOverDock)
        else { return panel.orderOut(nil) }
        panel.setFrame(DockDimModel.appKitFrame(strip, primaryHeight: Self.primaryHeight), display: false)
        panel.veils.frame = NSRect(origin: .zero, size: strip.size)
        panel.veils.squares = DockDimModel.squares(items, dimmed: dimmed, strip: itemsStrip)
        if !panel.isVisible { panel.orderFrontRegardless() }
        if dockHides { follow() }
    }
}

extension AppDelegate {
    @objc func toggleDockDim() {
        Settings.dockDimEnabled.toggle()
        dockDimmer.isEnabled = Settings.dockDimEnabled
    }
}
