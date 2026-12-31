import AppKit

// Another computer's screen as one more screen of this Mac. Its IT-AI agent shows the picture, which goes straight to it
// over the cable or Wi-Fi; the hub only gives leave. With an older hub or agent, the agent sets the computer up once for
// SSH and a player instead. One of these for each computer; ExtraScreens has them all.
final class ExtraScreen {
    enum State: Equatable {
        case off
        case working(String)
        // On, but the other computer isn't answering; it's looked for again every while.
        case waiting(String)
        case on(ExtraScreenFinder.Link)
        case failed(String)
    }

    private(set) var state = State.off {
        didSet {
            guard state != oldValue else { return }
            log("extra screen: \(state)")
            onChange?()
        }
    }
    private(set) var computer: ExtraScreenComputer { didSet { if computer != oldValue { onSave?() } } }
    var device: String { computer.device }
    var name: String { computer.machine?.name ?? device }
    private(set) var machine: ExtraScreenMachine? { get { computer.machine } set { computer.machine = newValue } }
    private(set) lazy var access = ExtraScreenAccess(hub: computer.hub, device: device, token: token.read(for: computer.hub))
    var onChange: (() -> Void)?
    var onSave: (() -> Void)?
    // Its screen is there now, and has to go where it belongs.
    var onScreen: (() -> Void)?

    private let ssh: ExtraScreenSSH
    private let token: ExtraScreenToken
    var hub = { (access: ExtraScreenAccess) in ExtraScreenHub(access: access) }
    var pause = Duration.seconds(15)
    let windows: ExtraScreenWindows
    // The windows are put back again once a saved layout for all the screens has had its turn.
    private var windowsDue = false
    private var task: Task<Void, Never>?
    private(set) var line: ExtraScreenLine?
    private var host: String?
    private(set) var display: ExtraScreenDisplay?
    private(set) var streamer: ExtraScreenStreamer?

    init(_ computer: ExtraScreenComputer, ssh: ExtraScreenSSH, token: ExtraScreenToken, windows: ExtraScreenWindows) {
        self.computer = computer
        self.ssh = ssh
        self.token = token
        self.windows = windows
    }

    var isOff: Bool {
        switch state { case .off, .failed: true; default: false }
    }

    // A newer token for it, or the same computer on another hub. False when the keychain won't have it.
    @discardableResult
    func take(_ new: ExtraScreenAccess) -> Bool {
        guard new != access else { return true }
        guard token.write(new.token, for: new.hub) else { return false }
        if new.hub != access.hub {
            // Another hub may mean another computer by the same address, and the picture never just goes on to that.
            if !isOff, !access.hub.isEmpty {
                saveWindows()
                disconnect()
            }
            computer.machine = nil
            computer.rate = nil
        }
        access = new
        computer.hub = new.hub
        if case .failed = state { state = .off } else { onChange?() }
        return true
    }

    func put(at origin: CGPoint, setup: String) { computer.put(at: origin, setup: setup) }

    func setRate(_ id: String) {
        guard id != computer.rate else { return }
        computer.rate = id
        applyRate()
    }

    func connect(asked: Bool = true) {
        guard isOff else { return }
        guard machine?.isSetUpForSSH == true || access.isComplete else { state = .failed("Paste a new access note for it first."); return }
        guard CGPreflightScreenCaptureAccess() || (asked && CGRequestScreenCaptureAccess()) else {
            state = .failed("Extra Screens needs Screen Recording. Turn it on on the Permissions page, then connect again.")
            return
        }
        computer.isOn = true
        state = .working("Connecting…")
        let last = task
        task = Task { @MainActor [self] in
            // One that was just turned off may still be putting its screen away.
            await last?.value
            do { try await keepOn(asked: asked) } catch is CancellationError {} catch {
                state = .failed((error as? ExtraScreenError)?.message ?? error.localizedDescription)
            }
            if !Task.isCancelled {
                computer.isOn = false
                if case .failed = state {} else { state = .off }
            }
        }
    }

    func disconnect() {
        computer.isOn = false
        task?.cancel()
        line?.stop()
        state = .off
    }

    // Changes the other screen's rate under the picture, which goes on.
    func applyRate() {
        guard case .on = state, let machine, let rate = rate(machine) else { return onChange?() ?? () }
        guard let host else {
            let hub = hub(access)
            Task { @MainActor [weak self] in
                do {
                    _ = try await hub.screen(.rate, mode: rate.id)
                    log("extra screen: \(rate.title) set")
                } catch { log("extra screen: \(rate.title) couldn't be set: \(Self.words(error))") }
                self?.onChange?()
            }
            return
        }
        let ssh = ssh
        Task { @MainActor [weak self] in
            let result = try? await ExtraScreenSSH.run("/usr/bin/ssh", ssh.arguments(machine, host: host, command: "rate \(rate.id)"), timeout: 12)
            log("extra screen: \(rate.title) \(result?.status == 0 ? "set" : "couldn't be set: \(result?.errors.suffix(200) ?? "")")")
            self?.onChange?()
        }
    }

    // Also gives up the screen, and takes RubberMAC's key and helper off the other computer if they're there and it can
    // still be reached.
    func forget() {
        disconnect()
        let hub = hub(access), ssh = ssh
        if access.isComplete, let machine {
            Task {
                if machine.fingerprint != nil { _ = try? await hub.screen(.close) }
                guard machine.isSetUpForSSH else { return }
                guard let key = try? await ssh.publicKey() else { return }
                let answer = try? await hub.run(ExtraScreenRemote.remove(publicKey: key))
                log("extra screen: \(answer?.contains("REMOVED") == true ? "took" : "couldn't take") the key off the other computer")
            }
        }
        windows.forget(device)
        ssh.forget(device)
        token.write("")
    }

    // MARK: Staying on

    enum Way: Equatable { case agent(ExtraScreenOffer), ssh, stayOff }

    @MainActor
    private func keepOn(asked: Bool) async throws {
        switch try await way(asked: asked) {
        case .agent(let offer): try await keepOnByAgent(offer)
        case .ssh: try await keepOnBySSH(asked: asked)
        case .stayOff: break
        }
    }

    // The agent itself when it can; what was set up over SSH otherwise. Once the agent has shown the screen, it's the one
    // to give leave: turned off by the owner, or with a token that's no longer good, SSH doesn't get around that.
    @MainActor
    func way(asked: Bool) async throws -> Way {
        let hasSSH = machine?.isSetUpForSSH == true, wasGiven = machine?.fingerprint != nil
        guard access.isComplete else { return .ssh }
        state = .working("Asking IT-AI for its screen…")
        while true {
            do { return .agent(try await open(unattended: !asked)) } catch let refusal as ExtraScreenRefusal {
                log("extra screen: \(refusal.message)")
                switch refusal.kind {
                case .endedThere: return .stayOff
                case .old: return .ssh
                case .unreachable where hasSSH: return .ssh
                case _ where hasSSH && !wasGiven: return .ssh
                case .notReady, .unreachable: break
                case .unsupported, .notAllowed, .turnedOff, .token: throw ExtraScreenError(message: refusal.message, isFinal: true)
                }
                state = .waiting(refusal.message)
                try await Task.sleep(for: pause)
            }
        }
    }

    // A ticket for the screen, at the refresh rate chosen.
    @MainActor
    private func open(unattended: Bool) async throws -> ExtraScreenOffer {
        let from = access, hub = hub(from)
        // SSH needs no hub, so one that's out of reach doesn't hold it up for long.
        let answer = try await hub.screen(.open, unattended: unattended, within: machine?.isSetUpForSSH == true ? 10 : 60)
        try Task.checkCancellation()
        // It was given another hub meanwhile.
        guard access.hub == from.hub else { throw CancellationError() }
        guard var offer = ExtraScreenOffer(answer, device: from.device) else {
            throw ExtraScreenRefusal(kind: .unreachable, message: "The IT-AI hub gave an answer RubberMAC can't read.")
        }
        if let machine, machine.isSetUpForSSH { offer.machine.keepSSH(of: machine) }
        keep(offer.machine)
        if let rate = rate(offer.machine), rate.id != offer.machine.current {
            do { _ = try await hub.screen(.rate, mode: rate.id) } catch { log("extra screen: \(rate.title) couldn't be set: \(Self.words(error))") }
            try Task.checkCancellation()
        }
        return offer
    }

    @MainActor
    private func keepOnByAgent(_ first: ExtraScreenOffer) async throws {
        var offer: ExtraScreenOffer? = first, misses = 0
        while true {
            try Task.checkCancellation()
            if offer == nil {
                guard case .agent(let new) = try await wayByAgent() else { return }
                offer = new
            }
            guard let now = offer else { return }
            state = .working("Connecting to \(now.machine.name)…")
            let opened = await ExtraScreenLink.open(now)
            if Task.isCancelled, case .on(let link, _) = opened { link.finish() }
            try Task.checkCancellation()
            switch opened {
            case .on(let link, let how):
                misses = 0
                switch try await show(now.machine, over: link, how) {
                case .byHand: return
                case .failed(let why): throw ExtraScreenError(message: why, isFinal: true)
                case .needsTicket: offer = nil
                case .lost: break
                }
                state = .working("Connecting to \(now.machine.name) again…")
                try await Task.sleep(for: .seconds(1))
            case .refused("device", _): return
            case .refused("ticket", _), .refused("expired", _):
                offer = nil
                try await Task.sleep(for: .seconds(1))
            case .refused(_, let why):
                state = .waiting(why)
                try await Task.sleep(for: pause)
            case .unreachable:
                misses += 1
                state = .waiting(Self.outOfReach(now.machine.name))
                // A short cut is over soon, and the same ticket is still good. After a longer one it may be elsewhere.
                try await Task.sleep(for: misses < 4 ? .seconds(1) : pause)
                if misses >= 3 { offer = nil }
            }
        }
    }

    // A new ticket for a screen that was on. It was given leave before, so nothing here falls back to SSH.
    @MainActor
    private func wayByAgent() async throws -> Way {
        while true {
            do { return .agent(try await open(unattended: true)) } catch let refusal as ExtraScreenRefusal {
                log("extra screen: \(refusal.message)")
                switch refusal.kind {
                case .endedThere: return .stayOff
                case .notReady, .unreachable, .old: break
                case .unsupported, .notAllowed, .turnedOff, .token: throw ExtraScreenError(message: refusal.message, isFinal: true)
                }
                state = .waiting(refusal.message)
                try await Task.sleep(for: pause)
            }
        }
    }

    private static func outOfReach(_ name: String) -> String {
        "Can't reach \(name) over your network. Is it on, and on the same cable or Wi-Fi? "
            + "If macOS asked about your local network, RubberMAC has to be allowed under Privacy & Security › Local Network."
    }

    private static func words(_ error: Error) -> String {
        (error as? ExtraScreenRefusal)?.message ?? (error as? ExtraScreenError)?.message ?? error.localizedDescription
    }

    @MainActor
    private func keepOnBySSH(asked: Bool) async throws {
        var asked = asked
        while true {
            try Task.checkCancellation()
            if machine?.isSetUpForSSH != true { try await setUp(asked: asked) } else if machine?.helper != ExtraScreenRemote.helperHash, access.isComplete {
                // An older helper still shows the picture, so an expired token or a hub that's down doesn't stop it.
                do { try await setUp(asked: asked) } catch {
                    try Task.checkCancellation()
                    log("extra screen: the helper there stays as it is: \((error as? ExtraScreenError)?.message ?? "\(error)")")
                }
            }
            asked = false
            guard let machine else { throw ExtraScreenError(message: "The other computer isn't set up yet.", isFinal: true) }
            try ssh.trustIfNew(machine)
            guard let found = await locate(machine) else {
                try Task.checkCancellation()
                state = .waiting(Self.outOfReach(machine.name))
                try await Task.sleep(for: pause)
                continue
            }
            try Task.checkCancellation()
            keep(found.machine)
            let player = try ExtraScreenPlayer(ssh.arguments(found.machine, host: found.host, command: "play \(rate(found.machine)?.id ?? "-")"),
                                               name: found.machine.name)
            host = found.host
            defer { host = nil }
            switch try await show(found.machine, over: player, found.link) {
            case .byHand: return
            case .failed(let why): throw ExtraScreenError(message: why, isFinal: true)
            case .lost, .needsTicket: break
            }
            state = .working("Connecting to \(machine.name) again…")
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func keep(_ new: ExtraScreenMachine) {
        var new = new
        if new.fingerprint == nil { new.fingerprint = machine?.fingerprint }
        machine = new
    }

    @MainActor
    func setUp(asked: Bool) async throws {
        let from = access
        let setup = ExtraScreenSetup(hub: hub(from), ssh: ssh,
                                     mayInstall: { missing in asked && Self.askToInstall(missing) },
                                     progress: { [weak self] in self?.state = .working($0) })
        let found = try await setup.run()
        try Task.checkCancellation()
        // It was given another hub meanwhile.
        guard access.hub == from.hub else { throw CancellationError() }
        keep(found)
    }

    @MainActor
    private func locate(_ machine: ExtraScreenMachine) async -> ExtraScreenFinder.Found? {
        state = .working("Looking for \(machine.name)…")
        if let found = await ExtraScreenFinder.find(machine, ssh: ssh) { return found }
        guard access.isComplete, !Task.isCancelled else { return nil }
        state = .working("Asking IT-AI where \(machine.name) is…")
        guard let output = try? await hub(access).run(ExtraScreenRemote.report),
              !Task.isCancelled, let told = ExtraScreenRemote.machine(from: output, device: machine.device), told.addresses != machine.addresses,
              (try? ssh.trust(told)) != nil else { return nil }
        return await ExtraScreenFinder.find(told, ssh: ssh)
    }

    // The picture over a line that's ready, until it ends. Stopped from the menu bar counts as by hand.
    @MainActor
    private func show(_ machine: ExtraScreenMachine, over line: ExtraScreenLine, _ link: ExtraScreenFinder.Link) async throws -> ExtraScreenEnd {
        let streamer = ExtraScreenStreamer(line: line)
        self.line = line
        self.streamer = streamer
        defer { self.line = nil; self.streamer = nil }
        let screen: ExtraScreenDisplay, mode = machine.currentMode ?? ExtraScreenMachine.Mode(id: "-", width: 1920, height: 1080, hertz: 60)
        do {
            screen = try ExtraScreenDisplay(name: "\(machine.name) (Extra Screen)", device: machine.device, width: mode.width, height: mode.height,
                                            scale: machine.scale)
        } catch {
            line.stop()
            await streamer.stop()
            throw error
        }
        display = screen
        defer { display = nil }
        var stoppedByHand = false
        streamer.onStop = { error in
            log("extra screen: capturing stopped: \(error.localizedDescription)")
            DispatchQueue.main.async {
                if ExtraScreenStreamer.isByHand(error) { stoppedByHand = true }
                line.stop()
            }
        }
        (line as? ExtraScreenLink)?.onKeyframe = { [weak streamer] in streamer?.sendWhole() }
        do {
            try await screen.waitUntilActive()
            onScreen?()
            windows.screensChanged()
            try await streamer.start(display: screen.id, width: mode.width, height: mode.height)
            try Task.checkCancellation()
        } catch {
            line.stop()
            await streamer.stop()
            throw error
        }
        // However it ends, before the screen goes and macOS moves its windows away.
        defer { saveWindows() }
        state = .on(link)
        windows.connected(machine.device)
        putWindowsBack()
        windowsDue = true
        let watch = machine.locked ? watchLock(machine) : nil
        let saving = keepSavingWindows()
        var end = ExtraScreenEnd.lost("")
        for await how in line.ended { end = how }
        watch?.cancel()
        saving.cancel()
        windowsDue = false
        await streamer.stop()
        try Task.checkCancellation()
        log("extra screen: the picture ended: \(stoppedByHand ? .byHand : end)")
        return stoppedByHand ? .byHand : end
    }

    // MARK: Its windows

    func saveWindows() {
        guard let display, let machine else { return }
        windows.save(machine.device, screen: CGDisplayBounds(display.id))
    }

    private func putWindowsBack() {
        guard let display, case .on = state else { return }
        let moved = windows.putBack(device, screen: CGDisplayBounds(display.id))
        if moved > 0 { log("extra screen: put \(moved) windows back on \(name)") }
    }

    func screensSettled() {
        guard windowsDue else { return }
        windowsDue = false
        windows.again(device)
        putWindowsBack()
    }

    // An app opened after the screen connected, as all are when the Mac restarts, takes a while to show its windows.
    func opened(_ app: NSRunningApplication) {
        guard case .on = state, let id = app.bundleIdentifier, windows.wants(id, device) else { return }
        for delay in [1.0, 3, 8, 20] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                if let self, windows.wants(id, device) { putWindowsBack() }
            }
        }
    }

    // For when RubberMAC itself ends without a chance to save them.
    @MainActor
    private func keepSavingWindows() -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            // With layouts off nothing tells when the screens have settled.
            if !Settings.layoutsEnabled {
                try? await Task.sleep(for: .seconds(LayoutKeeper.settleDelay))
                if !Task.isCancelled { self?.screensSettled() }
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(LayoutKeeper.saveInterval))
                if !Task.isCancelled { self?.putWindowsBack(); self?.saveWindows() }
            }
        }
    }

    func rate(_ machine: ExtraScreenMachine) -> ExtraScreenMachine.Mode? {
        machine.rates.first { $0.id == computer.rate } ?? machine.rates.last
    }

    // Until someone signs in there, so the page stops saying it's locked.
    @MainActor
    private func watchLock(_ machine: ExtraScreenMachine) -> Task<Void, Never> {
        let host = host, hub = hub(access)
        return Task { @MainActor [weak self, ssh] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(host == nil ? 15 : 5))
                guard !Task.isCancelled else { return }
                let locked = if let host { await ssh.report(machine, at: host)?.locked } else { try? await hub.screen(.status).locked }
                if locked == false { self?.machine?.locked = false; self?.onChange?(); return }
            }
        }
    }

    private static func askToInstall(_ missing: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Install \(missing.joined(separator: " and ")) on the other computer?"
        alert.informativeText = "It needs " + (missing.contains("mpv") ? "mpv to show the picture" : "")
            + (missing.count == 2 ? " and " : "") + (missing.contains("openssh-server") ? "OpenSSH to receive it. SSH will be turned on there, for keys only, no passwords" : "")
            + ".\n\nRubberMAC's own key can start only the picture there, nothing else."
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
