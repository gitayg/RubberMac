import AppKit
import ScreenCaptureKit

// --selftest extrascreen-live <file with an access note, or - for the computer set up before> [seconds]: the real thing. Sets it up,
// makes it a screen for some seconds, checks where the screen is and that frames reach it, changes its rate, cuts the
// connection to see it come back with a helper app's windows where they were on it, stops the capture as the menu bar does
// to see it stay off, and turns it off. The settings and the keychain are left as they were; the other computer keeps
// RubberMAC's helper and key. Windows may move, as with any monitor plugged in and out.
extension ExtraScreen {
    @MainActor static func liveSelfTestReport(note: URL?, seconds: Double) async -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        let keys = ["extraScreenHub", "extraScreenDevice", "extraScreenMachine", "extraScreenRate", "extraScreenOn"]
        let before = keys.map { UserDefaults.standard.object(forKey: $0) }
        let token = ExtraScreenToken(service: "app.rubbermac.RubberMAC.selftest-live")
        defer {
            token.write("")
            for (key, value) in zip(keys, before) { UserDefaults.standard.set(value, forKey: key) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("extra-screen-live-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let memory = ExtraScreenWindows(file: folder.appendingPathComponent("windows.json"))
        memory.quiet = 2
        let screen = ExtraScreen(token: token, windows: memory), begun = Date()
        // Three windows of a helper copy of this app; it quits when told.
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.arguments = ["--selftest", "dockmenu-helper", folder.path]
        var helper: NSRunningApplication?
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
        await openHelper()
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

        if let note {
            screen.save(ExtraScreenAccess())
            check(screen.take(note: (try? String(contentsOf: note, encoding: .utf8)) ?? ""), "the file has an access note")
        } else { check(screen.machine != nil, "a computer was set up before") }
        let others = ExtraScreenDisplay.active()
        screen.connect()
        await wait(120) { isOn() || screen.isOff }
        check(isOn(), String(format: "it's on, %.1f s after Connect", Date().timeIntervalSince(begun)))
        if isOn(), let id = screen.display?.id, let machine = screen.machine {
            let frame = CGDisplayBounds(id), left = others.map { CGDisplayBounds($0).minX }.min() ?? 0
            check(frame.maxX == left && Int(frame.width) == machine.currentMode?.width, "a \(Int(frame.width)) × \(Int(frame.height)) screen left of the others: \(frame)")
            try? await Task.sleep(for: .seconds(seconds))
            let counts = screen.streamer?.counts ?? .init()
            check(counts.sent > 0, "frames reach \(machine.name): \(counts)")
            if let other = machine.rates.first(where: { $0.id != screen.rate(machine)?.id }), let wanted = screen.rate(machine) {
                for rate in [other, wanted] {
                    Settings.extraScreenRate = rate.id
                    screen.applyRate()
                    try? await Task.sleep(for: .seconds(3))
                    let now = await ExtraScreenFinder.find(machine, ssh: .shared)?.machine.current
                    check(now == rate.id && isOn() && screen.display?.id == id, "its rate changes to \(rate.title) with the picture still on: \(now ?? "none")")
                }
            }
            screen.disconnect()
            screen.connect()
            await wait(30) { isOn() || screen.isOff }
            check(isOn() && ExtraScreenDisplay.active().count == others.count + 1, "turned off and on at once, there's one screen, on")

            let one = CGRect(x: frame.minX + 160, y: frame.minY + 120, width: 420, height: 300), two = one.offsetBy(dx: 700, dy: 260)
            put(1, one)
            put(2, two)
            try? await Task.sleep(for: .seconds(2.5))
            let places = [place(1), place(2)]
            check(places.allSatisfy { $0.map(frame.contains) == true }, "two windows of a helper app are on it")
            screen.player?.terminate()
            await wait(5) { !isOn() }
            await wait(30) { isOn() || screen.isOff }
            await wait(3) { [place(1), place(2)] == places }
            check(isOn() && [place(1), place(2)] == places, "cut, it comes back by itself, and so do they")

            // macOS brings windows back after a cut by itself, but knows nothing of an app opened again since.
            for remembering in [false, true] {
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
            let now = await ExtraScreenFinder.find(machine, ssh: .shared)?.machine
            check(now?.current == screen.rate(machine)?.id, "at the refresh rate asked for: \(now?.current ?? "none")")
            screen.streamer?.onStop?(NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userStopped.rawValue))
            await wait(5) { screen.isOff }
            try? await Task.sleep(for: .seconds(3))
            check(screen.isOff && screen.display == nil && !Settings.extraScreenOn, "stopped from the menu bar, it stays off")
        }
        screen.disconnect()
        await wait(5) { ExtraScreenDisplay.active() == others }
        check(ExtraScreenDisplay.active() == others, "off, the Mac has the screens it had")
        return (lines + said + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
