import AppKit

// Another computer's screen as one more screen of this Mac. The IT-AI agent on it sets it up once and says where it is;
// the picture goes straight to it over the cable or Wi-Fi.
final class ExtraScreen: Feature {
    static let shared = ExtraScreen()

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
    private(set) var machine: ExtraScreenMachine?
    private(set) lazy var access = ExtraScreenAccess(hub: Settings.extraScreenHub, device: Settings.extraScreenDevice,
                                                             token: token.read(for: Settings.extraScreenHub))
    var onChange: (() -> Void)?

    private let ssh: ExtraScreenSSH
    private let token: ExtraScreenToken
    var hub = { (access: ExtraScreenAccess) in ExtraScreenHub(access: access) }
    let windows: ExtraScreenWindows
    // The windows are put back again once a saved layout for all the screens has had its turn.
    private var windowsDue = false
    private var task: Task<Void, Never>?
    private(set) var player: Process?
    private var host: String?
    private(set) var display: ExtraScreenDisplay?
    private(set) var streamer: ExtraScreenStreamer?

    init(ssh: ExtraScreenSSH = .shared, token: ExtraScreenToken = .shared, windows: ExtraScreenWindows? = nil) {
        self.ssh = ssh
        self.token = token
        self.windows = windows ?? ExtraScreenWindows(file: ssh.folder.appendingPathComponent("windows.json"))
        machine = Settings.extraScreenMachine.flatMap { $0.device == Settings.extraScreenDevice ? $0 : nil }
    }

    var wantsAccess: Bool { false }
    func restartTaps() {}
    func start() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in self?.windows.screensChanged()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
            [weak self] note in (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { self?.opened($0) }
        }
        if Settings.extraScreenOn { connect(asked: false) }
    }

    var isOff: Bool {
        switch state { case .off, .failed: true; default: false }
    }

    // Whatever the text has: a whole access note, or just one of the three. False when it has none.
    @discardableResult
    func take(note: String) -> Bool {
        let found = ExtraScreenAccess.parse(note)
        var next = access
        if !found.hub.isEmpty { next.hub = found.hub }
        if !found.device.isEmpty { next.device = found.device }
        if !found.token.isEmpty { next.token = found.token }
        guard !(found.hub + found.device + found.token).isEmpty else { return false }
        save(next, tokenGiven: !found.token.isEmpty)
        return true
    }

    func save(_ new: ExtraScreenAccess, tokenGiven: Bool = false) {
        let next = access.changed(to: new, tokenGiven: tokenGiven)
        guard next != access else { return }
        if (next.token, next.hub) != (access.token, access.hub), !token.write(next.token, for: next.hub) {
            state = .failed("The token couldn't be saved in your keychain.")
            return
        }
        if next.device != access.device || (!access.hub.isEmpty && next.hub != access.hub) {
            // The picture never goes on to a computer that isn't the one filled in.
            if !isOff {
                saveWindows()
                disconnect()
            }
            machine = nil
            Settings.extraScreenMachine = nil
            Settings.extraScreenRate = nil
        }
        access = next
        Settings.extraScreenHub = next.hub
        Settings.extraScreenDevice = next.device
        if case .failed = state { state = .off } else { onChange?() }
    }

    func connect(asked: Bool = true) {
        guard isOff else { return }
        guard machine != nil || access.isComplete else { state = .failed("Paste the access note, or fill in the three fields, first."); return }
        guard CGPreflightScreenCaptureAccess() || (asked && CGRequestScreenCaptureAccess()) else {
            state = .failed("Extra Screen needs Screen Recording. Turn it on on the Permissions page, then connect again.")
            return
        }
        Settings.extraScreenOn = true
        state = .working("Connecting…")
        let last = task
        task = Task { @MainActor [self] in
            // One that was just turned off may still be putting its screen away.
            await last?.value
            do { try await keepOn(asked: asked) } catch is CancellationError {} catch {
                state = .failed((error as? ExtraScreenError)?.message ?? error.localizedDescription)
            }
            if !Task.isCancelled {
                Settings.extraScreenOn = false
                if case .failed = state {} else { state = .off }
            }
        }
    }

    func disconnect() {
        Settings.extraScreenOn = false
        task?.cancel()
        player?.terminate()
        state = .off
    }

    // Changes the other screen's rate under the picture, which goes on.
    func applyRate() {
        guard case .on = state, let host, let machine, let rate = rate(machine) else { return onChange?() ?? () }
        let ssh = ssh
        Task { @MainActor [weak self] in
            let result = try? await ExtraScreenSSH.run("/usr/bin/ssh", ssh.arguments(user: machine.user, host: host, command: "rate \(rate.id)"), timeout: 12)
            log("extra screen: \(rate.title) \(result?.status == 0 ? "set" : "couldn't be set: \(result?.errors.suffix(200) ?? "")")")
            self?.onChange?()
        }
    }

    // Also takes RubberMAC's key and helper off the other computer, if it can still be reached.
    func forget() {
        disconnect()
        let hub = hub(access), ssh = ssh
        if access.isComplete, machine != nil {
            Task {
                guard let key = try? await ssh.publicKey() else { return }
                let answer = try? await hub.run(ExtraScreenRemote.remove(publicKey: key))
                log("extra screen: \(answer?.contains("REMOVED") == true ? "took" : "couldn't take") the key off the other computer")
            }
        }
        windows.forget(access.device)
        save(ExtraScreenAccess())
        machine = nil
        Settings.extraScreenMachine = nil
        onChange?()
    }

    // MARK: Staying on

    @MainActor
    private func keepOn(asked: Bool) async throws {
        var asked = asked
        while true {
            try Task.checkCancellation()
            if machine == nil { try await setUp(asked: asked) } else if machine?.helper != ExtraScreenRemote.helperHash, access.isComplete {
                // An older helper still shows the picture, so an expired token or a hub that's down doesn't stop it.
                do { try await setUp(asked: asked) } catch {
                    try Task.checkCancellation()
                    log("extra screen: the helper there stays as it is: \((error as? ExtraScreenError)?.message ?? "\(error)")")
                }
            }
            asked = false
            guard let machine else { throw ExtraScreenError(message: "The other computer isn't set up yet.", isFinal: true) }
            guard let found = await locate(machine) else {
                try Task.checkCancellation()
                state = .waiting("Can't reach \(machine.name) over your network. Is it on, and on the same cable or Wi-Fi? "
                                 + "If macOS asked about your local network, RubberMAC has to be allowed under Privacy & Security › Local Network.")
                try await Task.sleep(for: .seconds(15))
                continue
            }
            try Task.checkCancellation()
            keep(found.machine)
            if try await show(found) { return }
            state = .working("Connecting to \(machine.name) again…")
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func keep(_ new: ExtraScreenMachine) {
        machine = new
        Settings.extraScreenMachine = new
    }

    @MainActor
    func setUp(asked: Bool) async throws {
        let from = access
        let setup = ExtraScreenSetup(hub: hub(from), ssh: ssh,
                                     mayInstall: { missing in asked && Self.askToInstall(missing) },
                                     progress: { [weak self] in self?.state = .working($0) })
        let found = try await setup.run()
        try Task.checkCancellation()
        // Another computer was filled in meanwhile.
        guard access.hub == from.hub, access.device == from.device else { throw CancellationError() }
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

    // True when someone closed it on the other computer or stopped the capture from the menu bar, so it stays off.
    @MainActor
    private func show(_ found: ExtraScreenFinder.Found) async throws -> Bool {
        let machine = found.machine
        let mode = machine.currentMode ?? ExtraScreenMachine.Mode(id: "-", width: 1920, height: 1080, hertz: 60)
        let screen = try ExtraScreenDisplay(name: "\(machine.name) (Extra Screen)", device: machine.device, width: mode.width, height: mode.height)
        display = screen
        defer { display = nil }
        try await screen.waitUntilActive()
        screen.place(Settings.extraScreenSide)
        windows.screensChanged()
        // However it ends, before the screen goes and macOS moves its windows away.
        defer { saveWindows() }

        var ends: [Int32] = [0, 0]
        guard Darwin.pipe(&ends) == 0 else { throw ExtraScreenError(message: "macOS is out of resources.") }
        _ = fcntl(ends[1], F_SETFD, FD_CLOEXEC)
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ssh.arguments(user: machine.user, host: found.host, command: "play \(rate(machine)?.id ?? "-")")
        process.standardInput = FileHandle(fileDescriptor: ends[0], closeOnDealloc: false)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        let ended = AsyncStream<Int32> { stream in
            process.terminationHandler = { stream.yield($0.terminationStatus); stream.finish() }
        }
        let streamer = ExtraScreenStreamer(pipe: ends[1])
        defer { close(ends[0]) }
        do { try process.run() } catch { await streamer.stop(); throw error }
        player = process
        host = found.host
        self.streamer = streamer
        defer { player = nil; host = nil; self.streamer = nil }
        let begun = Date()
        var stoppedByHand = false
        streamer.onStop = { error in
            log("extra screen: capturing stopped: \(error.localizedDescription)")
            DispatchQueue.main.async {
                if ExtraScreenStreamer.isByHand(error) { stoppedByHand = true }
                process.terminate()
            }
        }
        do {
            try await streamer.start(display: screen.id, width: mode.width, height: mode.height)
            try Task.checkCancellation()
        } catch {
            process.terminate()
            await streamer.stop()
            throw error
        }
        state = .on(found.link)
        windows.connected(machine.device)
        putWindowsBack()
        windowsDue = true
        let watch = machine.locked ? watchLock(found) : nil
        let saving = keepSavingWindows()
        var status: Int32 = 255
        for await code in ended { status = code }
        watch?.cancel()
        saving.cancel()
        windowsDue = false
        await streamer.stop()
        try Task.checkCancellation()
        if stoppedByHand { return true }
        let problem = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        log("extra screen: the picture ended (\(status)) \(problem.suffix(200))")
        if status == 3, Date().timeIntervalSince(begun) < 10 {
            throw ExtraScreenError(message: "\(machine.name) couldn't show the picture. \(problem.suffix(200))", isFinal: true)
        }
        return status == 0
    }

    // MARK: Its windows

    func saveWindows() {
        guard let display, let machine else { return }
        windows.save(machine.device, screen: CGDisplayBounds(display.id))
    }

    private func putWindowsBack() {
        guard let display, case .on = state else { return }
        let moved = windows.putBack(screen: CGDisplayBounds(display.id))
        if moved > 0 { log("extra screen: put \(moved) of its windows back") }
    }

    func screensSettled() {
        guard windowsDue else { return }
        windowsDue = false
        windows.again()
        putWindowsBack()
    }

    // An app opened after the screen connected, as all are when the Mac restarts, takes a while to show its windows.
    func opened(_ app: NSRunningApplication) {
        guard case .on = state, let id = app.bundleIdentifier, windows.wants(id) else { return }
        for delay in [1.0, 3, 8, 20] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                if self?.windows.wants(id) == true { self?.putWindowsBack() }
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
        machine.rates.first { $0.id == Settings.extraScreenRate } ?? machine.rates.last
    }

    // Until someone signs in there, so the page stops saying it's locked.
    @MainActor
    private func watchLock(_ found: ExtraScreenFinder.Found) -> Task<Void, Never> {
        Task { @MainActor [weak self, ssh] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let now = await ssh.report(found.machine, at: found.host) else { continue }
                if !now.locked { self?.machine?.locked = false; self?.onChange?(); return }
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
