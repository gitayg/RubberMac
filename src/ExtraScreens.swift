import AppKit

// The computers whose screens this Mac uses, and where each screen is among the Mac's own.
final class ExtraScreens: Feature {
    static let shared = ExtraScreens()

    private(set) var all: [ExtraScreen] = []
    // Filled in by hand; once it has all three, it's a computer.
    private(set) var draft = ExtraScreenAccess()
    // Why the last thing filled in didn't help.
    private(set) var problem: String?
    var onChange: (() -> Void)?
    var hub = { (access: ExtraScreenAccess) in ExtraScreenHub(access: access) }

    private let store: ExtraScreenStore, tokens: ExtraScreenToken, ssh: ExtraScreenSSH
    let windows: ExtraScreenWindows
    // The screens as they were last seen or put, to tell a change someone made in System Settings from the others.
    private var seen: Setup?
    private var settling = Date.distantPast

    init(store: ExtraScreenStore = ExtraScreenStore(), tokens: ExtraScreenToken = .shared, ssh: ExtraScreenSSH = .shared, windows: ExtraScreenWindows? = nil) {
        (self.store, self.tokens, self.ssh) = (store, tokens, ssh)
        self.windows = windows ?? ExtraScreenWindows(file: ssh.folder.appendingPathComponent("windows.json"))
        store.takeOverOld(tokens)
        all = store.computers.map(make)
    }

    var wantsAccess: Bool { false }
    func restartTaps() {}
    func start() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in self?.screensChanged()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
            [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.all.forEach { $0.opened(app) }
        }
        for screen in all where screen.computer.isOn { screen.connect(asked: false) }
    }

    func screen(_ device: String) -> ExtraScreen? { all.first { $0.device == device } }
    func saveWindows() { all.forEach { $0.saveWindows() } }
    func screensSettled() { all.forEach { $0.screensSettled() } }

    private func make(_ computer: ExtraScreenComputer) -> ExtraScreen {
        let screen = ExtraScreen(computer, ssh: ssh, token: tokens.of(computer.device), windows: windows)
        screen.hub = { [weak self] in self?.hub($0) ?? ExtraScreenHub(access: $0) }
        screen.onChange = { [weak self] in self?.onChange?() }
        screen.onSave = { [weak self] in self?.save() }
        screen.onScreen = { [weak self] in self?.arrange() }
        return screen
    }

    private func save() { store.computers = all.map(\.computer) }

    // MARK: Adding and forgetting

    // Whatever the text has: a whole access note, or just one of the three. False when it has none.
    @discardableResult
    func take(note: String) -> Bool {
        let found = ExtraScreenAccess.parse(note)
        guard !(found.hub + found.device + found.token).isEmpty else {
            problem = "The clipboard has no IT-AI access note. Copy the note, then press Paste"
            onChange?()
            return false
        }
        var next = draft
        if !found.hub.isEmpty { next.hub = found.hub }
        if !found.device.isEmpty { next.device = found.device }
        if !found.token.isEmpty { next.token = found.token }
        fill(next, tokenGiven: !found.token.isEmpty)
        return true
    }

    func fill(_ next: ExtraScreenAccess, tokenGiven: Bool = false) {
        problem = nil
        draft = draft.changed(to: next, tokenGiven: tokenGiven)
        // A new token for one that's here is for the hub it's on, unless another is given.
        if draft.hub.isEmpty, !draft.token.isEmpty, let known = screen(draft.device) { draft.hub = known.access.hub }
        if draft.isComplete {
            if add(draft) { draft = ExtraScreenAccess() } else { problem = "The token couldn't be saved in your keychain." }
        }
        onChange?()
    }

    private func add(_ access: ExtraScreenAccess) -> Bool {
        if let known = screen(access.device) { return known.take(access) }
        guard tokens.of(access.device).write(access.token, for: access.hub) else { return false }
        all.append(make(ExtraScreenComputer(hub: access.hub, device: access.device)))
        save()
        return true
    }

    func forget(_ device: String) {
        guard let index = all.firstIndex(where: { $0.device == device }) else { return }
        let gone = all.remove(at: index)
        save()
        gone.forget()
        onChange?()
    }

    // MARK: Where they are

    // The Mac's screens at one moment.
    struct Setup: Equatable {
        struct Own: Equatable { var id: String; var name: String; var frame: CGRect; var isMain: Bool }
        var own: [Own]
        var added: [String: CGRect]
        // The same for the same monitors, whatever their order.
        var key: String { own.map(\.id).sorted().joined(separator: "+") }
    }

    func setup() -> Setup {
        let active = ExtraScreenDisplay.active()
        let added = all.compactMap { screen in screen.display.map { (screen.device, $0.id) } }.filter { active.contains($0.1) }
        let names = Dictionary(NSScreen.screens.compactMap { screen in screen.displayID.map { ($0, screen.localizedName) } }) { first, _ in first }
        let own = active.filter { id in !added.contains { $0.1 == id } }.map {
            Setup.Own(id: BackgroundDimFront.identifier(of: $0), name: names[$0] ?? "Screen", frame: CGDisplayBounds($0), isMain: CGDisplayIsMain($0) != 0)
        }
        return Setup(own: own, added: Dictionary(added.map { ($0.0, CGDisplayBounds($0.1)) }) { first, _ in first })
    }

    // Where every computer's screen goes, those that are on first: one that's off is never in their way.
    static func plan(_ computers: [ExtraScreenComputer], _ setup: Setup) -> [String: CGRect] {
        var placed = setup.own.map(\.frame), result: [String: CGRect] = [:]
        for isOn in [true, false] {
            let some = computers.filter { (setup.added[$0.device] != nil) == isOn }
            let frames = ExtraScreenArrangement.resolve(some.map { $0.wanted(size: setup.added[$0.device]?.size ?? $0.size, setup: setup.key) }, around: placed)
            for (computer, frame) in zip(some, frames) { result[computer.device] = frame }
            placed += frames
        }
        return result
    }

    func plan(_ setup: Setup) -> [String: CGRect] { Self.plan(all.map(\.computer), setup) }

    // Puts the screens that are on where they belong.
    func arrange() {
        var now = setup()
        if seen?.key != now.key || seen.map({ Set($0.added.keys) }) != Set(now.added.keys) { settling = Date().addingTimeInterval(3) }
        // macOS may move the Mac's own screens as well, to close a gap one of these leaves, and then it takes a second go.
        for _ in 0..<3 {
            // With the menu bar moved to one of them in System Settings, every other screen's place is measured from it.
            guard !now.added.isEmpty, now.own.contains(where: \.isMain) else { break }
            let plan = plan(now)
            guard now.added.contains(where: { plan[$0.key]?.origin != $0.value.origin }) else { break }
            ExtraScreenDisplay.place(Dictionary(uniqueKeysWithValues: now.added.keys.compactMap { device in
                screen(device)?.display.map { ($0.id, plan[device]!.origin) }
            }))
            now = setup()
        }
        seen = now
    }

    func screensChanged() {
        windows.screensChanged()
        let now = setup()
        guard now != seen else { return }
        if let seen, now.isMoved(from: seen), now.own.contains(where: \.isMain), Date() > settling {
            for (device, frame) in now.added where seen.added[device] != frame { screen(device)?.put(at: frame.origin, setup: now.key) }
            self.seen = now
        } else { arrange() }
        onChange?()
    }

    var tiles: [ExtraScreenCanvas.Tile] {
        guard !all.isEmpty else { return [] }
        let now = setup(), plan = plan(now)
        return now.own.map { .init(id: $0.id, name: $0.name, frame: $0.frame, kind: .own, isMain: $0.isMain) }
            + all.map { .init(id: $0.device, name: $0.name, frame: now.added[$0.device] ?? plan[$0.device] ?? .zero, kind: now.added[$0.device] == nil ? .off : .on) }
    }

    func facts() -> ExtraScreenFacts {
        ExtraScreenFacts(computers: all.map { screen in
            .init(device: screen.device, name: screen.name, state: screen.state, machine: screen.machine, rate: screen.machine.flatMap(screen.rate)?.id,
                  isReady: screen.access.isComplete || screen.machine?.isSetUpForSSH == true)
        }, tiles: tiles, hub: draft.hub, device: draft.device, hasToken: !draft.token.isEmpty, problem: problem)
    }

    func put(_ device: String, _ side: ExtraScreenArrangement.Side, of other: String) {
        let tiles = tiles, others = tiles.filter { $0.id != device }.map(\.frame)
        guard let mine = tiles.first(where: { $0.id == device }), let next = tiles.first(where: { $0.id == other }) else { return }
        put(device, at: ExtraScreenArrangement.nearest(to: ExtraScreenArrangement.beside(next.frame, side, size: mine.frame.size), among: others).origin)
    }

    // Moves one's screen, or where it will be. The others are kept where they're seen to be.
    func put(_ device: String, at origin: CGPoint) {
        let now = setup(), plan = plan(now)
        for screen in all {
            guard let frame = screen.device == device ? CGRect(origin: origin, size: plan[device]?.size ?? .zero) : plan[screen.device] else { continue }
            screen.put(at: frame.origin, setup: now.key)
        }
        arrange()
        onChange?()
    }
}

extension ExtraScreens.Setup {
    // The same screens, and only added ones elsewhere: someone put them there.
    func isMoved(from old: Self) -> Bool {
        own == old.own && Set(added.keys) == Set(old.added.keys) && added != old.added && added.allSatisfy { old.added[$0.key]?.size == $0.value.size }
    }
}
