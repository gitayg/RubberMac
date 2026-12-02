import AppKit

// Keeps the Dock grouped by desktop (DockGroupModel), from where the apps are (DockPlaces) and the Dock's kept apps, read
// again each second. A regroup is due once the groups have stayed the same for settleTime, and waits for a moment the
// Dock won't be missed: an auto-hidden Dock out of view with the pointer away from its edge, a Dock that stays with the
// pointer away from it, no press, no Dock menu or drag, none of RubberMAC's own (its Move-to menu and drag, its window
// menu), no Mission Control. It writes the kept apps as Arrange does (read back exactly first) and quits the Dock, which
// launchd starts again at once; never more than once per floor seconds. Then everything that holds the Dock's elements
// finds them again (DockItems now, the rest by the Dock's pid or the restarted notification). The first time it's on, the
// order the Dock had is saved as Arrange saves it, so Put Back works; turned off, the apps it put in come off, the user's
// own go back in that order with their own changes since, and the Dock restarts once more, while hidden. Main thread.
final class DockGrouper {
    static let checkInterval: TimeInterval = 1
    static let gateInterval: TimeInterval = 0.25
    // How long the new Dock gets to come back; and after it has, how long it's watched to see it stays out of view.
    static let restartWait: TimeInterval = 8
    static let watchAfter: TimeInterval = 1
    static let restarted = Notification.Name("app.rubbermac.dock-restarted")

    enum Mode: Equatable { case off, grouping, restoring }

    // The system's side, swapped out by the self-test.
    var prefs: DockApps = DockPreferences()
    var order = DockOrderStore()
    var store = DockGroupStore()
    var process = DockProcess()
    var places: DockPlaces?
    lazy var gate: () -> DockGroupModel.Gate = { [unowned self] in self.liveGate() }
    // RubberMAC's own Move-to menu, its drag of a Dock icon, or its window menu.
    var isBusy: () -> Bool = { false }
    // Which open apps may be put in while open (the live test lets in only its helper).
    var mayPutIn: (DockGroupModel.App) -> Bool = { _ in true }
    // Without Accessibility no window can be read, and every app would look windowless.
    var trusted: () -> Bool = { AX.isTrusted }
    lazy var readStrip: () -> CGRect? = { [unowned self] in self.dock.stripFrame() }
    var report: (String) -> Void = { log($0) }
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var now: () -> Date = Date.init
    // Calls back on the main thread once a new Dock answers, with how long that took (nil if it didn't within
    // restartWait) and whether it came into view meanwhile.
    var afterQuit: (pid_t, Bool, @escaping (DockGroupModel.Back) -> Void) -> Void = DockGrouper.waitForDock
    // The planner, DockGroupModel.plan; the self-test hands in a broken one to see the guard rail hold.
    var planner: ([DockArrange.Tile], DockPlaces.Reading, DockGroupModel.Memory) -> DockGroupModel.Plan = { tiles, reading, memory in
        DockGroupModel.plan(tiles, apps: reading.apps, places: reading.places, spaces: reading.spaces, names: reading.names, memory: memory)
    }
    var restartedHook: () -> Void = {
        DockItems.refresh()
        NotificationCenter.default.post(name: DockGrouper.restarted, object: nil)
    }
    // The self-test drives it by hand.
    var usesTimers = true

    private(set) var mode = Mode.off
    private(set) var memory = DockGroupModel.Memory()
    private(set) var reading: DockPlaces.Reading?
    // The groups waiting to be written, and since when they've been the same.
    private(set) var pending: (shape: [String], since: TimeInterval)?
    private(set) var lastRestart: TimeInterval = -.infinity
    private(set) var restarting = false
    private(set) var restarts = 0
    // What the last restart took, for the self-tests.
    private(set) var lastBack: DockGroupModel.Back?
    // The user's own changes noticed since the last regroup, by name, for its line in the log.
    private var keptSince: [String] = []
    private var removedSince: [String] = []
    // A plan the guard rail refused, not tried again while it stays the same.
    private var refused: [String]?
    private var checkTimer: Timer?
    private var gateTimer: Timer?
    private var lastTiles: Data?
    private let dock = DockDimDock()
    private var lastShownStrip: CGRect?

    // On: grouping, saving the order from before the first time. Off: the Dock put back as described above, once it
    // may restart. Also at launch, so a put-back RubberMAC quit before finishing is done then.
    func setEnabled(_ on: Bool) {
        if on {
            guard mode != .grouping else { return }
            if let saved = store.load() {
                memory = saved.memory
            } else if !begin() {
                return
            }
            mode = .grouping
            places?.listen(self) { [weak self] in self?.heard($0) }
            startTimers()
            evaluate()
        } else {
            places?.stopListening(self)
            pending = nil
            reading = nil
            if let saved = store.load() {
                memory = saved.memory
                mode = .restoring
                startTimers()
                startGate()
                attempt()
            } else {
                mode = .off
                stopTimers()
            }
        }
    }

    // Put Back pressed while grouping: it turns off without putting anything back itself, as Put Back is about to.
    func endForPutBack() {
        places?.stopListening(self)
        pending = nil
        reading = nil
        mode = .off
        store.clear()
        memory = .init()
        stopTimers()
    }

    private func begin() -> Bool {
        guard let current = prefs.apps() else {
            report("dock order: the Dock's apps can't be read, so it isn't grouped by desktop")
            return false
        }
        do {
            try order.save(.init(original: DockOrderStore.original(order.load(), current: current), arranged: current, date: now()))
            memory = DockGroupModel.Memory(seen: DockGroupModel.keys(current))
            try store.save(.init(memory: memory, since: now()))
        } catch {
            report("dock order: the order from before couldn't be saved (\(error.localizedDescription)), so the Dock isn't grouped")
            return false
        }
        report("dock order: grouping by desktop; the order from before is saved for Put Back")
        return true
    }

    func heard(_ reading: DockPlaces.Reading) {
        self.reading = reading
        evaluate()
    }

    private func startTimers() {
        guard usesTimers, checkTimer == nil else { return }
        checkTimer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in self?.check() }
        checkTimer?.tolerance = 0.3
    }

    private func startGate() {
        guard usesTimers, gateTimer == nil else { return }
        gateTimer = Timer.scheduledTimer(withTimeInterval: Self.gateInterval, repeats: true) { [weak self] _ in self?.attempt() }
        gateTimer?.tolerance = 0.05
    }

    private func stopGate() {
        gateTimer?.invalidate()
        gateTimer = nil
    }

    private func stopTimers() {
        checkTimer?.invalidate()
        checkTimer = nil
        stopGate()
    }

    // Each second: the kept apps, which the user may have changed by hand.
    func check() {
        guard mode == .grouping, !restarting else { return }
        let tiles = prefs.apps().flatMap(DockArrange.data)
        if tiles != lastTiles { evaluate() }
    }

    // The plan from where the apps are and the Dock as it is; a regroup waiting when they differ. Nothing while no window
    // can be read at all (no Accessibility, or a reading with no app placed): the Dock keeps the groups it has.
    func evaluate() {
        guard mode == .grouping, !restarting, let reading, usable(reading), let current = prefs.apps() else { return }
        lastTiles = DockArrange.data(current)
        let plan = plan(current, reading)
        notice(plan)
        let shape = DockGroupModel.shape(plan.tiles)
        guard shape != DockGroupModel.shape(current), shape != refused else {
            pending = nil
            stopGate()
            return
        }
        refused = nil
        if pending?.shape != shape { pending = (shape, clock()) }
        startGate()
    }

    private func notice(_ plan: DockGroupModel.Plan) {
        keptSince += plan.keptByHand
        removedSince += plan.removedByHand
        remember(plan.noticed)
    }

    func usable(_ reading: DockPlaces.Reading) -> Bool { trusted() && reading.complete && !reading.places.isEmpty }

    private func plan(_ tiles: [DockArrange.Tile], _ reading: DockPlaces.Reading) -> DockGroupModel.Plan {
        var reading = reading
        reading.apps = reading.apps.filter(mayPutIn)
        return planner(tiles, reading, memory)
    }

    private func remember(_ memory: DockGroupModel.Memory) {
        guard memory != self.memory else { return }
        self.memory = memory
        try? store.save(.init(memory: memory, since: store.load()?.since ?? now()))
    }

    // Every gateInterval while something waits: written once it's due and the gate allows it.
    func attempt() {
        guard !restarting else { return }
        let time = clock()
        switch mode {
        case .grouping:
            guard let pending else { return stopGate() }
            guard DockGroupModel.due(since: pending.since, lastRestart: lastRestart, now: time) else { return }
        case .restoring:
            guard time - lastRestart >= DockGroupModel.floor else { return }
        case .off:
            return stopGate()
        }
        let gate = gate()
        guard DockGroupModel.allows(gate) else { return }
        mode == .grouping ? regroup(gate) : restore(gate)
    }

    private func regroup(_ gate: DockGroupModel.Gate) {
        guard let reading, usable(reading), let current = prefs.apps() else { return }
        // Read again now: if the groups changed at the last moment, they wait their settleTime again.
        let plan = plan(current, reading)
        let shape = DockGroupModel.shape(plan.tiles)
        notice(plan)
        guard shape != DockGroupModel.shape(current) else {
            pending = nil
            return stopGate()
        }
        guard shape == pending?.shape else {
            pending = (shape, clock())
            return
        }
        pending = nil
        stopGate()
        if let why = DockGroupModel.refusal(plan, current: current) {
            refused = shape
            return report("dock order: not regrouped: \(why); the Dock is left as it is")
        }
        lastRestart = clock()
        guard write(plan.tiles, else: current) else {
            return report("dock order: the grouped order didn't read back as written, so the Dock keeps the one it had")
        }
        var memory = plan.memory
        memory.seen = DockGroupModel.keys(plan.tiles)
        remember(memory)
        let how = gate.dockHides ? "while hidden" : "while the pointer was away"
        let (kept, removed) = (keptSince, removedSince)
        keptSince = []
        removedSince = []
        restart(hidden: gate.dockHides) { DockGroupModel.line(plan, how: how, back: $0, kept: kept, removed: removed) }
    }

    private func restore(_ gate: DockGroupModel.Gate) {
        guard let current = prefs.apps() else { return }
        let original = order.load()?.original ?? current
        let restored = DockGroupModel.restored(original: original, current: current, added: memory.added)
        let changes = DockGroupModel.userChanges(original: original, current: current, added: memory.added)
        let ours = current.filter { DockGroupModel.key($0).map(memory.added.contains) == true }.map(DockArrange.label)
        var what = "dock order: put back as it was before it was grouped by desktop"
        var notes: [String] = []
        if !ours.isEmpty { notes.append("\(DockArrange.list(ours)) put in while open taken off") }
        if !changes.kept.isEmpty { notes.append("\(DockArrange.list(changes.kept)) kept since") }
        if !changes.removed.isEmpty { notes.append("\(DockArrange.list(changes.removed)) left off as taken off since") }
        if !notes.isEmpty { what += " (" + notes.joined(separator: ", ") + ")" }
        func done() {
            order.clear()
            store.clear()
            memory = .init()
            mode = .off
            stopTimers()
        }
        guard DockGroupModel.shape(restored) != DockGroupModel.shape(current) else {
            done()
            return report(what + "; the Dock was already in that order, so it wasn't restarted")
        }
        lastRestart = clock()
        // Tried again after floor seconds; the order from before stays saved meanwhile.
        guard write(restored, else: current) else {
            return report("dock order: the order from before didn't read back as written, so the Dock keeps the one it has for now")
        }
        done()
        let how = gate.dockHides ? " while hidden" : " while the pointer was away"
        restart(hidden: gate.dockHides) { what + how + "; " + DockGroupModel.backText($0) }
    }

    // Writes, and reads it back exactly; if it doesn't, writes back what was there.
    private func write(_ tiles: [DockArrange.Tile], else previous: [DockArrange.Tile]) -> Bool {
        if prefs.setApps(tiles), let back = prefs.apps(), DockArrange.data(back) == DockArrange.data(tiles) {
            lastTiles = DockArrange.data(tiles)
            return true
        }
        _ = prefs.setApps(previous)
        return false
    }

    private func restart(hidden: Bool, _ line: @escaping (DockGroupModel.Back) -> String) {
        guard let pid = process.pid() else { return report(line(.init()) + " (the Dock isn't running, so it shows when it starts)") }
        guard process.quit(pid) else { return report(line(.init()) + " (the Dock couldn't be restarted, so it shows at its next start)") }
        restarting = true
        restarts += 1
        afterQuit(pid, hidden) { [weak self] back in
            guard let self else { return }
            self.restarting = false
            self.lastBack = back
            self.report(line(back))
            self.restartedHook()
            self.evaluate()
        }
    }

    // MARK: The live side

    // What the Dock and the pointer are doing now.
    func liveGate() -> DockGroupModel.Gate {
        var gate = DockGroupModel.Gate()
        let screens = DockDimmer.screens()
        let strip = readStrip()
        let edge = FullScreenDock.dockEdge()
        gate.dockHides = DockScreenDock.autohide || (SpaceWindows.spaces().map { !$0.current.isDisjoint(with: $0.fullScreen) } ?? false)
        gate.showing = strip.map { DockDimModel.showing(strip: $0, screens: screens) } ?? .hidden
        if let strip {
            if gate.showing == .fully { lastShownStrip = strip }
            let screen = screens.first { $0.intersects(strip.insetBy(dx: -strip.width, dy: -strip.height)) }
            let shown = DesktopBarModel.shownStrip(strip, lastShown: lastShownStrip, screen: screen)
            gate.pointerNearDock = DockGroupModel.nearDock(DesktopBar.pointer(), shown: shown, screen: screen, edge: edge)
        } else {
            // Where the Dock is can't be told, so neither can whether it's out of view or the pointer away from it.
            gate.pointerNearDock = true
        }
        gate.buttonDown = NSEvent.pressedMouseButtons != 0
        gate.dockMenu = Self.dockMenuIsOpen()
        gate.ownBusy = isBusy()
        gate.missionControl = DesktopBar.missionControlIsOpen()
        gate.locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        gate.pointerStillFor = Self.pointerStillFor()
        return gate
    }

    // A menu of the Dock's is open: it's then a window of the Dock's at the menus' level (as the Move-to test reads it).
    static func dockMenuIsOpen() -> Bool {
        guard let pid = DockProcess().pid() else { return false }
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).contains {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == level
        }
    }

    // Since the pointer last moved, or a button was last pressed or let go, in seconds.
    static func pointerStillFor() -> TimeInterval {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                                    .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
    }

    // Until a Dock with another pid answers for its strip of icons, every 20 ms, then watched for watchAfter more to see
    // whether it came into view. hidden: it should stay out of view (an auto-hidden Dock). If it comes into view, how
    // long after it answered, how far the pointer was from the Dock's edge of the screen then, and whether a button was down.
    static func waitForDock(_ old: pid_t, hidden: Bool, _ done: @escaping (DockGroupModel.Back) -> Void) {
        let started = ProcessInfo.processInfo.systemUptime
        let reader = DockDimDock()
        var result = DockGroupModel.Back()
        func check() {
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            if result.ms == nil, let pid = DockProcess().pid(), pid != old, reader.stripFrame() != nil { result.ms = Int(elapsed * 1000) }
            if hidden, let back = result.ms, result.showedAfter == nil, let strip = reader.stripFrame(),
               DockDimModel.showing(strip: strip, screens: DockDimmer.screens()) != .hidden {
                result.showedAfter = Int(elapsed * 1000) - back
                result.pointerFromEdge = distanceFromEdge(DesktopBar.pointer(), strip: strip)
                result.buttonDown = NSEvent.pressedMouseButtons != 0
            }
            if let back = result.ms, elapsed * 1000 >= Double(back) + watchAfter * 1000 { return done(result) }
            guard elapsed < restartWait else { return done(result) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: check)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: check)
    }

    // How far a point is from the Dock's edge of the screen the strip is on, in points.
    static func distanceFromEdge(_ point: CGPoint, strip: CGRect) -> Int? {
        guard let screen = DockDimmer.screens().first(where: { $0.intersects(strip.insetBy(dx: -strip.width, dy: -strip.height)) }) else { return nil }
        switch FullScreenDock.dockEdge() {
        case .bottom: return Int(screen.maxY - point.y)
        case .left: return Int(point.x - screen.minX)
        case .right: return Int(screen.maxX - point.x)
        }
    }
}

extension AppDelegate {
    @objc func toggleDockGroup() {
        Settings.dockGroupEnabled.toggle()
        dockGrouper.setEnabled(Settings.dockGroupEnabled)
    }
}
