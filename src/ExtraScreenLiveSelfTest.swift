import AppKit
import ScreenCaptureKit

// --selftest extrascreen-live <file with an access note, or - for the computer set up before> [seconds]: the real thing. Sets it up,
// makes it a screen for some seconds, checks where the screen is and that frames reach it, changes its rate, cuts the
// connection to see it come back with a helper app's windows where they were on it, stops the capture as the menu bar does
// to see it stay off, and turns it off. A note whose hub is https://localhost:<port> is for an agent made up on this Mac,
// which is asked without TLS. The settings and the keychain are left as they were; the other computer keeps
// RubberMAC's helper and key. Windows may move, as with any monitor plugged in and out.
extension ExtraScreen {
    @MainActor static func liveSelfTestReport(note: URL?, seconds: Double) async -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        let scratch = Scratch("live")
        // The computer set up before, as a copy: its own settings and token stay as they are.
        if note == nil, let known = ExtraScreenStore().computers.first {
            scratch.store.computers = [known]
            scratch.tokens.of(known.device).write(ExtraScreenToken.shared.of(known.device).read(for: known.hub), for: known.hub)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("extra-screen-live-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let memory = ExtraScreenWindows(file: folder.appendingPathComponent("windows.json"))
        memory.quiet = 2
        let screens = ExtraScreens(store: scratch.store, tokens: scratch.tokens, windows: memory), begun = Date()
        defer { scratch.remove() }
        screens.hub = { access in
            var hub = ExtraScreenHub(access: access)
            guard let url = URL(string: access.hub), url.host == "localhost" else { return hub }
            hub.send = { request in
                var plain = request
                plain.url = URL(string: "http://127.0.0.1:\(url.port ?? 80)\(request.url?.path ?? "")")
                return try await URLSession.shared.data(for: plain)
            }
            return hub
        }
        if let note { check(screens.take(note: (try? String(contentsOf: note, encoding: .utf8)) ?? ""), "the file has an access note") }
        guard let screen = screens.all.first else { return (lines + ["FAIL no computer to try"]).joined(separator: "\n") }
        if note == nil { check(screen.machine != nil, "a computer was set up before") }
        // The rate its screen has now, by the way the picture goes.
        func rateThere(_ machine: ExtraScreenMachine) async -> String? {
            if screen.line is ExtraScreenLink { return try? await screen.hub(screen.access).screen(.status).current_mode }
            return await ExtraScreenFinder.find(machine, ssh: .shared)?.machine.current
        }
        // Three windows of a helper copy of this app; it quits when told.
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = ["--selftest", "dockmenu-helper", folder.path]
        var helper: NSRunningApplication?
        let seesWindows = AXIsProcessTrusted()
        func openHelper() async {
            helper = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
            await wait(10) { helper.map { AX.windows(of: $0.processIdentifier).count } == 3 }
        }
        func quitHelper() async {
            FileManager.default.createFile(atPath: folder.appendingPathComponent("quit").path, contents: nil)
            await wait(5) { helper?.isTerminated != false }
        }
        func wait(_ limit: Double, until done: () -> Bool) async {
            let end = Date().addingTimeInterval(limit)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        }
        if seesWindows { await openHelper() }
        defer {
            FileManager.default.createFile(atPath: folder.appendingPathComponent("quit").path, contents: nil)
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { try? FileManager.default.removeItem(at: folder) }
        }
        func place(_ index: Int) -> CGRect? {
            guard let helper else { return nil }
            return AX.windows(of: helper.processIdentifier).first { AX.string($0, kAXTitleAttribute) == "Dock menu test \(index)" }.flatMap(AX.frame)
        }
        func put(_ index: Int, _ frame: CGRect) {
            guard let helper else { return }
            AX.windows(of: helper.processIdentifier).first { AX.string($0, kAXTitleAttribute) == "Dock menu test \(index)" }.map { AX.setFrame($0, frame) }
        }
        var said: [String] = []
        screen.onChange = { said.append(String(format: "%5.1f s  \(screen.state)", Date().timeIntervalSince(begun))) }
        func isOn() -> Bool { if case .on = screen.state { true } else { false } }

        let others = ExtraScreenDisplay.active()
        screen.connect()
        await wait(120) { isOn() || screen.isOff }
        check(isOn(), String(format: "it's on, %.1f s after Connect, %@", Date().timeIntervalSince(begun), screen.line is ExtraScreenLink ? "shown by its agent" : "over SSH"))
        if isOn(), let id = screen.display?.id, let machine = screen.machine {
            let frame = CGDisplayBounds(id), left = others.map { CGDisplayBounds($0).minX }.min() ?? 0
            check(frame.maxX == left && CGDisplayCopyDisplayMode(id)?.pixelWidth == machine.currentMode?.width, "a \(Int(frame.width)) × \(Int(frame.height)) screen left of the others: \(frame)")
            try? await Task.sleep(for: .seconds(seconds))
            let counts = screen.streamer?.counts ?? .init()
            check(counts.sent > 0, "frames reach \(machine.name): \(counts)")
            if let other = machine.rates.first(where: { $0.id != screen.rate(machine)?.id }), let wanted = screen.rate(machine) {
                for rate in [other, wanted] {
                    screen.setRate(rate.id)
                    try? await Task.sleep(for: .seconds(3))
                    let now = await rateThere(machine)
                    check(now == rate.id && isOn() && screen.display?.id == id, "its rate changes to \(rate.title) with the picture still on: \(now ?? "none")")
                }
            }
            screen.disconnect()
            screen.connect()
            await wait(30) { isOn() || screen.isOff }
            check(isOn() && ExtraScreenDisplay.active().count == others.count + 1, "turned off and on at once, there's one screen, on")

            let one = CGRect(x: frame.minX + 160, y: frame.minY + 120, width: 420, height: 300), two = one.offsetBy(dx: 700, dy: 260)
            if seesWindows {
                put(1, one)
                put(2, two)
                try? await Task.sleep(for: .seconds(2.5))
            }
            let places = [place(1), place(2)]
            if seesWindows { check(places.allSatisfy { $0.map(frame.contains) == true }, "two windows of a helper app are on it") }
            screen.line?.stop()
            await wait(5) { !isOn() }
            await wait(30) { isOn() || screen.isOff }
            await wait(3) { [place(1), place(2)] == places }
            check(isOn() && [place(1), place(2)] == places, seesWindows ? "cut, it comes back by itself, and so do they" : "cut, it comes back by itself")

            // macOS brings windows back after a cut by itself, but knows nothing of an app opened again since.
            if !seesWindows { lines.append("--   windows going back to it: not checked, as that needs Accessibility") }
            for remembering in seesWindows ? [false, true] : [] {
                try? await Task.sleep(for: .seconds(2.5))
                screen.disconnect()
                await wait(8) { screen.display == nil && ExtraScreenDisplay.active() == others }
                if !remembering { memory.forget(machine.device) }
                await quitHelper()
                await openHelper()
                let opened = [place(1), place(2), place(3)]
                screen.connect()
                await wait(30) { isOn() || screen.isOff }
                await wait(2) { [place(1), place(2)] == places }
                let back = [place(1), place(2), place(3)]
                if remembering {
                    check(isOn() && back == places + [opened[2]] && back != opened, "with the app opened again meanwhile, they go back to it, and its third window stays: \(back)")
                } else {
                    check(isOn() && back == opened, "with nothing remembered, they stay where the app opened them: \(back)")
                    put(1, one)
                    put(2, two)
                }
            }
            let now = await rateThere(machine)
            check(now == screen.rate(machine)?.id, "at the refresh rate asked for: \(now ?? "none")")
            screen.streamer?.onStop?(NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userStopped.rawValue))
            await wait(5) { screen.isOff }
            try? await Task.sleep(for: .seconds(3))
            check(screen.isOff && screen.display == nil && !screen.computer.isOn, "stopped from the menu bar, it stays off")
        }
        screen.disconnect()
        await wait(5) { ExtraScreenDisplay.active() == others }
        check(ExtraScreenDisplay.active() == others, "off, the Mac has the screens it had")
        return (lines + said + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}

// --selftest extrascreens-live: two added screens at once, each going to an agent made up in this process, so no other
// computer is needed. They're put in different places, one is turned off and on under the other, and the Mac has the
// screens it had at the end. Takes about 20 seconds.
extension ExtraScreens {
    @MainActor static func liveSelfTestReport() async -> String {
        var lines: [String] = [], failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        func wait(_ limit: Double, until done: () -> Bool) async {
            let end = Date().addingTimeInterval(limit)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        }
        let scratch = ExtraScreen.Scratch("live-several"), had = ExtraScreenDisplay.active()
        defer { scratch.remove() }
        guard let first = await MadeUpAgent.start(), let second = await MadeUpAgent.start() else { return "FAIL no agent could be made up" }
        defer { first.stop(); second.stop() }
        let agents = ["hc-aaaaaaaa": first, "hc-bbbbbbbb": second], sizes = ["hc-aaaaaaaa": (1920, 1080), "hc-bbbbbbbb": (1280, 720)]
        agents.values.forEach { $0.answer = #"{"ok":true}"# }
        let screens = ExtraScreens(store: scratch.store, tokens: scratch.tokens, ssh: scratch.ssh)
        screens.hub = { access in
            var hub = ExtraScreenHub(access: access)
            hub.send = { request in
                let agent = agents[access.device]!, size = sizes[access.device]!, mode = "\(size.0)x\(size.1)@60.00"
                let answer: [String: Any] = ["ok": true, "name": access.device, "current_mode": mode, "addresses": [["address": "127.0.0.1", "wifi": false, "port": Int(agent.port)]],
                                             "modes": [["id": mode, "width": size.0, "height": size.1, "hertz": 60]], "fingerprint": agent.fingerprint,
                                             "ticket": String(repeating: "T1", count: 32), "ticket_expires": 4_000_000_000]
                return (try JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return hub
        }
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in screens.screensChanged() }
        defer { NotificationCenter.default.removeObserver(observer) }
        for device in agents.keys.sorted() { screens.take(note: "HAIVE_HUB=https://hub.example.com mcp_\(device.dropFirst(3))0000 relay://\(device)") }
        func isOn(_ screen: ExtraScreen) -> Bool { if case .on = screen.state { true } else { false } }
        let one = screens.all[0], two = screens.all[1]
        one.connect()
        two.connect()
        await wait(20) { isOn(one) && isOn(two) }
        check(isOn(one) && isOn(two) && ExtraScreenDisplay.active().count == had.count + 2, "two computers' screens are on at once: \(one.state), \(two.state)")
        func frames() -> [CGRect] { [one, two].compactMap { $0.display.map { CGDisplayBounds($0.id) } } }
        guard frames().count == 2 else { return (lines + ["FAIL: \(failures) failed"]).joined(separator: "\n") }
        try? await Task.sleep(for: .seconds(3.5))
        check(first.received.count > 10_000 && second.received.count > 10_000 && (one.streamer?.counts.sent ?? 0) > 0 && (two.streamer?.counts.sent ?? 0) > 0,
              "each gets its own picture: \(first.received.count / 1000) and \(second.received.count / 1000) kB")
        let main = CGDisplayBounds(CGMainDisplayID())
        screens.put(one.device, at: CGPoint(x: main.minX + 100, y: main.minY - 1080))
        await wait(2) { frames()[0].origin == CGPoint(x: main.minX + 100, y: main.minY - 1080) }
        check(frames()[0] == CGRect(x: main.minX + 100, y: main.minY - 1080, width: 1920, height: 1080), "one is put above the main screen: \(frames()[0])")
        screens.put(two.device, .above, of: one.device)
        await wait(2) { frames()[1].maxY == frames()[0].minY }
        check(frames()[1] == CGRect(x: frames()[0].minX, y: frames()[0].minY - 720, width: 1280, height: 720), "and the other on top of that one: \(frames()[1])")
        try? await Task.sleep(for: .seconds(1))
        check(isOn(one) && isOn(two), "with both pictures still on")

        // As when someone drags it in System Settings.
        try? await Task.sleep(for: .seconds(2.5))
        let spot = CGPoint(x: frames()[0].minX + 300, y: frames()[0].minY - 720)
        ExtraScreenDisplay.place([two.display!.id: spot])
        await wait(3) { two.computer.lastPlace?.point == spot }
        check(two.computer.lastPlace?.point == spot && frames()[1].origin == spot, "moved in System Settings, it's remembered there: \(two.computer.lastPlace.map { "\($0.point)" } ?? "nowhere")")

        // The lower one goes, so the upper one has nothing to stand on; then it's back under it.
        let lower = frames()[0]
        one.disconnect()
        await wait(5) { one.display == nil && ExtraScreenDisplay.active().count == had.count + 1 }
        await wait(2) { two.display.map { ExtraScreenArrangement.fits(CGDisplayBounds($0.id), among: had.map(CGDisplayBounds)) } == true }
        check(isOn(two) && two.display.map { ExtraScreenArrangement.fits(CGDisplayBounds($0.id), among: had.map(CGDisplayBounds)) } == true, "with that one turned off, the other moves to a screen that's there")
        one.connect()
        await wait(20) { isOn(one) }
        await wait(2) { frames().first == lower && frames().last?.origin == spot }
        check(frames().first == lower && frames().last?.origin == spot, "turned on again, both are back where they were put: \(frames())")
        one.disconnect()
        two.disconnect()
        await wait(6) { ExtraScreenDisplay.active() == had }
        check(ExtraScreenDisplay.active() == had, "off, the Mac has the screens it had")
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
