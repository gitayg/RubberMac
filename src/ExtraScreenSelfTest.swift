import AppKit
import ScreenCaptureKit

// --selftest extrascreen: reading an access note, what goes to the IT-AI hub and what its answers mean, setting up the
// other computer with a made-up hub, where it's looked for and in what order, how SSH is called, and the page in each
// state; also runs the set-up script in a made-up home folder. Reaches no network, adds no screen and leaves every stored setting as it was.
extension ExtraScreen {
    static let sampleNote = """
        You have access to "pat-desk" through IT-AI (read/write, no approvals), until 2030-01-01 00:00 UTC.
        claude mcp add itai -e HAIVE_HUB=https://hub.example.com/ -e HIVE_MCP_TOKEN=mcp_0123456789abcdef -- npx it-ai
        curl -s -X POST "https://hub.example.com/m/exec?mtok=mcp_0123456789abcdef" -d '{"target":"relay://hc-1a2b3c4d","cmd":"whoami"}'
        """

    static func selfTestReport() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        NSApp.setActivationPolicy(.accessory)
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let stored = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?

        accessChecks(check)
        hubChecks(check)
        waitFor { await setupChecks(check) }
        networkChecks(check)
        windowChecks(check)
        pageChecks(check)
        savingChecks(check)
        waitFor { await changeChecks(check) }
        scriptChecks(check)
        sizeChecks(check)

        let after = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
        check((stored ?? [:]).isEqual(after ?? [:]), "no stored setting changed")
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }

    private typealias Check = (Bool, String) -> Void

    private static func waitFor(_ work: @escaping @MainActor () async -> Void) {
        var done = false
        Task { @MainActor in await work(); done = true }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    private static let access = ExtraScreenAccess(hub: "https://hub.example.com", device: "hc-1a2b3c4d", token: "mcp_0123456789abcdef")
    private static let machine = ExtraScreenMachine(
        device: "hc-1a2b3c4d", name: "pat-desk", user: "pat", hostKey: "ssh-ed25519 AAAAC3Nz+/=", helper: ExtraScreenRemote.helperHash,
        addresses: [.init(address: "192.168.1.20", wifi: true), .init(address: "10.0.0.2", wifi: false), .init(address: "169.254.8.8", wifi: false),
                    .init(address: "fe80::1:2", wifi: false), .init(address: "-oProxyCommand=id", wifi: false)],
        modes: [.init(id: "1920x1080@60.000", width: 1920, height: 1080, hertz: 60), .init(id: "1920x1080@74.949", width: 1920, height: 1080, hertz: 74.949),
                .init(id: "1280x720@120.000", width: 1280, height: 720, hertz: 120)],
        current: "1920x1080@60.000")

    private static func accessChecks(_ check: Check) {
        var note = ExtraScreenAccess.parse(sampleNote)
        check(note.name == "pat-desk", "a note names its computer")
        note.name = nil
        check(note == access, "and has the hub, the HC address and the token: \(note.hub) \(note.device)")
        check(ExtraScreenAccess.parse("relay://hc-1a2b3c4d").device == "hc-1a2b3c4d" && ExtraScreenAccess.deviceID(" hc-1a2b3c4d ") == "hc-1a2b3c4d",
              "an HC address is taken with or without relay://")
        check(ExtraScreenAccess.parse("shopping list: milk") == ExtraScreenAccess(), "other text has nothing")
        check(ExtraScreenAccess.hubURL("hub.example.com/")?.absoluteString == "https://hub.example.com", "a hub without https:// gets it")
        check(["http://hub.example.com", "", "ftp://x", "https://a:b@hub.example.com"].allSatisfy { ExtraScreenAccess.hubURL($0) == nil },
              "the token is never sent without https, or to an address with a name and password in it")
        check(access.isComplete && !ExtraScreenAccess(hub: access.hub, device: "", token: access.token).isComplete, "all three are needed")
    }

    private static func hubChecks(_ check: Check) {
        let request = try? ExtraScreenHub(access: access).request("true")
        check(request?.url?.absoluteString == "https://hub.example.com/m/exec", "commands go to the hub's exec")
        check(request?.value(forHTTPHeaderField: "Authorization") == "Bearer \(access.token)" && request?.url?.absoluteString.contains("mcp_") == false,
              "with the token in a header, not in the address")
        func outcome(_ text: String, _ status: Int) -> Swift.Result<String, ExtraScreenError> {
            Swift.Result { try ExtraScreenHub.output(Data(text.utf8), status: status) }.mapError { $0 as? ExtraScreenError ?? .init(message: "?") }
        }
        func fails(_ text: String, _ status: Int, _ words: String, final: Bool) -> Bool {
            if case .failure(let error) = outcome(text, status) { error.message.contains(words) && error.isFinal == final } else { false }
        }
        check(outcome(#"{"ok":true,"stdout":"hi"}"#, 200) == .success("hi"), "an answer is the command's output")
        check(fails(#"{"ok":false,"error":"no"}"#, 403, "refused the token", final: true) && fails("", 401, "refused the token", final: true),
              "a refused token says so")
        check(fails(#"{"ok":false,"pending_approval":true,"approval_id":"a"}"#, 202, "read-only", final: true), "a read-only token says so")
        check(fails("<html>", 502, "can't read", final: false), "a broken answer can be tried again")
    }

    @MainActor private static func setupChecks(_ check: Check) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("extra-screen-selftest-\(getpid())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let ssh = ExtraScreenSSH(folder: folder)
        guard let key = try? await ssh.publicKey(), key.hasPrefix("ssh-ed25519 ") else { return check(false, "RubberMAC makes itself a key") }
        let again = try? await ssh.publicKey()
        let mode = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("key").path))?[.posixPermissions] as? Int
        check(again == key && mode == 0o600, "RubberMAC makes itself one key, that only you can read")

        let all = "OS ubuntu\nAPT\nHAVE openssh-server\nHAVE mpv\nHAVE python3\nDESKTOP\n"
        let ready = all + "HELPER \(ExtraScreenRemote.helperHash)\nKEY \(ExtraScreenSetup.blob(key))\n"
        let report = #"RUBBERMAC {"name":"pat-desk","user":"pat","hostKey":"ssh-ed25519 AAAA","helper":"h","addresses":[{"address":"10.0.0.2","wifi":false}],"modes":[],"current":null,"locked":true}"#
        // Runs a set-up against a made-up hub; gives what came of it, how many commands it took and whether it asked.
        func run(_ look: String, setUp: String = "READY", install: [String] = [], allow: Bool = true, report: String = report) async
            -> (machine: ExtraScreenMachine?, error: String?, sent: [String], asked: [String]?) {
            var sent: [String] = [], asked: [String]?, states = install
            var hub = ExtraScreenHub(access: access)
            hub.send = { request in
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
                let command = body?["cmd"] ?? ""
                sent.append(command)
                let output = switch command {
                case ExtraScreenRemote.look: look
                case ExtraScreenRemote.report: report
                case ExtraScreenRemote.installState: states.isEmpty ? "" : states.removeFirst()
                default: setUp
                }
                let data = try JSONSerialization.data(withJSONObject: ["ok": true, "stdout": output])
                return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let setup = ExtraScreenSetup(hub: hub, ssh: ssh, mayInstall: { asked = $0; return allow }, progress: { _ in }, pause: .milliseconds(1))
            do { return (try await setup.run(), nil, sent, asked) } catch {
                return (nil, (error as? ExtraScreenError)?.message ?? "\(type(of: error))", sent, asked)
            }
        }

        var got = await run(ready)
        check(got.machine?.name == "pat-desk" && got.machine?.locked == true && got.sent.count == 2 && got.asked == nil,
              "a computer that's ready is only looked at, twice, and nothing is asked")
        let trusted = try? String(contentsOf: folder.appendingPathComponent("known_hosts"), encoding: .utf8)
        check(trusted == "\(ExtraScreenSSH.alias) ssh-ed25519 AAAA\n", "and only the key its agent reported is trusted")
        got = await run(all)
        check(got.machine != nil && got.sent.count == 3 && got.asked == nil && got.sent[1].contains("restrict,command=") && !got.sent[1].contains("sudo"),
              "with the software there, the helper and a restricted key go in without asking or sudo")
        let bare = "OS ubuntu\nAPT\nHAVE python3\nDESKTOP\n"
        got = await run(bare, setUp: "INSTALLING", install: ["Get:1", "", "Setting up\nDONE 0"])
        check(got.machine != nil && got.asked == ["openssh-server", "mpv"] && got.sent[1].contains("PasswordAuthentication no"),
              "missing software is asked about, then waited for, and new SSH takes keys only")
        got = await run(all.replacingOccurrences(of: "HAVE mpv\n", with: ""), setUp: "INSTALLING", install: ["DONE 0"])
        check(got.asked == ["mpv"] && !got.sent[1].contains("sshd_config") && !got.sent[1].contains("systemctl"),
              "SSH that was already on keeps its settings, and isn't touched")
        got = await run(bare, allow: false)
        check(got.machine == nil && got.sent.count == 1, "declined, nothing is changed there")
        got = await run(bare, setUp: "NOSUDO")
        check(got.error?.contains("sudo sh ~/.rubbermac/install.sh") == true && got.sent[1].contains("PasswordAuthentication no"),
              "without rights to install, it says what to run, which lets only keys in too")
        got = await run(bare, setUp: "INSTALLING", install: ["E: no network\nDONE 100"])
        check(got.error?.contains("no network") == true, "a failed installation says why")
        got = await run("")
        check(got.error?.contains("Ubuntu and Debian") == true && got.sent.count == 1, "another system is left alone")
        got = await run(all.replacingOccurrences(of: "DESKTOP\n", with: ""))
        check(got.error?.contains("Sign in on it") == true, "an agent with no desktop says so")
        got = await run(ready, report: report.replacingOccurrences(of: #""user":"pat""#, with: #""user":"-oProxyCommand=id""#))
        check(got.machine == nil, "a user name that isn't one is refused")
    }

    private static func networkChecks(_ check: Check) {
        let hosts = ExtraScreenFinder.candidates(machine, links: ["en0", "en7"])
        check(hosts.map(\.host) == ["10.0.0.2", "fe80::1:2%en0", "fe80::1:2%en7", "192.168.1.20", "pat-desk.local"],
              "the cable first, its permanent address on each port, then Wi-Fi, then its name: \(hosts.map(\.host))")
        var odd = machine
        odd.name = "-oProxyCommand=id"
        check(ExtraScreenFinder.candidates(odd, links: []).map(\.host) == ["10.0.0.2", "192.168.1.20"], "a name or address that isn't one is never used")
        let arguments = ExtraScreenSSH(folder: URL(fileURLWithPath: "/tmp/a b")).arguments(user: "pat", host: "10.0.0.2", command: "report")
        check(arguments.suffix(3) == ["--", "10.0.0.2", "report"] && arguments.contains("StrictHostKeyChecking=yes")
              && arguments.contains("UserKnownHostsFile=\"/tmp/a b/known_hosts\""), "SSH takes only the known key, from a folder with a space too")
        check(machine.rates.map(\.title) == ["60 Hz", "75 Hz"], "the rates are those at the size in use")
        let screens = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: -200, width: 2560, height: 1440)]
        check(ExtraScreenDisplay.origin(.left, width: 1920, others: screens) == CGPoint(x: -1920, y: 0)
              && ExtraScreenDisplay.origin(.right, width: 1920, others: screens) == CGPoint(x: 4072, y: -200), "it goes at either end of the screens")
        check(ExtraScreenDisplay.serial("hc-1") == ExtraScreenDisplay.serial("hc-1") && ExtraScreenDisplay.serial("hc-1") != ExtraScreenDisplay.serial("hc-2"),
              "a computer is the same screen each time, and another computer another")
        check(ExtraScreenDisplay.isAvailable, "this macOS can add a screen")
        func stop(_ code: SCStreamError.Code) -> Error { NSError(domain: SCStreamErrorDomain, code: code.rawValue) }
        check(ExtraScreenStreamer.isByHand(stop(.userStopped)) && !ExtraScreenStreamer.isByHand(stop(.internalError)), "stopping it from the menu bar isn't a lost connection")
    }

    private static func windowChecks(_ check: Check) {
        typealias W = ExtraScreenWindows
        func window(_ app: String, _ title: String, _ index: Int, _ frame: CGRect, pid: Int32 = 1, id: UInt32? = nil, minimized: Bool = false) -> W.Live {
            W.Live(window: LayoutWindow(bundleID: app, appName: app, title: title, index: index, frame: frame, minimized: minimized), pid: pid, id: id)
        }
        func at(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 800, height: 600) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("extra-screen-windows-\(getpid()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080), right = CGRect(x: 3000, y: 100, width: 1920, height: 1080)
        var clock = Date(), screens: [CGDirectDisplayID] = [1, 9], open: [W.Live] = [], moved: [String: CGRect] = [:]
        func memory() -> W {
            let made = W(file: file)
            made.now = { clock }
            made.displays = { screens }
            made.live = { open }
            made.move = { moved[$0.window.title] = $1 }
            return made
        }
        var windows = memory()
        func back(_ device: String, _ screen: CGRect) -> Int { windows.connected(device); return windows.putBack(screen: screen) }
        open = [window("web", "News", 0, at(-1800, 100), id: 11), window("web", "Mail", 1, at(100, 100), id: 12),
                window("notes", "List", 0, at(-900, 300), pid: 2, id: 21), window("chat", "Pat", 0, at(200, 200), pid: 3, id: 31)]
        check(!windows.save("dell", screen: left), "right after the screens change nothing is saved, as macOS is moving windows")
        clock += 20
        check(windows.save("dell", screen: left) && windows.entries("dell").filter(\.wasOn).map(\.window.title) == ["News", "List"],
              "then the windows on it are")

        // Gone and back, on the other side, with macOS having moved its windows and the browser on another page.
        windows = memory()
        windows.screensChanged()
        open = [window("web", "Mail", 0, at(100, 100), id: 12), window("web", "Weather", 1, at(50, 50), id: 11),
                window("notes", "List", 0, at(60, 60), pid: 2, id: 21), window("chat", "Pat", 0, at(200, 200), pid: 3, id: 31)]
        check(back("dell", right) == 2 && moved == ["Weather": at(3120, 200), "List": at(4020, 400)],
              "after a restart of RubberMAC they go back to it, where they were on it, though it's elsewhere and a title changed: \(moved)")
        moved = [:]
        check(back("office", right) == 0, "another computer's screen has its own")
        open.removeAll { $0.id == 11 }
        open.append(window("web", "News", 2, at(70, 70), id: 13))
        check(back("dell", right) == 1 && moved["News"] == nil, "a window closed since isn't replaced by a new one of its app, even with the same title")
        moved = [:]
        open = [window("web", "Mail", 0, at(100, 100), pid: 7, id: 71), window("web", "News", 1, at(50, 50), pid: 7, id: 72),
                window("notes", "List", 0, at(60, 60), pid: 2, id: 21, minimized: true)]
        check(back("dell", left) == 1 && moved == ["News": at(-1800, 100)],
              "an app opened again since goes by title, and a minimized window stays minimized: \(moved)")
        moved = [:]
        open = [window("web", "Sport", 0, at(100, 100), pid: 8, id: 81), window("web", "Maps", 1, at(50, 50), pid: 8, id: 82),
                window("notes", "Diary", 0, at(60, 60), pid: 9, id: 91)]
        check(back("dell", left) == 1 && moved == ["Diary": at(-900, 300)],
              "with new titles only an app's one window is sure enough to move: \(moved)")

        // The Mac restarted: the screen is back before the apps are.
        moved = [:]
        open = [window("chat", "Pat", 0, at(200, 200), pid: 53, id: 531)]
        check(back("dell", left) == 0 && windows.wants("notes") && windows.wants("web") && !windows.wants("chat"),
              "before its apps are open, it waits for those that had windows on it")
        clock += 60
        check(windows.save("dell", screen: left) && windows.entries("dell").filter(\.wasOn).count == 2, "and saving meanwhile doesn't forget them")
        open.append(window("notes", "List", 0, at(60, 60), pid: 52, id: 521))
        check(windows.putBack(screen: left) == 1 && moved == ["List": at(-900, 300)] && !windows.wants("notes"), "each goes to it once it's open")
        check(windows.putBack(screen: left) == 0, "and only once, so it can be moved off again")

        clock += 60
        screens = [1, 2, 9]
        open = [window("chat", "Pat", 0, at(-1000, 200), pid: 3, id: 31)]
        check(!windows.save("dell", screen: left) && windows.entries("dell").filter(\.wasOn).count == 2, "windows macOS pushes onto it when a monitor goes aren't taken for its own")
        clock += 20
        open = []
        check(!windows.save("dell", screen: left) && windows.entries("dell").filter(\.wasOn).count == 2, "with the Mac locked, what was saved stays")
        open = [window("chat", "Pat", 0, at(200, 200), pid: 53, id: 531), window("notes", "List", 0, at(60, 60), pid: 52, id: 521),
                window("web", "News", 0, at(60, 60), pid: 51, id: 511)]
        check(windows.save("dell", screen: left) && back("dell", left) == 0, "with nothing left on it, nothing goes to it")
        check(W.fit(at(1500, 900), in: CGRect(x: 0, y: 0, width: 1280, height: 720)) == at(480, 120), "on a smaller screen a window still fits on it")
        windows.forget("dell")
        check(memory().entries("dell").isEmpty, "a forgotten computer's windows are too")
    }

    private static func pageChecks(_ check: Check) {
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        func page(_ extra: ExtraScreenFacts) -> SettingsPage? {
            var facts = SettingsFacts()
            facts.extra = extra
            return delegate.settingsPages(facts).first { $0.id == AppDelegate.extraScreenPageID }
        }
        func top(_ extra: ExtraScreenFacts) -> (label: String, enabled: Bool, note: String) {
            guard let row = page(extra)?.rows.first, case .button(let label, let enabled) = row.control else { return ("", false, "") }
            return (label, enabled, row.note ?? "")
        }
        check(top(.init()).label == "Connect" && !top(.init()).enabled, "with nothing filled in, Connect waits")
        var extra = ExtraScreenFacts(hub: access.hub, device: access.device, hasToken: true)
        check(top(extra).enabled, "with all three, it can be pressed")
        check(page(extra)?.rows.contains { if case .textField("", "Saved in your keychain") = $0.control { true } else { false } } == true,
              "a saved token isn't shown")
        extra.state = .working("Looking…")
        check(top(extra) == ("Cancel", true, "Looking…"), "while connecting it says what it's doing, and can be cancelled")
        extra.state = .failed("Why")
        check(top(extra) == ("Connect", true, "Why"), "a failure says why and can be tried again")
        extra.state = .on(.cable)
        extra.machine = machine
        extra.rate = "1920x1080@74.949"
        check(top(extra) == ("Turn Off", true, "On, over the cable"), "on, it says how")
        let titles = page(extra)?.rows.map(\.title) ?? []
        check(titles.contains("Refresh Rate") && titles.contains("Forget This Computer") && !titles.contains { $0.contains("locked") },
              "and offers its refresh rates and Forget")
        extra.machine?.locked = true
        check(page(extra)?.rows.contains { $0.title.contains("sign in on it") } == true, "a locked computer says to sign in on it")
        let unanswered = (page(extra)?.rows ?? []).filter { row in row.action.map { (row.target as? NSObject)?.responds(to: $0) != true } ?? false }
        check(unanswered.isEmpty, "every control reaches its action")
    }

    // With a keychain item of its own, and the settings put back.
    private static func savingChecks(_ check: Check) {
        let keys = ["extraScreenHub", "extraScreenDevice", "extraScreenMachine", "extraScreenRate", "extraScreenOn"]
        let before = keys.map { UserDefaults.standard.object(forKey: $0) }
        let token = ExtraScreenToken(service: "app.rubbermac.RubberMAC.selftest-\(getpid())")
        defer {
            token.write("")
            for (key, value) in zip(keys, before) { UserDefaults.standard.set(value, forKey: key) }
        }
        let screen = ExtraScreen(token: token)
        screen.save(ExtraScreenAccess())
        check(!screen.take(note: "milk, eggs"), "a clipboard with no note changes nothing")
        check(screen.take(note: sampleNote) && screen.access.isComplete, "a note fills in all three")
        check(token.read(for: screen.access.hub) == access.token, "the token is in the keychain")
        let settings = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("extraScreen") }
        check(!"\(settings)".contains("mcp_"), "and not in the settings file")
        screen.take(note: "relay://hc-1a2b3c4d")
        check(screen.access.token == access.token, "a note for the same hub with no token in it keeps the one there")
        screen.take(note: "https://other.example.com/m/exec")
        check(screen.access.hub == "https://other.example.com" && screen.access.token.isEmpty && token.read(for: screen.access.hub).isEmpty,
              "with another hub the token goes, so it's never sent to a hub it isn't for")
        screen.take(note: sampleNote)
        check(screen.access == access, "a note with its own hub and token fills in both")
        Settings.extraScreenHub = "https://other.example.com"
        check(ExtraScreen(token: token).access.token.isEmpty, "with another hub put in the settings file, it isn't sent there")
        Settings.extraScreenHub = access.hub
        check(ExtraScreen(token: token).access == access, "and with its own it's there")
        screen.save(ExtraScreenAccess())
        check(token.read(for: screen.access.hub).isEmpty, "forgotten, it leaves the keychain")
    }

    // Another computer filled in while the first is still being set up.
    @MainActor private static func changeChecks(_ check: Check) async {
        let keys = ["extraScreenHub", "extraScreenDevice", "extraScreenMachine", "extraScreenRate", "extraScreenOn"]
        let before = keys.map { UserDefaults.standard.object(forKey: $0) }
        let token = ExtraScreenToken(service: "app.rubbermac.RubberMAC.selftest-\(getpid())")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("extra-screen-selftest-change-\(getpid())")
        defer {
            token.write("")
            for (key, value) in zip(keys, before) { UserDefaults.standard.set(value, forKey: key) }
            try? FileManager.default.removeItem(at: folder)
        }
        let ssh = ExtraScreenSSH(folder: folder)
        guard let key = try? await ssh.publicKey() else { return check(false, "RubberMAC makes itself a key") }
        let look = "OS ubuntu\nAPT\nHAVE openssh-server\nHAVE mpv\nHAVE python3\nDESKTOP\nHELPER \(ExtraScreenRemote.helperHash)\nKEY \(ExtraScreenSetup.blob(key))\n"
        let report = #"RUBBERMAC {"name":"pat-desk","user":"pat","hostKey":"ssh-ed25519 AAAA","helper":"h","addresses":[],"modes":[],"current":null,"locked":false}"#
        func setUp(_ meanwhile: @escaping @MainActor (ExtraScreen) -> Void) async -> (screen: ExtraScreen, wentOn: Bool, wasWorking: Bool) {
            let screen = ExtraScreen(ssh: ssh, token: token)
            screen.save(access, tokenGiven: true)
            Settings.extraScreenOn = true
            var wasWorking = false
            screen.hub = { access in
                var hub = ExtraScreenHub(access: access)
                hub.send = { request in
                    let isReport = (try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])?["cmd"] == ExtraScreenRemote.report
                    if isReport { await MainActor.run { wasWorking = !screen.isOff; meanwhile(screen) } }
                    let data = try JSONSerialization.data(withJSONObject: ["ok": true, "stdout": isReport ? report : look])
                    return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return hub
            }
            return (screen, (try? await screen.setUp(asked: false)) != nil, wasWorking)
        }
        var got = await setUp { _ in }
        check(got.wentOn && got.screen.machine?.device == "hc-1a2b3c4d", "left alone, the computer that was filled in is kept")
        got = await setUp { $0.take(note: "relay://hc-9f8e7d6c") }
        check(got.wasWorking && !got.wentOn && got.screen.isOff && !Settings.extraScreenOn, "with another one filled in meanwhile, connecting stops")
        check(got.screen.machine == nil && Settings.extraScreenMachine == nil && got.screen.access.device == "hc-9f8e7d6c",
              "and the first is never kept as the second, so the picture can't go to it")
        Settings.extraScreenMachine = machine
        check(ExtraScreen(ssh: ssh, token: token).machine == nil, "nor taken for it when RubberMAC opens")
        Settings.extraScreenDevice = machine.device
        check(ExtraScreen(ssh: ssh, token: token).machine == machine, "while the one filled in is")
    }

    // Runs what's sent to the other computer here, in a made-up home folder.
    private static func scriptChecks(_ check: Check) {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("extra-screen-selftest-home-\(getpid())")
        defer { try? files.removeItem(at: home) }
        let keys = home.appendingPathComponent(".ssh/authorized_keys"), broken = home.appendingPathComponent("broken")
        try? files.createDirectory(at: keys.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? files.createDirectory(at: broken, withIntermediateDirectories: true)
        files.createFile(atPath: broken.appendingPathComponent("grep").path, contents: Data("#!/bin/sh\nexit 2\n".utf8), attributes: [.posixPermissions: 0o755])
        func run(_ script: String, path: String = "/usr/bin:/bin") -> String {
            let shell = Process(), output = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", script]
            shell.environment = ["HOME": home.path, "PATH": path]
            shell.standardOutput = output
            shell.standardError = FileHandle.nullDevice
            guard (try? shell.run()) != nil else { return "" }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            shell.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        func lines() -> [String] { ((try? String(contentsOf: keys, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

        let others = ["ssh-ed25519 AAAAother someone@laptop", "ssh-rsa AAAAthird backup"], key = "ssh-ed25519 AAAAmine rubbermac"
        try? others.joined(separator: "\n").write(to: keys, atomically: true, encoding: .utf8)
        let setUp = ExtraScreenRemote.setUp(publicKey: key, missing: []), remove = ExtraScreenRemote.remove(publicKey: key)
        let first = run(setUp), second = run(setUp), after = lines()
        let mode = (try? files.attributesOfItem(atPath: keys.path))?[.posixPermissions] as? Int
        check(first.contains("READY") && second.contains("READY") && after.count == 3 && Array(after.prefix(2)) == others
              && after[2].hasPrefix("restrict,command=") && after[2].contains("AAAAmine") && mode == 0o600,
              "set up twice, its key is there once and everyone else's stays")
        let failed = run(setUp, path: "\(broken.path):/usr/bin:/bin"), failedRemove = run(remove, path: "\(broken.path):/usr/bin:/bin")
        check(!failed.contains("READY") && !failedRemove.contains("REMOVED") && lines() == after,
              "if the keys there can't be read, they stay as they were and it doesn't say it's done")
        check(run(remove).contains("REMOVED") && lines() == others && !files.fileExists(atPath: home.appendingPathComponent(".rubbermac").path),
              "removed, only its own key goes")
        check((try? files.contentsOfDirectory(atPath: keys.deletingLastPathComponent().path)) == ["authorized_keys"], "and nothing is left beside them")
        check(!ExtraScreenRemote.setUp(publicKey: key, missing: ["mpv"]).contains("/tmp") && !ExtraScreenRemote.installState.contains("/tmp"),
              "the installation is recorded in its own folder, not one everyone there can write to")
    }

    private static func sizeChecks(_ check: Check) {
        var odd = machine
        odd.modes += [.init(id: "-1x1080@60", width: -1, height: 1080, hertz: 60), .init(id: "9999999999x1080@60", width: 9_999_999_999, height: 1080, hertz: 60),
                      .init(id: "1920x1080@0", width: 1920, height: 1080, hertz: 0), .init(id: "1920x1080@60; id", width: 1920, height: 1080, hertz: 60)]
        check(odd.checked == machine, "sizes and rates no screen has are left out")
        let data = try? JSONEncoder().encode(odd)
        let before = UserDefaults.standard.object(forKey: "extraScreenMachine")
        UserDefaults.standard.set(data, forKey: "extraScreenMachine")
        let read = Settings.extraScreenMachine
        UserDefaults.standard.set(before, forKey: "extraScreenMachine")
        check(read == machine, "also when they were stored")
        check([(-1, 1080), (9_999_999_999, 1080), (1920, 0)].allSatisfy { (try? ExtraScreenDisplay(name: "x", device: "hc-1", width: $0.0, height: $0.1)) == nil },
              "and no screen is made with one")
    }
}
