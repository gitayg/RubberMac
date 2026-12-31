import AppKit

// The part of --selftest extrascreen that's about several computers: where their screens go, dragging them, taking over
// the one an older version had, and the page.
extension ExtraScreen {
    private typealias A = ExtraScreenArrangement
    private static let desk = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: -200, width: 2560, height: 1440)]
    private static let hd = CGSize(width: 1920, height: 1080)

    private static func at(_ x: CGFloat, _ y: CGFloat, _ size: CGSize = hd) -> CGRect { CGRect(origin: CGPoint(x: x, y: y), size: size) }

    // What macOS takes: each touches another, none overlap.
    private static func isTaken(_ frames: [CGRect], around fixed: [CGRect]) -> Bool {
        let all = fixed + frames
        return all.indices.allSatisfy { index in
            let others = all.enumerated().filter { $0.offset != index }.map(\.element)
            return A.fits(all[index], among: others)
        }
    }

    static func arrangementChecks(_ check: Check) {
        func resolve(_ origins: [CGPoint?], _ fixed: [CGRect] = desk) -> [CGRect] { A.resolve(origins.map { .init(size: hd, origin: $0) }, around: fixed) }
        check(resolve([nil]) == [at(-1920, 0)] && A.resolve([.init(size: hd, side: .right)], around: desk) == [at(4072, -200)], "one never put anywhere goes at the end of the screens, left or right")
        check(resolve([nil, nil]) == [at(-1920, 0), at(-3840, 0)], "and a second one beyond it")
        check(resolve([CGPoint(x: -1920, y: 300), CGPoint(x: -420, y: -1080)]) == [at(-1920, 300), at(-420, -1080)], "two that fit where they were put stay there")
        check(resolve([CGPoint(x: -3840, y: 0), CGPoint(x: -1920, y: 0)]) == [at(-3840, 0), at(-1920, 0)], "also when one only touches the other, whatever their order")
        check(resolve([CGPoint(x: -1950, y: 20)]) == [at(-1920, 20)], "a gap is closed: \(resolve([CGPoint(x: -1950, y: 20)]))")
        check(resolve([CGPoint(x: -1800, y: 20)]) == [at(-1920, 20)], "and an overlap undone")
        let same = resolve([CGPoint(x: -1920, y: 0), CGPoint(x: -1920, y: 0)])
        check(same[0] == at(-1920, 0) && isTaken(same, around: desk), "two wanted in one place: the first gets it and the second goes beside it: \(same)")
        let corner = resolve([CGPoint(x: -1920, y: -1080)])[0]
        check(A.side(of: corner, to: desk[0]) == .left && corner.maxY - desk[0].minY >= A.contact && isTaken([corner], around: desk), "touching only at a corner isn't enough for the pointer to get across: \(corner)")
        // A monitor gone: what hung on to it comes along.
        let alone = resolve([CGPoint(x: 4072, y: -200), CGPoint(x: 5992, y: -200)], [desk[0]])
        check(isTaken(alone, around: [desk[0]]), "with a monitor gone, both still have a place: \(alone)")
        // Any wishes at all end somewhere macOS takes.
        var random = SystemRandomNumberGenerator(), bad: [CGRect] = []
        for _ in 0..<3000 where bad.isEmpty {
            let some = (0..<Int.random(in: 1...4, using: &random)).map { _ in
                A.Wanted(size: [hd, CGSize(width: 1280, height: 720), CGSize(width: 1080, height: 1920)].randomElement(using: &random)!,
                         origin: Bool.random() ? CGPoint(x: Int.random(in: -6000...6000), y: Int.random(in: -4000...4000)) : nil, side: A.Side.allCases.randomElement()!)
            }
            let frames = A.resolve(some, around: desk)
            if !isTaken(frames, around: desk) || frames != A.resolve(zip(some, frames).map { .init(size: $0.size, origin: $1.origin) }, around: desk) { bad = frames }
        }
        check(bad.isEmpty, "wherever up to four are wanted, they all touch, none overlap, and arranging them again moves nothing \(bad)")
        check(A.nearest(to: at(-1900, 30), among: desk, pull: 100) == at(-1920, 0) && A.nearest(to: at(-1900, 300), among: desk, pull: 100) == at(-1920, 300),
              "dragged nearly level it's made level, and further off it isn't")
        let low = A.nearest(to: at(-1950, -1050), among: desk)
        check(low == at(-1920, A.contact - 1080), "and always far enough along the edge for the pointer to get across: \(low)")
        check(A.side(of: at(-1920, 0), to: desk[0]) == .left && A.side(of: at(0, 982), to: desk[0]) == .below && A.side(of: at(-1920, -1080), to: desk[0]) == nil, "which side one is on")
    }

    private static func setup(_ own: [CGRect] = desk, added: [String: CGRect] = [:]) -> ExtraScreens.Setup {
        .init(own: own.enumerated().map { .init(id: "OWN-\($1.minX)", name: "Screen \($0)", frame: $1, isMain: $0 == 0) }, added: added)
    }

    static func planChecks(_ check: Check) {
        var dell = ExtraScreenComputer(hub: sampleAccess.hub, device: "dell"), atom = ExtraScreenComputer(hub: sampleAccess.hub, device: "atom")
        let both = setup(), laptop = setup([desk[0]])
        dell.put(at: CGPoint(x: 4072, y: 0), setup: both.key)
        dell.put(at: CGPoint(x: 0, y: -1080), setup: laptop.key)
        check(ExtraScreens.plan([dell], both)["dell"] == at(4072, 0) && ExtraScreens.plan([dell], laptop)["dell"] == at(0, -1080), "each set of monitors has a place of its own")
        let third = setup([desk[0], at(-1920, 0)])
        check(ExtraScreens.plan([dell], third)["dell"] == at(0, -1080), "and with new monitors it goes where it was last")
        check(setup([desk[0], desk[1]]).key == both.key && both.key != laptop.key, "monitors are told apart")
        atom.put(at: CGPoint(x: -1920, y: 0), setup: both.key)
        dell.put(at: CGPoint(x: -1920, y: 0), setup: both.key)
        let on = setup(added: ["atom": at(-1920, 0)])
        let plan = ExtraScreens.plan([dell, atom], on)
        check(plan["atom"] == at(-1920, 0) && plan["dell"] != plan["atom"] && isTaken(Array(plan.values), around: desk), "one that's off never pushes away one that's on: \(plan)")
        check(on.isMoved(from: setup(added: ["atom": at(-1920, 300)])), "an added screen elsewhere and all else the same: someone moved it in System Settings")
        check(!on.isMoved(from: setup()) && !on.isMoved(from: setup([desk[0]], added: ["atom": at(-1920, 300)])) && !on.isMoved(from: on)
              && !on.isMoved(from: setup(added: ["atom": at(-1920, 0, CGSize(width: 1280, height: 720))])), "but not when screens came, went or changed size")
        check(dell.size == CGSize(width: 1920, height: 1080), "one never connected is drawn as an ordinary screen")
        dell.machine = sampleMachine
        dell.machine?.modes = [.init(id: "m", width: 2880, height: 1800, hertz: 60)]
        dell.machine?.current = "m"
        dell.machine?.scale = 2
        check(dell.size == CGSize(width: 1440, height: 900), "and a dense one at its size in points")
    }

    static func canvasChecks(_ check: Check) {
        let canvas = ExtraScreenCanvas()
        canvas.setFrameSize(NSSize(width: 460, height: ExtraScreenCanvas.height))
        var puts: [(String, CGPoint)] = []
        canvas.onPut = { puts.append(($0, $1)) }
        var ended = 0
        canvas.onDragEnd = { ended += 1 }
        canvas.show([.init(id: "OWN-0", name: "Built-in Display", frame: desk[0], kind: .own, isMain: true), .init(id: "OWN-1", name: "DELL P2425H", frame: desk[1], kind: .own),
                     .init(id: "atom", name: "atom", frame: at(-1920, 0), kind: .on), .init(id: "dell", name: "opti", frame: at(0, -1080), kind: .off)])
        func middle(_ id: String) -> CGPoint { canvas.tiles.first { $0.id == id }.map { CGPoint(x: canvas.rect($0.frame).midX, y: canvas.rect($0.frame).midY) } ?? .zero }
        check(canvas.tiles.allSatisfy { canvas.bounds.contains(canvas.rect($0.frame)) }, "all the screens fit on it")
        let ratio = canvas.rect(desk[1]).width / canvas.rect(desk[0]).width
        check(abs(ratio - 2560 / 1512) < 0.001, "to scale")
        canvas.begin(middle("OWN-1"))
        check(!canvas.isDragging, "the Mac's own screens can't be dragged")
        let from = middle("atom")
        canvas.begin(from)
        check(canvas.isDragging, "another computer's can")
        canvas.end()
        check(puts.isEmpty && ended == 1 && !canvas.isDragging, "a click alone moves nothing")
        canvas.begin(from)
        let to = CGPoint(x: canvas.rect(desk[1]).maxX + canvas.rect(at(0, 0)).width / 2 + 3, y: canvas.rect(desk[1]).minY + canvas.rect(at(0, 0)).height / 2 + 3)
        canvas.go(to: to)
        canvas.end()
        check(puts.map(\.0) == ["atom"] && puts[0].1 == CGPoint(x: 4072, y: -200) && ended == 2, "dragged to the right of them, it lands against the monitor there, level with it: \(puts)")
        canvas.begin(middle("dell"))
        canvas.go(to: middle("OWN-0"))
        canvas.end()
        let landed = puts.last.map { CGRect(origin: $0.1, size: hd) } ?? .zero
        check(puts.last?.0 == "dell" && A.fits(landed, among: canvas.tiles.filter { $0.id != "dell" }.map(\.frame)), "dropped on another screen, one that's off goes beside it: \(landed)")
        check(canvas.accessibilityLabel()?.contains("opti, off") == true, "VoiceOver hears which are there")
    }

    // Two computers beside a Mac with a monitor, one of them off.
    static var sampleFacts: ExtraScreenFacts {
        var facts = ExtraScreenFacts(computers: [
            .init(device: "hc-1", name: "pat-desk", state: .on(.cable), machine: sampleMachine, rate: "1920x1080@74.949"), .init(device: "hc-2", name: "atom")])
        facts.tiles = [.init(id: "OWN-0", name: "Built-in Display", frame: desk[0], kind: .own, isMain: true), .init(id: "OWN-1", name: "DELL U2720Q", frame: desk[1], kind: .own),
                       .init(id: "hc-1", name: "pat-desk", frame: at(-1920, 0), kind: .on), .init(id: "hc-2", name: "atom", frame: at(-420, -1080), kind: .off)]
        return facts
    }

    static func pageChecks(_ check: Check) {
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        func page(_ extra: ExtraScreenFacts) -> SettingsPage? {
            var facts = SettingsFacts()
            facts.extra = extra
            return delegate.settingsPages(facts).first { $0.id == AppDelegate.extraScreenPageID }
        }
        func row(_ computer: ExtraScreenFacts.Computer) -> (label: String, enabled: Bool, note: String, key: String) {
            guard let row = page(.init(computers: [computer]))?.rows.first(where: { $0.title == computer.name }), case .button(let label, let enabled) = row.control else { return ("", false, "", "") }
            return (label, enabled, row.note ?? "", row.key ?? "")
        }
        let empty = page(.init())
        check(empty?.sections.count == 1 && empty?.rows.first?.title == "Access Note", "with no computer yet, the page only asks for one")
        var one = ExtraScreenFacts.Computer(device: "hc-1", name: "pat-desk")
        check(row(one) == ("Connect", true, "Off", "hc-1"), "one that's here can be connected")
        one.isReady = false
        check(!row(one).enabled && row(one).note.contains("new access note"), "but not without its token")
        one.isReady = true
        one.state = .working("Looking…")
        check(row(one) == ("Cancel", true, "Looking…", "hc-1"), "while connecting it says what it's doing, and can be cancelled")
        one.state = .failed("Why")
        check(row(one) == ("Connect", true, "Why", "hc-1"), "a failure says why and can be tried again")
        one.state = .on(.cable)
        one.machine = sampleMachine
        one.rate = "1920x1080@74.949"
        check(row(one) == ("Turn Off", true, "On, over the cable", "hc-1"), "on, it says how")
        let two = sampleFacts, both = page(two)
        check(both?.sections.count == 4 && both?.rows.filter { $0.key == "hc-1" }.count == 2 && both?.rows.filter { $0.key == "hc-2" }.map(\.title) == ["atom", "Forget This Computer"],
              "two computers have a card each, and each button knows whose it is")
        func items(_ title: String) -> [[NSMenuItem]] { (both?.rows ?? []).compactMap { row in if row.title == title, case .popup(let items) = row.control { items } else { nil } } }
        check(items("Refresh Rate").map { $0.first { $0.state == .on }?.representedObject as? [String] } == [["hc-1", "1920x1080@74.949"]], "one with a choice of refresh rates offers it")
        check(items("Place").map { $0.first { $0.state == .on }?.title } == ["Left of Built-in Display", "Above Built-in Display"]
              && items("Place").first?.map(\.title).contains("Below atom") == true, "each can be placed without dragging, beside any other")
        one.machine?.locked = true
        check(page(.init(computers: [one]))?.rows.contains { $0.title.contains("sign in on it") } == true, "a locked computer says to sign in on it")
        let unanswered = (both?.rows ?? []).filter { row in row.action.map { (row.target as? NSObject)?.responds(to: $0) != true } ?? false }
        check(unanswered.isEmpty && (items("Place") + items("Refresh Rate")).joined().allSatisfy { $0.isSeparatorItem || ($0.target as? NSObject)?.responds(to: $0.action) == true }, "every control reaches its action")
        var pressed: String?
        let view = both?.rows.first { $0.key == "hc-2" }.map { SettingsRowView(row: $0, width: 460) { _, _, sender, _ in pressed = (sender as? NSView)?.identifier?.rawValue } }
        view?.subviews.compactMap { $0 as? NSButton }.first?.performClick(nil)
        check(pressed == "hc-2", "and a press says which computer: \(pressed ?? "none")")
    }

    static func savingChecks(_ check: Check) {
        let scratch = Scratch("saving"), device = sampleAccess.device
        defer { scratch.remove() }
        let screens = scratch.screens()
        check(screens.all.isEmpty && !screens.take(note: "milk, eggs") && screens.problem != nil && screens.all.isEmpty, "a clipboard with no note changes nothing, and says so")
        check(screens.take(note: sampleNote) && screens.all.map(\.access) == [sampleAccess] && screens.draft == ExtraScreenAccess() && screens.problem == nil, "a note adds its computer")
        check(scratch.tokens.of(device).read(for: sampleAccess.hub) == sampleAccess.token, "the token is in the keychain")
        let file = "\(scratch.store.defaults.persistentDomain(forName: scratch.suite) ?? [:]) \(String(decoding: scratch.store.defaults.data(forKey: ExtraScreenStore.key) ?? Data(), as: UTF8.self))"
        check(file.contains(device) && !file.contains("mcp_"), "and not in the settings file")
        check(scratch.screens().all.map(\.access) == [sampleAccess], "it's there again when RubberMAC opens")
        screens.take(note: "mcp_fedcba9876543210")
        screens.take(note: "relay://\(device)")
        check(screens.all.count == 1 && screens.all[0].access.token == "mcp_fedcba9876543210" && screens.all[0].access.hub == sampleAccess.hub, "a new token for one that's here is for it, on its hub")
        screens.fill(ExtraScreenAccess(hub: "https://a.example.com", token: "mcp_aaaaaaaaaaaa"), tokenGiven: true)
        screens.fill(ExtraScreenAccess(hub: "https://b.example.com", token: screens.draft.token))
        check(screens.draft.token.isEmpty, "with another hub filled in, a token goes, so it's never sent to a hub it isn't for")
        screens.fill(ExtraScreenAccess())
        var changed = scratch.store.computers
        changed[0].hub = "https://other.example.com"
        scratch.store.computers = changed
        check(scratch.screens().all[0].access.token.isEmpty, "with another hub put in the settings file, it isn't sent there")
        screens.forget(device)
        check(screens.all.isEmpty && scratch.store.computers.isEmpty && scratch.tokens.of(device).read(for: sampleAccess.hub).isEmpty, "forgotten, it leaves the settings and the keychain")
    }

    static func severalChecks(_ check: Check) {
        let scratch = Scratch("several"), defaults = scratch.store.defaults
        defer { scratch.remove() }
        scratch.tokens.write("mcp_someone_elses", for: "https://hub.example.com")
        _ = scratch.screens()
        check(scratch.tokens.read(for: "https://hub.example.com") == "mcp_someone_elses", "with no old settings to take over, as in a copy of RubberMAC, the old token isn't touched")
        // As version 1.36 left it.
        defaults.set(sampleAccess.hub, forKey: "extraScreenHub")
        defaults.set(sampleAccess.device, forKey: "extraScreenDevice")
        defaults.set(try? JSONEncoder().encode(sampleMachine), forKey: "extraScreenMachine")
        defaults.set("1920x1080@74.949", forKey: "extraScreenRate")
        defaults.set(true, forKey: "extraScreenOn")
        defaults.set("right", forKey: "extraScreenSide")
        scratch.tokens.write(sampleAccess.token, for: sampleAccess.hub)
        let screens = scratch.screens(), one = screens.all.first
        check(screens.all.count == 1 && one?.access == sampleAccess && one?.machine == sampleMachine && one?.computer.rate == "1920x1080@74.949" && one?.computer.isOn == true && one?.computer.side == .right,
              "the computer an older version had is taken over, with all that was set")
        check(ExtraScreenStore.oldKeys.allSatisfy { defaults.object(forKey: $0) == nil } && scratch.tokens.read(for: sampleAccess.hub).isEmpty, "and the old settings and token are gone")

        let second = sampleNote.replacingOccurrences(of: "hc-1a2b3c4d", with: "hc-9f8e7d6c").replacingOccurrences(of: "mcp_0123456789abcdef", with: "mcp_second00000000")
        screens.take(note: second)
        check(scratch.screens().all.map(\.access.token) == [sampleAccess.token, "mcp_second00000000"], "a second computer has a token of its own")
        let moved = scratch.screens()
        moved.take(note: sampleNote.replacingOccurrences(of: "hub.example.com", with: "other.example.com"))
        check(moved.all[0].machine == nil && moved.all[0].computer.rate == nil && moved.all[0].access.hub == "https://other.example.com",
              "on another hub it may be another computer, so what was learned about it goes")
        scratch.store.computers = screens.all.map(\.computer)
        scratch.tokens.of(sampleAccess.device).write(sampleAccess.token, for: sampleAccess.hub)
        screens.screen("hc-9f8e7d6c")?.setRate("x")
        check(scratch.store.computers.map(\.rate) == ["1920x1080@74.949", "x"], "and a refresh rate of its own")
        try? FileManager.default.createDirectory(at: scratch.ssh.folder, withIntermediateDirectories: true)
        let hosts = scratch.ssh.folder.appendingPathComponent("known_hosts")
        func known() -> String { (try? String(contentsOf: hosts, encoding: .utf8)) ?? "" }
        try? "rubbermac-extra-screen ssh-ed25519 OLD\n".write(to: hosts, atomically: true, encoding: .utf8)
        var other = sampleMachine
        (other.device, other.hostKey) = ("hc-9f8e7d6c", "ssh-ed25519 BBBB")
        try? scratch.ssh.trustIfNew(sampleMachine)
        try? scratch.ssh.trust(other)
        let two = "rubbermac-hc-1a2b3c4d \(sampleMachine.hostKey)\nrubbermac-hc-9f8e7d6c ssh-ed25519 BBBB\n"
        check(known() == two, "each computer's key is trusted for that computer only: \(known())")
        other.hostKey = "ssh-ed25519 CCCC"
        try? scratch.ssh.trustIfNew(other)
        check(known() == two && scratch.ssh.arguments(other, host: "h", command: "report").contains("HostKeyAlias=rubbermac-hc-9f8e7d6c"), "and a different one later isn't just taken")

        let before = screens.plan(screens.setup())
        screens.put("hc-9f8e7d6c", at: CGPoint(x: 0, y: -1080))
        let now = screens.plan(screens.setup())
        check(now["hc-9f8e7d6c"]?.origin == CGPoint(x: 0, y: -1080) && now["hc-1a2b3c4d"] == before["hc-1a2b3c4d"] && scratch.screens().plan(screens.setup()) == now,
              "one is moved, the other stays, and both are there again when RubberMAC opens: \(now)")
        screens.forget("hc-1a2b3c4d")
        check(screens.all.map(\.access.token) == ["mcp_second00000000"] && !known().contains("hc-1a2b3c4d") && known().contains("BBBB"), "forgetting one leaves the other as it was")
    }
}
