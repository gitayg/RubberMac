import AppKit

// --selftest dockdim: the Dock dimmer on made-up Docks, apps and windows: who's dimmed and who never is, where the veil
// sits in an item on a Dock at the bottom, left and right (never on the running dot), when there's no veil at all
// (the Dock hidden past its edge, the pointer over a magnifying Dock), the band that brings a hidden Dock up, the
// window's kind, the switch on the Desktops page, and that turning it off takes the veils away. Reads nothing real but
// the Dock's level; shows nothing.
extension DockDimmer {
    static func selfTestReport() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        typealias M = DockDimModel
        func item(_ path: String?, _ x: CGFloat, running: Bool = true, app: Bool = true) -> M.Item {
            M.Item(isApp: app, path: path, frame: CGRect(x: x, y: 1353, width: 66, height: 82), isRunning: running)
        }
        let me: pid_t = 99
        let items = [
            item("/System/Library/CoreServices/Finder.app", 0),
            item("/Applications/Google Chrome.app", 66),
            item("/Applications/ChatGPT.app", 132),
            item("/System/Applications/Music.app", 198),
            item("/System/Applications/Apps.app", 264, running: false),
            item("/Applications/Claude.app", 330),
            item("/Applications/Two Copies.app", 396),
            item("/System/Applications/Utilities/Terminal.app", 462),
            item("/Applications/Safari.app", 528),
            item("/Applications/Both.app", 594),
            item("/Applications/Unplaced.app", 660),
            item("/Applications/RubberMAC.app", 726),
            item(nil, 792, app: false),
            item("/Applications/Not Listed.app", 858),
            item("/Applications/Hidden.app", 924),
        ]
        let apps = [
            M.App(pid: 1, path: "/System/Library/CoreServices/Finder.app", bundleID: "com.apple.finder"),
            M.App(pid: 2, path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome"),
            M.App(pid: 3, path: "/Applications/ChatGPT.app", bundleID: "com.openai.chat"),
            M.App(pid: 4, path: "/System/Applications/Music.app", bundleID: "com.apple.Music"),
            M.App(pid: 5, path: "/Applications/Claude.app", bundleID: "com.anthropic.claudefordesktop"),
            M.App(pid: 6, path: "/Applications/Claude.app", bundleID: "com.anthropic.claudefordesktop"),
            M.App(pid: 7, path: "/Applications/Two Copies.app", bundleID: "two"),
            M.App(pid: 8, path: "/Applications/Two Copies.app", bundleID: "two"),
            M.App(pid: 9, path: "/System/Applications/Utilities/Terminal.app", bundleID: "com.apple.Terminal"),
            M.App(pid: 10, path: "/Applications/Safari.app", bundleID: "com.apple.Safari"),
            M.App(pid: 11, path: "/Applications/Both.app", bundleID: "both"),
            M.App(pid: 12, path: "/Applications/Unplaced.app", bundleID: "unplaced"),
            M.App(pid: me, path: "/Applications/RubberMAC.app", bundleID: "app.rubbermac.RubberMAC"),
            M.App(pid: 14, path: "/Applications/Hidden.app", bundleID: "hidden"),
        ]
        // true: on a Space showing now (or not placeable); false: on another desktop or full-screen Space.
        let windows: [pid_t: [Bool]] = [
            1: [false], 2: [true, true], 3: [false], 5: [true], 6: [false], 7: [false], 8: [false, false],
            9: [false], 10: [false], 11: [true, false], 12: [true], me: [false], 14: [false, false],
        ]
        let dimmed = M.dimmed(items, apps: apps, windows: windows, me: me)
        let names = dimmed.map { items[$0].path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "?" }
        check(names == ["ChatGPT", "Two Copies", "Terminal", "Safari", "Hidden"],
              "dimmed: every window elsewhere: on another desktop, minimized there, full screen, a hidden app's (\(names))")
        check(!dimmed.contains(1) && !dimmed.contains(9), "not an app with a window here, nor one with windows both here and elsewhere")
        check(!dimmed.contains(0), "never Finder, though its window is on another desktop")
        check(!dimmed.contains(3), "never an app with no windows (Music)")
        check(!dimmed.contains(4), "never an app that isn't running")
        check(!dimmed.contains(5), "two copies of an app, one with a window here: neither icon is dimmed, as the Dock can't tell them apart")
        check(!dimmed.contains(10), "never an app whose window the window server can't place")
        check(!dimmed.contains(11), "never RubberMAC itself")
        check(!dimmed.contains(12) && !dimmed.contains(13), "never a folder, the Trash or a separator, nor an app the Dock names that isn't listed as running")
        let everywhere = M.dimmed([item("/Applications/Sticky.app", 0)], apps: [M.App(pid: 20, path: "/Applications/Sticky.app", bundleID: "s")],
                                  windows: [20: [true]], me: me)
        check(everywhere.isEmpty, "never an app with a window on every desktop (on the one showing too)")

        // The veil: the icon's rounded square, centered in its item, clear of the running dot. Measured at the bottom on
        // macOS 27: a 66 × 82 item from y 1353, the icon's shape at 1369–1419, the dot centered at 1428.5.
        let bottomItem = CGRect(x: 2578, y: 1353, width: 66, height: 82)
        let square = M.iconSquare(of: bottomItem)
        check(square == CGRect(x: 2586, y: 1369, width: 50, height: 50), "at the bottom: the 50-point shape the icon fills, as measured (\(square))")
        check(square.maxY < 1426.5, "above the running dot (the veil ends at \(square.maxY), the dot starts at 1426.5)")
        check(M.cornerRadius(of: square) == 11, "rounded as the icon is (\(M.cornerRadius(of: square)))")
        let leftItem = CGRect(x: 0, y: 300, width: 82, height: 66)
        let left = M.iconSquare(of: leftItem)
        check(left == CGRect(x: 16, y: 308, width: 50, height: 50) && left.minX > 8.5,
              "on the left: the same square, its edge clear of the dot by the screen's edge (\(left))")
        let rightItem = CGRect(x: 3358, y: 300, width: 82, height: 66)
        let right = M.iconSquare(of: rightItem)
        check(right == CGRect(x: 3374, y: 308, width: 50, height: 50) && right.maxX < 3358 + 73.5,
              "on the right: clear of the dot on that side (\(right))")
        let small = M.iconSquare(of: CGRect(x: 0, y: 0, width: 36, height: 52))
        check(small.width == 26 && small.midX == 18 && small.midY == 26, "a smaller Dock: smaller, still centered (\(small))")
        let strip = CGRect(x: 626, y: 1348, width: 2188, height: 82)
        let relative = M.squares([M.Item(isApp: true, path: "x", frame: bottomItem, isRunning: true)], dimmed: [0], strip: strip)
        check(relative == [CGRect(x: 1960, y: 21, width: 50, height: 50)], "drawn relative to the strip (\(relative))")

        // When there's a veil at all
        let screen = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let hidden = CGRect(x: 626, y: 1440, width: 2188, height: 82)
        let sliding = CGRect(x: 626, y: 1400, width: 2188, height: 82)
        check(M.showing(strip: hidden, screens: [screen]) == .hidden && M.showing(strip: sliding, screens: [screen]) == .partly
              && M.showing(strip: strip, screens: [screen]) == .fully, "the strip: hidden past the edge, sliding in, all in view")
        check(M.overlayFrame(strip: hidden, itemsStrip: strip, screens: [screen], dimmed: 3, pointerOverDock: false) == nil,
              "auto-hidden Dock (or one hidden by a full-screen app): no veil")
        check(M.overlayFrame(strip: sliding, itemsStrip: strip, screens: [screen], dimmed: 3, pointerOverDock: false) == sliding,
              "sliding in: the veils come with it")
        check(M.overlayFrame(strip: strip, itemsStrip: strip, screens: [screen], dimmed: 3, pointerOverDock: false) == strip,
              "in view: over the strip")
        check(M.overlayFrame(strip: strip, itemsStrip: strip, screens: [screen], dimmed: 0, pointerOverDock: false) == nil,
              "nothing dimmed: no window at all")
        check(M.overlayFrame(strip: strip, itemsStrip: strip, screens: [screen], dimmed: 3, pointerOverDock: true) == nil,
              "the pointer over a magnifying Dock: none until it leaves")
        let grown = CGRect(x: 593, y: 1348, width: 2254, height: 82)
        check(M.overlayFrame(strip: grown, itemsStrip: strip, screens: [screen], dimmed: 3, pointerOverDock: false) == nil,
              "the strip grew (an icon added) since its items were read: none until they're read again")
        let second = CGRect(x: 3440, y: 0, width: 1920, height: 1080)
        let onSecond = CGRect(x: 4000, y: 990, width: 800, height: 82)
        check(M.overlayFrame(strip: onSecond, itemsStrip: CGRect(origin: .zero, size: onSecond.size), screens: [screen, second],
                             dimmed: 1, pointerOverDock: false) == onSecond, "the Dock on another screen: there")
        check(M.appKitFrame(strip, primaryHeight: 1440) == CGRect(x: 626, y: 10, width: 2188, height: 82),
              "turned into AppKit's coordinates for the window")

        // Where the pointer is at the Dock
        let zone = M.revealZone(strip: hidden)
        check(zone.contains(CGPoint(x: 1700, y: 1439)) && !zone.contains(CGPoint(x: 1700, y: 1300)) && !zone.contains(CGPoint(x: 100, y: 1439)),
              "a hidden Dock at the bottom: the screen's last points under its strip, not above them or beside it")
        check(M.revealZone(strip: strip).contains(CGPoint(x: 1700, y: 1439)), "one in view: the gap under it too")
        let leftHidden = CGRect(x: -82, y: 300, width: 82, height: 800)
        let rightHidden = CGRect(x: 3440, y: 300, width: 82, height: 800)
        check(M.revealZone(strip: leftHidden).contains(CGPoint(x: 0, y: 600))
              && M.revealZone(strip: rightHidden).contains(CGPoint(x: 3439, y: 600))
              && !M.revealZone(strip: rightHidden).contains(CGPoint(x: 3400, y: 600)), "left and right: their edges")

        // The window
        let panel = DockDimPanel()
        check(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain && panel.styleMask.contains(.nonactivatingPanel),
              "click-through, never key or main, never brings RubberMAC forward")
        check(panel.level.rawValue == Int(CGWindowLevelForKey(.dockWindow)) + 1, "just above the Dock (level \(panel.level.rawValue))")
        check(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]),
              "on every desktop, still while desktops slide, out of the window cycle")
        let dark = DockDimView.shade(dark: true), light = DockDimView.shade(dark: false)
        check(dark.alphaComponent == 0.6 && light.alphaComponent == 0.6 && dark.whiteComponent < 0.2 && light.whiteComponent > 0.9,
              "the Dock's own shade: dark on a dark Dock, light on a light one")

        // The switch
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        let page = delegate.settingsPages(SettingsFacts()).first { $0.id == AppDelegate.desktopsPageID }
        let row = page?.sections.first?.rows.first { $0.action == #selector(AppDelegate.toggleDockDim) }
        var isSwitch = false
        if case .toggle? = row?.control { isSwitch = true }
        check(isSwitch && row?.title == "Dims Dock Apps on Other Desktops", "a switch on the Desktops page (\(row?.title ?? "none"))")
        check(UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)["dockDimEnabled"] as? Bool == false,
              "off unless turned on")

        // Off takes every veil away at once
        let dimmer = DockDimmer()
        dimmer.panel.setFrame(NSRect(x: -3000, y: -3000, width: 10, height: 10), display: false)
        dimmer.panel.orderFrontRegardless()
        let wasShown = dimmer.panel.isVisible
        dimmer.isEnabled = true
        dimmer.isEnabled = false
        check(wasShown && !dimmer.panel.isVisible && dimmer.dimmed.isEmpty, "turned off: the veils' window goes at once")
        dimmer.panel.orderOut(nil)

        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
