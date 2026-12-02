import AppKit

// --selftest overlays: the layers RubberMAC lays over whole screens follow the screens. A screen that's gone, or answers
// DDC now, keeps no brightness layer; one still dimmed in software keeps its own, at its level, where it is now. The same
// for the pre-lock dimming and the warning banners. Made-up screens far off every real display, so nothing real is dimmed,
// no saved level is read or written, and the window server says what's on screen.
private final class MadeUpScreen: NSScreen {
    let number: CGDirectDisplayID
    private let made: NSRect

    init(_ number: CGDirectDisplayID, _ frame: NSRect) {
        self.number = number
        made = frame
        super.init()
    }

    override var frame: NSRect { made }
    override var visibleFrame: NSRect { made }
    override var localizedName: String { "Made-up \(number)" }
    override var deviceDescription: [NSDeviceDescriptionKey: Any] {
        [NSDeviceDescriptionKey("NSScreenNumber"): NSNumber(value: number)]
    }
}

extension ScreenOverlay {
    static func selfTestReport() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        func finish() -> String { (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n") }

        let real = NSScreen.screens.map(\.frame)
        let primaryHeight = real.first?.maxY ?? 0
        let everything = real.reduce(NSRect.null) { $0.union($1) }
        func spot(_ n: Int, _ width: CGFloat = 40, _ height: CGFloat = 30) -> NSRect {
            NSRect(x: everything.minX - 20000 + CGFloat(n) * 1000, y: everything.minY - 20000, width: width, height: height)
        }
        lines.append("note: real screens \(real.map { "\(Int($0.width))x\(Int($0.height))" }.joined(separator: ", "))")
        let spots = (0..<12).map { spot($0, 600, 200) }
        check(!spots.contains { s in real.contains { $0.intersects(s) } }, "every made-up screen is off every real display")
        guard failures == 0 else { return finish() }

        struct Listed { let alpha: Double; let bounds: CGRect }
        func listed(_ level: NSWindow.Level) -> [Listed] {
            (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { info in
                guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == getpid(),
                      (info[kCGWindowLayer as String] as? NSNumber)?.intValue == level.rawValue,
                      let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
                else { return nil }
                return Listed(alpha: (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? -1, bounds: bounds)
            }
        }
        // What the window server lists once the change has landed, or after a second and a half if it never does.
        func settle(_ level: NSWindow.Level, _ ok: ([Listed]) -> Bool) -> [Listed] {
            let deadline = Date().addingTimeInterval(1.5)
            while true {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let now = listed(level)
                if ok(now) || Date() > deadline { return now }
            }
        }
        func cg(_ r: NSRect) -> CGRect { CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height) }
        func same(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
        }
        // Exactly one layer per frame, covering it, at that alpha.
        func covering(_ frames: [NSRect], _ alpha: Double) -> ([Listed]) -> Bool {
            { now in now.count == frames.count && frames.allSatisfy { f in now.contains { same($0.bounds, cg(f)) && abs($0.alpha - alpha) < 0.0005 } } }
        }
        func describe(_ now: [Listed]) -> String {
            now.isEmpty ? "none listed" : now.map {
                String(format: "%.0f,%.0f %.0fx%.0f alpha %.3f", $0.bounds.minX, $0.bounds.minY, $0.bounds.width, $0.bounds.height, $0.alpha)
            }.joined(separator: "; ")
        }
        for level in [brightnessLevel, warningLevel, dimLevel] {
            check(listed(level).isEmpty, "nothing of this process at level \(level.rawValue) before the test")
        }

        // Brightness: what refresh does after a screen change, with made-up screens and DDC answers.
        let soft = Double(Brightness.darkness(forPercent: 99))
        let tv = MadeUpScreen(0x7EAD_0001, spot(0)), builtIn = MadeUpScreen(0x7EAD_0002, spot(1))
        let monitor = MadeUpScreen(0x7EAD_0003, spot(2))
        let brightness = Brightness()
        let saved: (CGDirectDisplayID) -> Int = { _ in 99 }
        let level = brightnessLevel
        brightness.update([tv, builtIn, monitor], hardware: [monitor.number: 50], saved: saved)
        var now = settle(level, covering([tv.frame, builtIn.frame], soft))
        check(covering([tv.frame, builtIn.frame], soft)(now) && brightness.displays.map(\.hardware) == [false, false, true],
              "two screens at 99% in software, one on DDC: a layer on each software one at alpha \(String(format: "%.3f", soft)), "
              + "none on the DDC one (\(describe(now)))")

        brightness.update([builtIn, monitor], hardware: [monitor.number: 50], saved: saved)
        now = settle(level, covering([builtIn.frame], soft))
        check(covering([builtIn.frame], soft)(now),
              "the TV unplugged: its layer is off the window server, the screen still dimmed keeps its own at its alpha (\(describe(now)))")

        let moved = MadeUpScreen(builtIn.number, spot(3, 60, 40))
        brightness.update([moved, monitor], hardware: [monitor.number: 50], saved: saved)
        now = settle(level, covering([moved.frame], soft))
        check(covering([moved.frame], soft)(now), "that screen moved and grew: its layer moved and grew with it (\(describe(now)))")

        brightness.update([moved, monitor], hardware: [moved.number: 70, monitor.number: 50], saved: saved)
        now = settle(level, covering([], soft))
        check(now.isEmpty, "that screen answers DDC now: no layer left on it (\(describe(now)))")

        let back = MadeUpScreen(0x7EAD_0004, spot(0))
        brightness.update([back, moved, monitor], hardware: [moved.number: 70, monitor.number: 50], saved: saved)
        now = settle(level, covering([back.frame], soft))
        check(covering([back.frame], soft)(now), "the TV back under a new display ID: one layer, on it (\(describe(now)))")

        brightness.update([back, moved, monitor], hardware: [moved.number: 70, monitor.number: 50], saved: { _ in 100 })
        now = settle(level, covering([], soft))
        check(now.isEmpty, "back to 100%: no layer (\(describe(now)))")

        // The pre-lock dimming, while it's showing.
        let dimmer = ScreenDimmer()
        let a = MadeUpScreen(0x7EAD_0011, spot(4)), b = MadeUpScreen(0x7EAD_0012, spot(5))
        var dimmed: [NSScreen] = [a, b]
        dimmer.screens = { dimmed }
        dimmer.dim(to: 0.996, over: 0)
        now = settle(dimLevel, covering([a.frame, b.frame], 0.004))
        check(covering([a.frame, b.frame], 0.004)(now), "dimming: a layer on each screen at alpha 0.004 (\(describe(now)))")
        let bMoved = MadeUpScreen(b.number, spot(6, 50, 35))
        dimmed = [bMoved]
        dimmer.screensChanged()
        now = settle(dimLevel, covering([bMoved.frame], 0.004))
        check(covering([bMoved.frame], 0.004)(now), "a screen gone and one moved while dimmed: one layer, where that screen is now (\(describe(now)))")
        let c = MadeUpScreen(0x7EAD_0013, spot(7))
        dimmed.append(c)
        dimmer.screensChanged()
        now = settle(dimLevel, covering([bMoved.frame, c.frame], 0.004))
        check(covering([bMoved.frame, c.frame], 0.004)(now), "a screen plugged in while dimmed is dimmed too (\(describe(now)))")
        dimmer.restore()
        now = settle(dimLevel, covering([], 0))
        check(now.isEmpty, "restored: no layer (\(describe(now)))")

        // The warning banners, while they're showing.
        let panel = WarningPanel()
        let p = MadeUpScreen(0x7EAD_0021, spots[8]), q = MadeUpScreen(0x7EAD_0022, spots[9])
        var warned: [NSScreen] = [p, q]
        panel.screens = { warned }
        func inside(_ frames: [NSRect]) -> ([Listed]) -> Bool {
            { now in now.count == frames.count && frames.allSatisfy { f in now.contains { cg(f).contains($0.bounds) } } }
        }
        panel.show(secondsLeft: 9)
        now = settle(warningLevel, inside([p.frame, q.frame]))
        check(inside([p.frame, q.frame])(now), "the warning: a banner on each screen (\(describe(now)))")
        warned = [q]
        panel.show(secondsLeft: 8)
        now = settle(warningLevel, inside([q.frame]))
        check(inside([q.frame])(now), "a screen gone while it shows: one banner, on the screen left (\(describe(now)))")
        panel.hide()
        now = settle(warningLevel, inside([]))
        check(now.isEmpty, "hidden: no banner (\(describe(now)))")

        brightness.update([], hardware: [:], saved: saved)
        for level in [brightnessLevel, warningLevel, dimLevel] {
            now = settle(level) { $0.isEmpty }
            check(now.isEmpty, "nothing of this process left at level \(level.rawValue) (\(describe(now)))")
        }
        return finish()
    }
}
