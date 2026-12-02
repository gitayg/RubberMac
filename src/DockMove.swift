import AppKit
import Synchronization

// Moves an app to another desktop from its Dock icon: a right-click (or ⌃-click) on a running app's icon opens
// RubberMAC's own menu of desktops instead of the Dock's, and dragging the icon up onto a desktop's fence moves the app to
// the desktop it's dropped on. Only for an app that can be moved (DockMoveModel.offer); every other click and drag is the
// Dock's, untouched. The handlers run on the pointer tap's thread, where what they need comes from the window server and
// from a list of the running apps kept here (AppKit's own list is the main thread's). The moves are AppMover's.
final class DockMover {
    let clicks = DockMoveClicks()
    let drags = DockIconDrag()
    let menu = DockMoveMenu()
    let session = DockDropSession()
    // The system's side of a move; the self-tests keep its report out of the log.
    var system = AppMover.System()
    // What the last move came to, for the self-tests. Main thread.
    private(set) var lastOutcome: AppMover.Outcome?

    var isEnabled = false {
        didSet {
            clicks.isEnabled = isEnabled
            drags.isEnabled = isEnabled
            guard isEnabled != oldValue else { return }
            isEnabled ? start() : stop()
        }
    }

    // The running regular apps by their bundle's path. Written on the main thread, read on the tap's.
    private let running = Mutex<[String: [DockMoveModel.App]]>([:])
    private var observers: [NSObjectProtocol] = []

    init() {
        let offer: (CGPoint) -> DockMoveModel.Offer? = { [weak self] in self?.offer(at: $0) }
        clicks.offerAt = offer
        drags.offerAt = offer
        let menuOpen: () -> Bool = { [menu] in menu.isOpen.load(ordering: .relaxed) }
        clicks.isMenuOpen = menuOpen
        drags.isBusy = menuOpen
        clicks.onMenu = { [weak self] offer, point in self?.menu.show(offer, at: point) }
        drags.onBegin = { [session] in session.begin($0, at: $1) }
        drags.onMove = { [session] in session.move(to: $0) }
        drags.onEnd = { [session] in session.end($0, at: $1) }
        session.onDrop = { [weak self] in self?.move($0, to: $1) }
        menu.onMove = { [weak self] in self?.move($0, to: $1) }
        menu.onQuit = { [weak self] offer in
            for app in offer.apps { NSRunningApplication(processIdentifier: app.pid)?.terminate() }
            self?.system.report("desktops: asked \(offer.name) to quit, from its Dock icon")
        }
    }

    private func start() {
        DockItems.refresh()
        readRunning()
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification].map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.readRunning() }
        }
    }

    private func stop() {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        running.withLock { $0 = [:] }
    }

    private func readRunning() {
        var apps: [String: [DockMoveModel.App]] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier > 0 {
            guard let url = app.bundleURL else { continue }
            apps[Self.key(url), default: []].append(DockMoveModel.App(pid: app.processIdentifier, name: app.localizedName ?? "",
                                                                      bundleID: app.bundleIdentifier, isHidden: app.isHidden))
        }
        running.withLock { $0 = apps }
    }

    private static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    // Any thread: what a press at this point could move, nil for anything else (and then why, for the self-tests).
    func offer(at point: CGPoint) -> DockMoveModel.Offer? {
        try? offerResult(at: point).get()
    }

    func offerResult(at point: CGPoint) -> Result<DockMoveModel.Offer, DockMoveModel.Pass> {
        let item = DockItems.runningApp(at: point)
        let apps = item.map { item in running.withLock { $0[Self.key(item.url)] } ?? [] } ?? []
        guard item != nil, !apps.isEmpty else {
            return DockMoveModel.offer(enabled: true, url: item?.url, apps: apps, me: getpid(), spaces: nil, fullScreen: [],
                                       windows: nil, name: { _, _ in "" })
        }
        let displays = Desktops.managedDisplaySpaces()
        let spaces = displays.flatMap { DockMoveModel.spaces(of: Self.displayIdentifier(at: point), in: $0) }
        let all = displays?.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] } ?? []
        let user = Set(all.filter { [DockMoveModel.desktopType, DockMoveModel.fullScreenType].contains(($0["type"] as? NSNumber)?.intValue) }
            .compactMap(DockMoveModel.spaceID))
        return DockMoveModel.offer(enabled: true, url: item?.url, apps: apps, me: getpid(), spaces: spaces,
                                   fullScreen: displays.map(DockMoveModel.fullScreenSpaces) ?? [],
                                   windows: AppMover.windows(of: Set(apps.map(\.pid)), on: user),
                                   name: { AppMover.name(of: $0, among: $1) })
    }

    private static func displayIdentifier(at point: CGPoint) -> String? {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 else { return nil }
        return BackgroundDimFront.identifier(of: display)
    }

    // Main thread: only to a desktop of the icon's display; the window server takes the windows across displays too.
    @discardableResult
    func move(_ offer: DockMoveModel.Offer, to space: UInt64) -> AppMover.Outcome {
        let outcome: AppMover.Outcome
        if offer.desktops.contains(where: { $0.space == space }) {
            outcome = AppMover.move(offer.apps, name: offer.name, to: space, system: system)
        } else {
            outcome = .refused("that isn't a desktop of its display")
            system.report("desktops: didn't move \(offer.name) to Space \(space): that isn't a desktop of its display")
        }
        lastOutcome = outcome
        return outcome
    }
}

