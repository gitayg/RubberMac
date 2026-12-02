import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

// --selftest dockdim-live [folder]: the real thing, on this Mac's Dock. A dimmer of its own looks at the apps; an
// auto-hidden Dock is brought up by pushing the pointer at its edge, as a hand does. Pictures of the Dock with the veils
// and without them (the same moment, the veils' window left out) must differ inside each dimmed icon's square and
// nowhere else, not on the running dots; the Dock's own hit test must still find a dimmed icon under its veil. Then a
// swipe to the next desktop must change which icons are dimmed to that desktop's, a swipe back must put them back, and
// turning it off must take every veil away. Ends on the desktop it started on, with the pointer where it was and the
// Dock hidden again if it hides. Needs Screen Recording already allowed (it never asks), so it waits for an idle
// ordinary desktop; with one desktop it says there's nowhere to go. A folder after it gets before/after pictures.
extension DockDimmer {
    static func liveSelfTestReport() -> String {
        guard AX.isTrusted else { return "skipped: accessibility not trusted" }
        guard CGPreflightScreenCaptureAccess() else { return "skipped: Screen Recording isn't allowed, so the Dock can't be looked at" }
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
            return "skipped: the screen is locked"
        }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle >= 20 else { return "skipped: the Mac was in use \(Int(idle)) s ago; run it after 20 s without typing or the mouse" }
        guard let row = Desktops.row(), row.spaces.count > 1 else { return "skipped: one desktop, so there's nowhere to switch to" }
        guard FullScreenDock.dockEdge() == .bottom else { return "skipped: the Dock isn't at the bottom, where this test looks for it" }
        let folder = CommandLine.arguments.last.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }

        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        // Events too, as the app's own loop handles them: the dimmer hears the pointer and the desktop changing through them.
        func pump(_ seconds: TimeInterval) {
            let until = Date(timeIntervalSinceNow: seconds)
            repeat {
                if let event = NSApp.nextEvent(matching: .any, until: min(until, Date(timeIntervalSinceNow: 0.005)), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            } while Date() < until
        }
        func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Int? {
            let begin = Date()
            while -begin.timeIntervalSinceNow < seconds {
                if condition() { return Int(-begin.timeIntervalSinceNow * 1000) }
                pump(0.02)
            }
            return condition() ? Int(seconds * 1000) : nil
        }
        let dock = DockDimDock()
        let screens = Self.screens()
        let saved = CGEvent(source: nil)?.location ?? .zero
        let source = CGEventSource(stateID: .hidSystemState)
        func move(to point: CGPoint, dy: Int64 = 0) {
            let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventDeltaY, value: dy)
            event?.post(tap: .cghidEventTap)
        }
        func shown() -> CGRect? {
            dock.stripFrame().flatMap { DockDimModel.showing(strip: $0, screens: screens) == .fully ? $0 : nil }
        }

        let dimmer = DockDimmer()
        dimmer.isEnabled = true
        defer { dimmer.isEnabled = false }
        let looked = waitFor(5) { !dimmer.items.isEmpty }
        lines.append("note: \(row.spaces.count) desktops, on number \(row.index + 1); Dock auto-hide \(DockScreenDock.autohide ? "on" : "off"), "
                     + "\(dimmer.items.count) items read after \(looked.map { "\($0) ms" } ?? "never")")

        // A fresh window list finds windows on other desktops only after a moment; the dimmer looks again for them.
        let resolved = waitFor(5) { !dimmer.dimmed.isEmpty }
        lines.append("note: \(dimmer.dimmed.count) dimmed after \(resolved.map { "\($0) ms" } ?? "5 s")")

        // The Dock in view, the pointer resting on its edge, and still: pushed up again if it went (a desktop change
        // can hide an auto-hidden Dock).
        let hides = shown() == nil
        let bottomEdge = (screens.first?.maxY ?? 0) - 1
        @discardableResult
        func bringUp() -> Int? {
            var up: Int? = 0
            if shown() == nil, let hidden = dock.stripFrame() {
                let edge = CGPoint(x: hidden.midX.rounded(), y: bottomEdge)
                up = waitFor(3) {
                    move(to: edge, dy: 6)
                    pump(0.015)
                    return shown() != nil
                }
            }
            var settled: CGRect?
            _ = waitFor(2) {
                let now = shown()
                defer { settled = now; pump(0.05) }
                return now != nil && now == settled
            }
            return up
        }
        if hides {
            let before = dimmer.pointerEvents
            let up = bringUp()
            check(up != nil, "the hidden Dock comes up when the pointer pushes at its edge (\(up.map { "\($0) ms" } ?? "never"))")
            lines.append("note: the dimmer heard \(dimmer.pointerEvents - before) pointer moves; following \(dimmer.isFollowing)")
        }
        guard let strip = shown() else {
            CGWarpMouseCursorPosition(saved)
            move(to: saved)
            return (lines + ["FAIL: the Dock isn't in view, so nothing can be looked at"]).joined(separator: "\n")
        }
        let followed = waitFor(3) { dimmer.strip == strip && dimmer.panel.isVisible }
        lines.append("note: Dock up at \(strip); the dimmer has it at \(dimmer.strip.map { "\($0)" } ?? "nil"), \(dimmer.dimmed.count) dimmed")
        if hides {
            check(dimmer.pointerEvents > 0 && (followed ?? .max) < 300, "the veils came up with the Dock, following it from the pointer "
                  + "(\(dimmer.pointerEvents) moves heard; in place \(followed.map { "\($0) ms" } ?? "never") after it stopped)")
        }

        // Pictures of the Dock with and without the veils, and what differs
        let region = strip.insetBy(dx: -4, dy: -6)
        var panelID: CGWindowID { CGWindowID(truncatingIfNeeded: max(0, dimmer.panel.windowNumber)) }
        // Two pictures without the veils around one with them; what changes between the two without is the Dock's own
        // motion (a live icon, a badge), allowed for.
        func compare(_ label: String, save: Bool = false) {
            guard let plain = Self.capture(region, excluding: [panelID]), let with = Self.capture(region, excluding: []),
                  let again = Self.capture(region, excluding: [panelID]) else { return check(false, "\(label): pictures of the Dock") }
            if save, let folder {
                Self.save(plain, folder.appendingPathComponent("dock-\(label)-plain.png"))
                Self.save(with, folder.appendingPathComponent("dock-\(label)-dimmed.png"))
            }
            let scale = CGFloat(with.width) / region.width
            let (p, w, a) = (Self.gray(plain), Self.gray(with), Self.gray(again))
            func change(_ x: [UInt8], _ y: [UInt8], _ rect: CGRect) -> Double {
                Self.meanDifference(x, y, width: with.width, height: with.height, in: rect.offsetBy(dx: -region.minX, dy: -region.minY), scale: scale)
            }
            let dimmedNow = Set(dimmer.dimmed)
            var veiled: [String] = [], wrong: [String] = []
            var others = 0, untouched = 0.0
            for (index, read) in dimmer.items.enumerated() {
                let item = (frame: onScreen(read.frame), path: read.path)
                let name = item.path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "-"
                let square = DockDimModel.iconSquare(of: item.frame).insetBy(dx: 3, dy: 3)
                let inside = change(w, p, square), noise = change(a, p, square)
                if dimmedNow.contains(index) {
                    veiled.append(name)
                    if inside < max(4, noise + 3) { wrong.append("\(name) only \(String(format: "%.1f", inside))") }
                } else {
                    others += 1
                    if inside > noise + 0.5 { wrong.append("\(name) changed \(String(format: "%.1f", inside))") }
                }
                let dot = CGRect(x: item.frame.midX - 4, y: item.frame.maxY - 10, width: 8, height: 7)
                let gap = CGRect(x: item.frame.minX, y: item.frame.minY, width: 3, height: item.frame.height)
                untouched = max(untouched, change(w, p, dot) - change(a, p, dot), change(w, p, gap) - change(a, p, gap))
            }
            check(!veiled.isEmpty && wrong.isEmpty, "\(label): each dimmed icon's square is veiled (\(veiled.joined(separator: ", "))) "
                  + "and the \(others) other items look as they did" + (wrong.isEmpty ? "" : "; wrong: \(wrong)"))
            check(untouched < 0.5, "\(label): the running dots and the gaps between icons untouched "
                  + "(largest change \(String(format: "%.2f", untouched)) of 255)")
        }
        func state() -> String {
            "Dock \(shown().map { "up at y \(Int($0.minY))" } ?? "not in view"), the dimmer's strip at y \(dimmer.strip.map { "\(Int($0.minY))" } ?? "-"), "
                + "veils \(dimmer.panel.isVisible ? "up at y \(Int(Self.primaryHeight - dimmer.panel.frame.maxY))" : "down"), following \(dimmer.isFollowing)"
        }
        // Where an item is now: its items were read where the strip was then (hidden, say), and the strip has moved since.
        func onScreen(_ frame: CGRect) -> CGRect {
            guard let now = dimmer.strip else { return frame }
            return frame.offsetBy(dx: now.minX - dimmer.itemsStrip.minX, dy: now.minY - dimmer.itemsStrip.minY)
        }
        func expected() -> Set<String> { Set(dimmer.dimmed.compactMap { dimmer.items[$0].path }) }
        func names(_ paths: Set<String>) -> [String] { paths.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }.sorted() }

        // What the window server says about the apps dimmed: none has a window on a Space showing now.
        func serverAgrees() -> Bool {
            guard let spaces = SpaceWindows.spaces() else { return false }
            let apps = Self.runningApps()
            let pids = Set(dimmer.dimmed.flatMap { i in apps.filter { $0.path == dimmer.items[i].path }.map(\.pid) })
            let windows = SpaceWindows.windows(of: pids, on: spaces.user) ?? []
            return !pids.isEmpty && !windows.contains { !Set($0.spaces).isDisjoint(with: spaces.current) }
        }

        let first = expected()
        check(!first.isEmpty && dimmer.panel.isVisible, "on number \(row.index + 1): dimmed \(names(first)), the veils' window up")
        check(serverAgrees(), "the window server agrees: none of them has a window on the desktop showing")
        compare("here", save: true)
        if let index = dimmer.dimmed.first {
            DockItems.refresh()
            let item = dimmer.items[index]
            let frame = onScreen(item.frame)
            let hit = DockItems.runningApp(at: CGPoint(x: frame.midX, y: frame.midY))
            check(hit.map { $0.url.resolvingSymlinksInPath().path } == item.path,
                  "a click on a veiled icon is still the Dock's: its hit test finds \(hit?.url.lastPathComponent ?? "nothing") there")
        }
        let regular = SwitcherSource.regularApps()
        let mine = Bundle.main.bundleIdentifier
        check(!SwitcherSource.snapshot(of: regular, recent: []).contains { $0.pid == getpid() }
              && !LayoutWindows.snapshot().contains { $0.bundleID == mine }, "out of Alt-Tab and saved layouts")

        // Another desktop, and back
        let direction: DesktopKeys.Direction = row.index + 1 < row.spaces.count ? .right : .left
        let back: DesktopKeys.Direction = direction == .right ? .left : .right
        _ = Desktops.move(direction)
        let moved = waitFor(4) { expected() != first }
        bringUp()
        _ = waitFor(2) { dimmer.strip == shown() && dimmer.panel.isVisible }
        let there = expected()
        check(moved != nil, "after ⌃⌘\(direction.arrow), the next desktop's: dimmed \(names(there)) after \(moved.map { "\($0) ms" } ?? "never")")
        lines.append("note: there: \(state())")
        check(serverAgrees(), "there too, the window server agrees")
        if moved != nil { compare("there", save: true) }
        _ = Desktops.move(back)
        let returned = waitFor(4) { expected() == first && Desktops.row().map { $0.spaces[$0.index] } == row.spaces[row.index] }
        check(returned != nil, "after ⌃⌘\(back.arrow), back on number \(row.index + 1) with the first ones dimmed again "
              + "(\(returned.map { "\($0) ms" } ?? "now \(names(expected()))"))")
        bringUp()
        let again = waitFor(3) { shown() != nil && dimmer.strip == shown() && dimmer.panel.isVisible }
        lines.append("note: back: \(state()) after \(again.map { "\($0) ms" } ?? "3 s")")
        compare("back")

        // Off
        dimmer.isEnabled = false
        pump(0.1)
        check(!dimmer.panel.isVisible, "turned off: the veils' window is gone")
        if let picture = Self.capture(region, excluding: []), let plain = Self.capture(region, excluding: [panelID]) {
            let scale = CGFloat(picture.width) / region.width
            let all = Self.meanDifference(Self.gray(picture), Self.gray(plain), width: picture.width, height: picture.height,
                                          in: CGRect(origin: .zero, size: region.size), scale: scale)
            check(all < 0.2, "and the Dock looks as it does without it (mean change \(String(format: "%.2f", all)) of 255)")
        }

        // On again, then the pointer away: an auto-hidden Dock slides out, and the veils must go with it
        dimmer.isEnabled = true
        bringUp()
        let on = waitFor(3) { dimmer.panel.isVisible }
        check(on != nil, "on again: the veils are back (\(on.map { "\($0) ms" } ?? "never"))")
        CGWarpMouseCursorPosition(saved)
        move(to: saved)
        if hides {
            var goneAt: Int?
            let away = waitFor(3) {
                let hidden = dock.stripFrame().map { DockDimModel.showing(strip: $0, screens: screens) == .hidden } ?? false
                return hidden
            }
            goneAt = waitFor(1) { !dimmer.panel.isVisible }
            check(away != nil, "the pointer back where it was, the Dock hides again (\(away.map { "\($0) ms" } ?? "still up"))")
            check(goneAt != nil && goneAt! < 200, "and the veils leave with it (\(goneAt.map { "\($0) ms after it was out of view" } ?? "still up"))")
        }
        dimmer.isEnabled = false
        if Desktops.row().map({ $0.spaces[$0.index] }) != row.spaces[row.index] {
            lines.append("note: left on another desktop; press ⌃⌘\(back.arrow) to get back")
        }
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }

    // The screen's pixels in a rectangle in Accessibility's coordinates, leaving out these windows. Main thread; pumps.
    static func capture(_ rect: CGRect, excluding: [CGWindowID]) -> CGImage? {
        var result: CGImage?
        var done = false
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            guard let content, let display = content.displays.first(where: { CGRect(x: CGFloat($0.frame.minX), y: CGFloat($0.frame.minY),
                width: CGFloat($0.frame.width), height: CGFloat($0.frame.height)).contains(CGPoint(x: rect.midX, y: rect.midY)) })
            else { return DispatchQueue.main.async { done = true } }
            let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { excluding.contains($0.windowID) })
            let config = SCStreamConfiguration()
            let scale = NSScreen.screens.first { $0.frame.width == display.frame.width }?.backingScaleFactor ?? 1
            config.sourceRect = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            config.width = Int(rect.width * scale)
            config.height = Int(rect.height * scale)
            config.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                DispatchQueue.main.async { result = image; done = true }
            }
        }
        let until = Date(timeIntervalSinceNow: 5)
        while !done && Date() < until { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return result
    }

    // Mean difference in brightness (0–255) between two same-sized gray pictures inside a rectangle given in points.
    static func meanDifference(_ a: [UInt8], _ b: [UInt8], width: Int, height: Int, in rect: CGRect, scale: CGFloat) -> Double {
        let x0 = max(0, Int(rect.minX * scale)), x1 = min(width, Int(rect.maxX * scale))
        let y0 = max(0, Int(rect.minY * scale)), y1 = min(height, Int(rect.maxY * scale))
        guard x1 > x0, y1 > y0, a.count == b.count else { return 0 }
        var total = 0
        for y in y0..<y1 { for x in x0..<x1 { total += abs(Int(a[y * width + x]) - Int(b[y * width + x])) } }
        return Double(total) / Double((x1 - x0) * (y1 - y0))
    }

    static func gray(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    static func save(_ image: CGImage, _ url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}
