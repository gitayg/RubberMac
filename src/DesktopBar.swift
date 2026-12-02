import AppKit

// The desktop bar: a row of fences by the Dock, one over each group of a desktop's icons with that desktop's name on it
// (DesktopFenceModel), the one you're on filled in, so the Dock says which apps are open on which desktop; a click on
// another goes there, sliding one desktop at a time. With an auto-hidden Dock they come and go with the Dock. The Dock
// starts hiding the moment the pointer leaves it (measured: 2 points above its strip, it's sliding within 100 ms and gone
// by 300 ms), so once the pointer is on its way to a fence, or on one, the fences stay put until the pointer leaves.
// With a Dock that stays, they show only while the pointer is at the Dock or on a fence, and for a moment after the
// desktop changes, so they never cover the bottom of windows for good. Never during Mission Control (the Dock's
// Accessibility tree then has a group "mc", measured). While a Dock icon is dragged they're the place to drop it
// (DesktopDropTarget): up by the Dock whatever the Dock does, the fence under the drag marked. The icons' places come
// from the Dock (DockDimDock, read again when they change, and after RubberMAC restarts the Dock), the apps' desktops
// from DockPlaces. Main thread.
final class DesktopBar: DesktopDropTarget {
    static let checkInterval: TimeInterval = 1
    static let trackInterval: TimeInterval = 1.0 / 60
    static let settleTime: TimeInterval = 0.6

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            isEnabled ? start() : stop()
        }
    }

    // The system's side, swapped out by the self-test.
    var row: () -> Desktops.Row? = Desktops.row
    var move: (DesktopKeys.Direction) -> Desktops.Outcome = { Desktops.move($0, via: "a click on a desktop's fence in the Dock (\($0.arrow))") }
    var dockEdge: () -> FullScreenDock.Edge = { FullScreenDock.dockEdge() }
    var orderFront: (NSPanel) -> Void = { $0.orderFrontRegardless() }
    var orderOut: (NSPanel) -> Void = { $0.orderOut(nil) }
    // Where the apps are; shared with the Dock's grouping.
    var places: DockPlaces?

    private(set) var fences: [DesktopFenceModel.Fence] = []
    private(set) var layouts: [DesktopFenceModel.Layout] = []
    private(set) var panels: [DesktopBarPanel] = []
    var edge: FullScreenDock.Edge = .bottom
    var strip: CGRect?
    // The strip when the icons were read: the fences' places along it are measured from its start.
    private(set) var itemsStrip: CGRect?
    // The strip as it last stood still, fully in view, for placing the fences by an auto-hidden Dock that's out of view.
    // Only when still: sliding out, it's fully in view for a few frames a few points lower (seen: 993 against 988 at rest).
    private(set) var lastShownStrip: CGRect?
    private(set) var isUp = false
    private(set) var dropping = false
    // Where each fence is, in Accessibility's coordinates, while they're up.
    private(set) var fenceFrames: [CGRect] = []
    private(set) var lastState: DesktopBarModel.State?
    // Costs measured as it runs, in milliseconds, for the self-tests, and how many times it looked again.
    private(set) var refreshTimes: [Double] = []
    private(set) var tickTimes: [Double] = []
    private(set) var refreshes = 0

    private let queue = DispatchQueue(label: "desktop bar", qos: .userInitiated)
    private let readDock = DockDimDock()
    private let trackDock = DockDimDock()
    private var observers: [NSObjectProtocol] = []
    private var pointerMonitor: Any?
    private var checkTimer: Timer?
    private var trackTimer: Timer?
    private var lastMove: TimeInterval = 0
    private var changedAt: TimeInterval = -.infinity
    private var dockHides = false
    private var lift: CGFloat = 0
    private var signature: [String] = []
    private var generation = 0
    private var tracking = false
    private var holding = false
    private var slidingIn = false
    // While slides asked for by a click are under way, more clicks wait.
    private var busyUntil: TimeInterval = 0
    // The strip the fences were last placed by: held, or up for a drop, they stay by it while the Dock goes.
    private var placedStrip: CGRect?

    private func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.changedAt = ProcessInfo.processInfo.systemUptime
            self?.follow()
            // A Dock that stays shows the fences for a moment after a change; this takes them down again.
            DispatchQueue.main.asyncAfter(deadline: .now() + DesktopBarModel.afterChange + 0.05) { self?.evaluate() }
        }]
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        // RubberMAC restarted the Dock: its icons are new elements, in new places.
        observers.append(NotificationCenter.default.addObserver(forName: DockGrouper.restarted, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in self?.pointerMoved() }
        checkTimer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in self?.check() }
        checkTimer?.tolerance = 0.3
        DesktopDrop.target = self
        places?.listen(self) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        places?.stopListening(self)
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
        checkTimer?.invalidate()
        checkTimer = nil
        trackTimer?.invalidate()
        trackTimer = nil
        generation += 1
        signature = []
        fenceFrames = []
        placedStrip = nil
        holding = false
        dropping = false
        markDrop(nil)
        if DesktopDrop.target === self { DesktopDrop.target = nil }
        lower()
    }

    private func raise() {
        guard !isUp else { return }
        isUp = true
        panels.forEach(orderFront)
    }

    private func lower() {
        guard isUp else { return }
        isUp = false
        panels.forEach(orderOut)
    }

    // The Dock's icons and settings read again, then the fences from them and where the apps are.
    func refresh() {
        guard isEnabled else { return }
        generation += 1
        refreshes += 1
        let generation = generation
        let started = ProcessInfo.processInfo.systemUptime
        let edge = FullScreenDock.dockEdge()
        let hides = DockScreenDock.autohide || (SpaceWindows.spaces().map { !$0.current.isDisjoint(with: $0.fullScreen) } ?? false)
        let settings = Self.settings(edge: edge, hides: hides)
        let reading = places?.latest
        let keptTiles = DockPreferences().apps()?.count
        queue.async { [readDock] in
            let read = readDock.items()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled, generation == self.generation else { return }
                self.edge = edge
                self.dockHides = hides
                self.lift = settings.lift
                self.signature = [settings.text] + (read.map { DesktopFenceModel.signature($0.items, strip: $0.strip, edge: edge) } ?? [])
                if let read {
                    self.strip = read.strip
                    self.itemsStrip = read.strip
                    let fences = reading.map { reading in
                        DesktopFenceModel.fences(read.items, spaces: DesktopFenceModel.spaces(of: read.items, apps: reading.apps, places: reading.places),
                                                 names: reading.names, showing: reading.showing,
                                                 takeIn: DesktopFenceModel.keptSection(read.items, keptTiles: keptTiles) ?? 0..<0, edge: edge)
                    } ?? []
                    self.show(fences, stripStart: DesktopFenceModel.start(of: read.strip, edge: edge))
                } else {
                    self.show([], stripStart: 0)
                }
                self.refreshTimes.append((ProcessInfo.processInfo.systemUptime - started) * 1000)
                if self.refreshTimes.count > 200 { self.refreshTimes.removeFirst(100) }
                self.evaluate()
            }
        }
    }

    private static func settings(edge: FullScreenDock.Edge, hides: Bool) -> (text: String, lift: CGFloat) {
        let magnifies = CFPreferencesCopyAppValue("magnification" as CFString, "com.apple.dock" as CFString) as? Bool == true
        let tile = (CFPreferencesCopyAppValue("tilesize" as CFString, "com.apple.dock" as CFString) as? NSNumber)?.doubleValue ?? 48
        let large = (CFPreferencesCopyAppValue("largesize" as CFString, "com.apple.dock" as CFString) as? NSNumber)?.doubleValue ?? tile
        return ("\(edge) \(hides) \(magnifies) \(tile) \(large) \(Settings.desktopNames.count)",
                DesktopBarModel.lift(magnifies: magnifies, tileSize: tile, largeSize: large))
    }

    // The fences drawn, each window sized to its fence. stripStart: the strip's start when the icons were read.
    func show(_ fences: [DesktopFenceModel.Fence], stripStart: CGFloat) {
        self.fences = fences
        let widths = fences.map { DesktopFenceView.textWidth($0.name, current: $0.isCurrent) }
        let before = layouts
        layouts = DesktopFenceModel.layouts(fences, textWidths: widths, stripStart: stripStart, edge: edge)
        while panels.count < fences.count {
            let panel = DesktopBarPanel()
            let index = panels.count
            panel.fence.onClick = { [weak self] in self?.click(index) }
            panel.fence.onExit = { [weak self] in self?.follow() }
            panels.append(panel)
            if isUp { orderFront(panel) }
        }
        while panels.count > fences.count {
            let panel = panels.removeLast()
            if isUp { orderOut(panel) }
        }
        for (index, panel) in panels.enumerated() {
            panel.fence.edge = edge
            panel.fence.fence = fences[index]
            panel.fence.layout = layouts[index]
            if panel.frame.size != layouts[index].size { panel.setContentSize(layouts[index].size) }
        }
        guard layouts != before || fenceFrames.count != panels.count else { return }
        fenceFrames = []
        if isUp, let at = placedStrip ?? strip { place(at) }
    }

    // Each second: the Dock's icons and settings looked at again; the fences again if they changed.
    private func check() {
        guard isEnabled else { return }
        let edge = FullScreenDock.dockEdge()
        let hides = DockScreenDock.autohide || (SpaceWindows.spaces().map { !$0.current.isDisjoint(with: $0.fullScreen) } ?? false)
        let settings = Self.settings(edge: edge, hides: hides).text
        let generation = generation
        queue.async { [readDock] in
            let read = readDock.items()
            let now = [settings] + (read.map { DesktopFenceModel.signature($0.items, strip: $0.strip, edge: edge) } ?? [])
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled, generation == self.generation else { return }
                if now != self.signature { return self.refresh() }
                if self.isUp || self.trackTimer != nil { self.evaluate() }
                if let frame = read?.strip, frame != self.strip { self.follow() }
            }
        }
    }

    private func pointerMoved() {
        guard isEnabled, let strip else { return }
        let point = Self.pointer()
        if isUp || DockDimModel.revealZone(strip: strip).contains(point) { follow() }
    }

    // Follows the Dock's strip at the screen's rate until it and the pointer are still.
    func follow() {
        lastMove = ProcessInfo.processInfo.systemUptime
        evaluate()
        guard trackTimer == nil, isEnabled else { return }
        let timer = Timer(timeInterval: Self.trackInterval, repeats: true) { [weak self] _ in self?.track() }
        RunLoop.main.add(timer, forMode: .common)
        trackTimer = timer
    }

    private func track() {
        guard !tracking else { return }
        tracking = true
        let started = ProcessInfo.processInfo.systemUptime
        queue.async { [trackDock] in
            let frame = trackDock.stripFrame()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tracking = false
                let now = ProcessInfo.processInfo.systemUptime
                if let frame, frame != self.strip {
                    self.slidingIn = self.strip.map { DesktopBarModel.slidingIn(from: $0, to: frame, edge: self.edge) } ?? false
                    self.strip = frame
                    self.lastMove = now
                    // Icons came or went (the strip grew or shrank along the Dock): the fences' places are read again.
                    if let read = self.itemsStrip, DesktopFenceModel.length(of: read, edge: self.edge) != DesktopFenceModel.length(of: frame, edge: self.edge) {
                        self.refresh()
                    }
                } else {
                    self.slidingIn = false
                    if let frame, DockDimModel.showing(strip: frame, screens: DockDimmer.screens()) == .fully { self.lastShownStrip = frame }
                }
                self.evaluate()
                self.tickTimes.append((ProcessInfo.processInfo.systemUptime - started) * 1000)
                if self.tickTimes.count > 600 { self.tickTimes.removeFirst(300) }
                let inView = self.strip.map { DockDimModel.showing(strip: $0, screens: DockDimmer.screens()) != .hidden } ?? false
                let holding = self.lastState?.pointerHolding ?? false
                if now - self.lastMove > Self.settleTime && !holding && !(inView && (self.dockHides || self.isUp)) {
                    self.trackTimer?.invalidate()
                    self.trackTimer = nil
                }
            }
        }
    }

    var isFollowing: Bool { trackTimer != nil }

    // Up or down, and where, from the strip, the pointer and the time since the desktop changed.
    func evaluate(pointer: CGPoint? = nil, missionControl: Bool? = nil) {
        guard isEnabled else { return }
        let point = pointer ?? Self.pointer()
        let screens = DockDimmer.screens()
        let showing = strip.map { DockDimModel.showing(strip: $0, screens: screens) } ?? .hidden
        if dropping { return raise() }
        let inReach = fenceFrames.contains { DesktopBarModel.reach(bar: $0, edge: edge, lift: lift).contains(point) }
        holding = DesktopBarModel.holds(inReach: inReach, wasHolding: holding, barUp: isUp, slidingIn: slidingIn)
        var state = DesktopBarModel.State(stripShowing: showing, dockHides: dockHides,
                                          pointerAtDock: strip.map { DockDimModel.revealZone(strip: $0).contains(point) } ?? false,
                                          pointerHolding: holding, sinceChange: ProcessInfo.processInfo.systemUptime - changedAt,
                                          missionControl: false, hasFences: !fences.isEmpty)
        if DesktopBarModel.shows(state) { state.missionControl = missionControl ?? Self.missionControlIsOpen() }
        lastState = state
        guard DesktopBarModel.shows(state), let strip else {
            fenceFrames = []
            placedStrip = nil
            holding = false
            return lower()
        }
        if !holding || fenceFrames.isEmpty { place(strip) }
        raise()
    }

    // Each fence's window where it goes by this strip.
    private func place(_ strip: CGRect) {
        let frames = layouts.map { DesktopFenceModel.frame($0, strip: strip, edge: edge, lift: lift) }
        placedStrip = strip
        guard frames != fenceFrames else { return }
        fenceFrames = frames
        for (panel, frame) in zip(panels, frames) {
            panel.setFrame(DockDimModel.appKitFrame(frame, primaryHeight: Self.primaryHeight), display: true)
        }
    }

    // Up by the Dock for a drag of one of its icons: where they stand with the Dock in view, kept there whatever the
    // Dock does until endDrop. Not when turned off, with the Dock on the left or right, or with no fences.
    func beginDrop() -> Bool {
        guard isEnabled, dockEdge() == .bottom, !fences.isEmpty, let strip = strip ?? trackDock.stripFrame() else { return false }
        let screen = DockDimmer.screens().first { $0.intersects(strip.insetBy(dx: 0, dy: -strip.height)) }
        dropping = true
        holding = false
        place(DesktopBarModel.shownStrip(strip, lastShown: lastShownStrip, screen: screen))
        raise()
        return true
    }

    // The Space of the fence, its label or its bracket, under a point in global (top-left) coordinates.
    func dropSpace(at point: CGPoint) -> UInt64? {
        guard isUp, let index = fenceFrames.firstIndex(where: { $0.contains(point) }), fences.indices.contains(index) else { return nil }
        return fences[index].space
    }

    // Every fence of that desktop (it can stand over two runs of icons before a regroup).
    func markDrop(_ space: UInt64?) {
        for panel in panels { panel.fence.marked = space != nil && panel.fence.fence?.space == space }
    }

    func endDrop() {
        dropping = false
        markDrop(nil)
        follow()
    }

    // A click on a fence: to its desktop, one slide at a time, through the same queue as ⌃⌘←/→. Nothing for the one
    // showing, for a desktop of another display than the one ⌃⌘←/→ moves on, or while an earlier click's slides are under way.
    @discardableResult
    func click(_ index: Int) -> [Desktops.Outcome] {
        let now = ProcessInfo.processInfo.systemUptime
        guard fences.indices.contains(index), !fences[index].isCurrent, now >= busyUntil, let row = row(),
              let target = row.spaces.firstIndex(of: fences[index].space),
              let steps = DesktopBarModel.steps(from: row.index, to: target) else { return [] }
        busyUntil = now + Double(steps.count) * (DesktopSwipe.slideTime + DesktopSwipe.gap) + 0.2
        return (0..<steps.count).map { _ in move(steps.direction) }
    }

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    // The pointer in Accessibility's coordinates.
    static func pointer() -> CGPoint {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: primaryHeight - location.y)
    }

    // Mission Control open: the Dock's Accessibility tree then has a group "mc" beside its list (measured on macOS 27).
    static func missionControlIsOpen() -> Bool {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return false }
        let app = AX.app(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return false }
        return children.contains { AX.string($0, "AXIdentifier") == "mc" }
    }
}

extension AppDelegate {
    @objc func toggleDesktopBar() {
        Settings.desktopBarEnabled.toggle()
        desktopBar.isEnabled = Settings.desktopBarEnabled
    }
}
