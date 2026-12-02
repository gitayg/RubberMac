import AppKit
import UniformTypeIdentifiers

// --selftest deskbar [folder]: the desktop bar's fences on made-up Docks: a window per fence, each sized to it and just
// above a Dock at the bottom (beside one on the left or right, clear of magnified icons), when they're up, a click on a
// fence asking for the right slides (none for the one showing, none while earlier slides are under way, none for a
// desktop of another display), the windows' kind, the drop target's life (up with the Dock out of view, kept there,
// marked, let go), and the switch on the Multi-Desktop page. Shows nothing; with a folder it draws the fences in light
// and dark to PNGs there. Which runs of icons get a fence, and that they're drawn without colour: --selftest dockgroup.
extension DesktopBar {
    static func selfTestReport(folder: URL?) -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        typealias M = DesktopBarModel
        typealias F = DesktopFenceModel

        // Three fences over a made-up Dock at the bottom of the first screen: Personal (4), Work (5, showing), Desktop 3 (6)
        let screen = DockDimmer.screens().first ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let strip = CGRect(x: screen.minX + 41, y: screen.maxY - 81, width: 1838, height: 71)
        func fence(_ space: UInt64, _ name: String, _ start: CGFloat, _ end: CGFloat, current: Bool = false, items: ClosedRange<Int>) -> F.Fence {
            F.Fence(space: space, name: name, isCurrent: current, items: items, start: strip.minX + start, end: strip.minX + end)
        }
        let fences = [fence(4, "Personal", 60, 230, items: 1...3), fence(5, "Work", 300, 470, current: true, items: 5...7), fence(6, "Desktop 3", 540, 600, items: 9...9)]

        // Size and place
        let layouts = F.layouts(fences, textWidths: [60, 40, 70], stripStart: strip.minX, edge: .bottom)
        let frames = layouts.map { F.frame($0, strip: strip, edge: .bottom) }
        check(frames.map { $0.minX - strip.minX } == [60, 300, 528] && frames.map(\.width) == [170, 170, 84] && frames.allSatisfy { $0.height == F.height },
              "a window per fence, as wide as its icons or its name if that's wider (\(frames.map { Int($0.minX - strip.minX) }), \(frames.map(\.width)))")
        check(frames.allSatisfy { $0.maxY == strip.minY - M.gap }, "just above a bottom Dock's strip, \(Int(M.gap)) points clear of it (\(frames[0]))")
        let magnified = F.frame(layouts[0], strip: strip, edge: .bottom, lift: M.lift(magnifies: true, tileSize: 62, largeSize: 128))
        check(magnified.maxY == strip.minY - M.gap - 66 && M.lift(magnifies: false, tileSize: 62, largeSize: 128) == 0
              && M.lift(magnifies: true, tileSize: 62, largeSize: 16) == 0,
              "with magnification, clear of the grown icons as well (bottom at \(magnified.maxY))")
        let sideFences = [F.Fence(space: 4, name: "Personal", isCurrent: false, items: 1...2, start: 260, end: 380)]
        let side = F.layouts(sideFences, textWidths: [60], stripStart: 200, edge: .left)
        let left = F.frame(side[0], strip: CGRect(x: 0, y: 200, width: 71, height: 600), edge: .left)
        let right = F.frame(side[0], strip: CGRect(x: 1849, y: 200, width: 71, height: 600), edge: .right)
        check(left == CGRect(x: 75, y: 260, width: 82, height: 120) && right == CGRect(x: 1763, y: 260, width: 82, height: 120),
              "beside a left Dock to its right, beside a right one to its left, as tall as its icons (\(left), \(right))")
        let reach = M.reach(bar: frames[0], edge: .bottom)
        check(reach.contains(CGPoint(x: frames[0].midX, y: strip.minY - 1)) && reach.contains(CGPoint(x: frames[0].midX, y: frames[0].minY + 1))
              && !reach.contains(CGPoint(x: frames[0].midX, y: strip.minY + 5)) && !reach.contains(CGPoint(x: frames[0].midX, y: frames[0].minY - 5)),
              "the way to a fence: the fence and the gap down to the strip, not the Dock's icons nor above the fence")

        // When it's up
        func state(_ showing: DockDimModel.Showing, hides: Bool, atDock: Bool = false, holding: Bool = false, since: TimeInterval = 60,
                   mc: Bool = false, fences: Bool = true) -> M.State {
            M.State(stripShowing: showing, dockHides: hides, pointerAtDock: atDock, pointerHolding: holding, sinceChange: since,
                    missionControl: mc, hasFences: fences)
        }
        check(M.shows(state(.fully, hides: true)) && M.shows(state(.partly, hides: true)) && !M.shows(state(.hidden, hides: true)),
              "an auto-hidden Dock: up while the Dock is in view or sliding, down once it's hidden")
        check(M.shows(state(.hidden, hides: true, holding: true)),
              "but held up while the pointer is on a fence or on its way from the Dock, though the Dock has gone (it starts hiding at once)")
        check(!M.shows(state(.fully, hides: false)) && M.shows(state(.fully, hides: false, atDock: true))
              && M.shows(state(.fully, hides: false, holding: true)),
              "a Dock that stays: up only while the pointer is at the Dock or on a fence")
        check(M.shows(state(.fully, hides: false, since: 0.5)) && !M.shows(state(.fully, hides: false, since: 1.6)),
              "and for 1.5 s after the desktop changes")
        check(!M.shows(state(.hidden, hides: true, since: 0)) && M.shows(state(.fully, hides: true)),
              "a full-screen Space's Dock counts as one that hides: nothing until it's brought up")
        check(!M.holds(inReach: true, wasHolding: false, barUp: true, slidingIn: true),
              "no hold while the Dock slides into view under a pointer still at the screen's edge (it would leave the fences over the icons)")
        check(M.holds(inReach: true, wasHolding: false, barUp: true, slidingIn: false) && M.holds(inReach: true, wasHolding: true, barUp: true, slidingIn: true)
              && !M.holds(inReach: true, wasHolding: false, barUp: false, slidingIn: false) && !M.holds(inReach: false, wasHolding: true, barUp: true, slidingIn: false),
              "a hold begins on fences that are up with the Dock still or going, lasts while the pointer stays, and ends when it leaves")
        check(M.slidingIn(from: CGRect(x: 0, y: 1079, width: 9, height: 71), to: CGRect(x: 0, y: 1040, width: 9, height: 71), edge: .bottom)
              && !M.slidingIn(from: CGRect(x: 0, y: 1040, width: 9, height: 71), to: CGRect(x: 0, y: 1079, width: 9, height: 71), edge: .bottom)
              && M.slidingIn(from: CGRect(x: -70, y: 0, width: 71, height: 9), to: CGRect(x: -30, y: 0, width: 71, height: 9), edge: .left)
              && M.slidingIn(from: CGRect(x: 1919, y: 0, width: 71, height: 9), to: CGRect(x: 1880, y: 0, width: 71, height: 9), edge: .right),
              "sliding in: up from the bottom edge, right from the left, left from the right; sliding out isn't")
        check(!M.slidingIn(from: CGRect(x: 41, y: 999, width: 1838, height: 71), to: CGRect(x: 43, y: 997, width: 1834, height: 73), edge: .bottom)
              && !M.slidingIn(from: CGRect(x: 0, y: 200, width: 71, height: 600), to: CGRect(x: 0, y: 200, width: 75, height: 600), edge: .left),
              "a strip that grows with its edge side where it was isn't sliding in (seen live: 2 points taller, bottom unmoved)")
        check(!M.shows(state(.fully, hides: true, mc: true)) && !M.shows(state(.fully, hides: true, fences: false)),
              "never in Mission Control, nor with no fences to show (no app has a window open)")

        // Clicks
        check(M.steps(from: 0, to: 2).map { "\($0.direction) \($0.count)" } == "right 2"
              && M.steps(from: 3, to: 1).map { "\($0.direction) \($0.count)" } == "left 2" && M.steps(from: 2, to: 2) == nil,
              "from the desktop showing to another: that way, that many slides; none to itself")
        func bar(row display: String = "AAAA", spaces: [UInt64] = [4, 10, 5, 6], index: Int = 2) -> (DesktopBar, () -> [DesktopKeys.Direction]) {
            let bar = DesktopBar()
            var moves: [DesktopKeys.Direction] = []
            bar.row = { Desktops.Row(display: display, spaces: spaces, index: index) }
            bar.move = { moves.append($0); return .moved(to: 0, of: 4) }
            bar.strip = strip
            bar.show(fences, stripStart: strip.minX)
            return (bar, { moves })
        }
        let (first, firstMoves) = bar()
        first.click(0)
        check(firstMoves() == [.left, .left], "a click on Personal's fence, two desktops to the left (a full-screen app between): two slides left (\(firstMoves()))")
        first.click(2)
        check(firstMoves() == [.left, .left], "a click while those slides are under way waits")
        let (second, secondMoves) = bar()
        second.click(2)
        second.click(1)
        check(secondMoves() == [.right], "Desktop 3: one slide right (\(secondMoves()))")
        let (third, thirdMoves) = bar()
        third.click(1)
        third.click(7)
        check(thirdMoves().isEmpty, "the desktop showing, or a fence that isn't there: nothing")
        let (fourth, fourthMoves) = bar(row: "BBBB", spaces: [20, 16], index: 0)
        fourth.click(0)
        check(fourthMoves().isEmpty, "a desktop that isn't in the row ⌃⌘←/→ moves on (another display's): nothing")

        // The windows
        let panels = first.panels
        check(panels.count == 3 && zip(panels, first.layouts).allSatisfy { $0.frame.size == $1.size }, "a window per fence, each its fence's size")
        let panel = panels[0]
        check(panel.styleMask.contains(.nonactivatingPanel) && panel.styleMask.contains(.borderless) && !panel.canBecomeKey && !panel.canBecomeMain,
              "borderless panels that don't bring RubberMAC forward and never take the keyboard")
        check(!panel.ignoresMouseEvents && panel.fence.acceptsFirstMouse(for: nil) && !panel.hasShadow,
              "they take clicks, the first one too, with RubberMAC not in front, and cast no shadow")
        check(panel.level.rawValue == Int(CGWindowLevelForKey(.dockWindow)) - 1 && panel.level > .floating && panel.collectionBehavior.contains(.canJoinAllSpaces)
              && panel.collectionBehavior.contains(.ignoresCycle) && panel.collectionBehavior.contains(.fullScreenAuxiliary)
              && panel.isExcludedFromWindowsMenu,
              "one level under the Dock (its name labels draw over the fences) and above apps' windows, on every Space and full-screen app, out of ⌘` and the Window menu")
        check(!panels.contains(where: \.isVisible) && !first.isFollowing && first.lastState == nil, "nothing shown by this test")
        var clicked: [Int] = []
        let clickBar = DesktopBar()
        clickBar.row = { Desktops.Row(display: "AAAA", spaces: [4, 10, 5, 6], index: 2) }
        clickBar.move = { _ in clicked.append(1); return .moved(to: 0, of: 4) }
        clickBar.show(fences, stripStart: strip.minX)
        clickBar.panels[2].fence.onClick()
        check(clicked == [1], "a click on a fence's window is a click on that fence")

        let screenRect = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let shownBefore = CGRect(x: 163, y: 988, width: 1594, height: 82)
        check(M.shownStrip(CGRect(x: 163, y: 1080, width: 1594, height: 77), lastShown: shownBefore, screen: screenRect).minY == 988
              && M.shownStrip(CGRect(x: 263, y: 1080, width: 1394, height: 82), lastShown: shownBefore, screen: screenRect).midX == 960
              && M.shownStrip(shownBefore, lastShown: nil, screen: screenRect) == shownBefore
              && M.shownStrip(CGRect(x: 41, y: 1080, width: 1838, height: 71), lastShown: nil, screen: screenRect).minY == 999,
              "where the Dock stands in view: as it is; out of view, at the top it last had in view whatever height it reads hidden, "
              + "centred where it is; never seen, 10 points over the screen's bottom")

        // The place to drop a Dock icon (DesktopDropTarget); the windows' showing and hiding stood in for, so nothing shows
        let dropBar = DesktopBar()
        var fronted = 0, outed = 0
        dropBar.orderFront = { _ in fronted += 1 }
        dropBar.orderOut = { _ in outed += 1 }
        dropBar.dockEdge = { .bottom }
        let hidden = CGRect(x: strip.minX, y: screen.maxY, width: strip.width, height: strip.height)
        dropBar.strip = hidden
        dropBar.show(fences, stripStart: strip.minX)
        check(!dropBar.beginDrop() && fronted == 0 && !(DesktopDrop.target === dropBar), "off: no drop begins, and it isn't the drop target")
        dropBar.isEnabled = true
        check(DesktopDrop.target === dropBar, "started: it's DesktopDrop.target")
        dropBar.strip = hidden
        let began = dropBar.beginDrop()
        let dropFrames = dropBar.fenceFrames
        check(began && dropBar.isUp && fronted == 3 && dropBar.dropping,
              "a drop begins with the Dock auto-hidden and out of view: every fence comes up")
        check(dropFrames.count == 3 && dropFrames.allSatisfy { $0.maxY == screen.maxY - M.dockMargin - strip.height - M.gap }
              && zip(dropFrames, dropBar.layouts).allSatisfy { $0.minX == strip.minX + $1.offset },
              "where they stand with the Dock in view: above the strip moved up to 10 points over the screen's bottom, each over its icons (\(dropFrames.first.map { "\($0)" } ?? "none"))")
        dropBar.strip = CGRect(x: hidden.minX, y: screen.maxY - 30, width: strip.width, height: strip.height)
        dropBar.evaluate(pointer: CGPoint(x: screen.minX + 5, y: screen.minY + 5), missionControl: false)
        dropBar.strip = hidden
        dropBar.evaluate(pointer: CGPoint(x: screen.minX + 5, y: screen.minY + 5), missionControl: true)
        check(dropBar.isUp && outed == 0 && dropBar.fenceFrames == dropFrames,
              "and stay, where they were, whatever the Dock does: sliding, hidden, the pointer far off, even Mission Control")
        func label(_ i: Int) -> CGPoint {
            CGPoint(x: dropFrames[i].minX + dropBar.layouts[i].label.midX, y: dropFrames[i].minY + dropBar.layouts[i].label.midY)
        }
        check(dropBar.dropSpace(at: label(0)) == 4 && dropBar.dropSpace(at: label(1)) == 5 && dropBar.dropSpace(at: label(2)) == 6
              && dropBar.dropSpace(at: CGPoint(x: dropFrames[0].minX + 3, y: dropFrames[0].maxY - 2)) == 4,
              "dropSpace: the Space of the fence under a point in global (top-left) coordinates, its name or its bracket: Personal 4, Work 5, Desktop 3 6")
        check(dropBar.dropSpace(at: CGPoint(x: dropFrames[0].maxX + 5, y: dropFrames[0].midY)) == nil
              && dropBar.dropSpace(at: CGPoint(x: dropFrames[0].midX, y: dropFrames[0].minY - 5)) == nil,
              "nil between fences and off them")
        dropBar.markDrop(6)
        let markedSix = dropBar.panels.map(\.fence.marked)
        dropBar.markDrop(999)
        let markedUnknown = dropBar.panels.map(\.fence.marked)
        dropBar.markDrop(nil)
        check(markedSix == [false, false, true] && !markedUnknown.contains(true) && !dropBar.panels.contains(where: \.fence.marked),
              "markDrop marks that Space's fence, none for a Space it doesn't show or nil")
        dropBar.markDrop(5)
        dropBar.endDrop()
        dropBar.evaluate(pointer: CGPoint(x: screen.minX + 5, y: screen.minY + 5), missionControl: false)
        check(!dropBar.dropping && !dropBar.panels.contains(where: \.fence.marked) && !dropBar.isUp && outed == 3,
              "endDrop: the mark goes, and with the Dock hidden and the pointer away the fences go with it")
        check(dropBar.dropSpace(at: label(0)) == nil, "and once they're down, nothing is under a point")
        dropBar.dockEdge = { .left }
        let leftDock = dropBar.beginDrop()
        dropBar.dockEdge = { .bottom }
        dropBar.show([], stripStart: strip.minX)
        let noFences = dropBar.beginDrop()
        check(!leftDock && !noFences && !dropBar.isUp && dropBar.panels.isEmpty, "no drop with the Dock on the left or right, or with no fences")
        dropBar.show(fences, stripStart: strip.minX)
        dropBar.isEnabled = false
        check(DesktopDrop.target == nil && !dropBar.beginDrop(), "turned off: no longer the drop target, and no drop begins")

        // The marked look: only the marked fence changes, and it doesn't look like the one showing
        for dark in [false, true] {
            guard let plain = DockGrouper.render(fences[0], layout: layouts[0], dark: dark, current: false, hovered: false, marked: false),
                  let marked = DockGrouper.render(fences[0], layout: layouts[0], dark: dark, current: false, hovered: false, marked: true),
                  let current = DockGrouper.render(fences[0], layout: layouts[0], dark: dark, current: true, hovered: false, marked: false)
            else { check(false, "the fences drawn to look at their marks"); continue }
            let scale = CGFloat(plain.width) / (layouts[0].size.width + 40)
            let whole = CGRect(x: 0, y: 0, width: layouts[0].size.width + 40, height: layouts[0].size.height + 20)
            func change(_ a: CGImage, _ b: CGImage, _ rect: CGRect) -> Double {
                DockDimmer.meanDifference(DockDimmer.gray(a), DockDimmer.gray(b), width: a.width, height: a.height, in: rect, scale: scale)
            }
            let labelRect = layouts[0].label.offsetBy(dx: 20, dy: 10)
            check(change(plain, marked, labelRect) > 10 && change(plain, marked, whole) < change(plain, marked, labelRect),
                  "\(dark ? "dark" : "light"): marking a fence changes its label and bracket (mean \(String(format: "%.1f", change(plain, marked, labelRect))) on the label)")
            check(change(marked, current, labelRect) > 20,
                  "\(dark ? "dark" : "light"): a marked fence looks unlike the one showing (mean \(String(format: "%.1f", change(marked, current, labelRect))))")
        }

        // The switch
        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        let page = delegate.settingsPages(SettingsFacts()).first { $0.id == AppDelegate.desktopsPageID }
        let title = "Shows Each Desktop's Name over Its Apps"
        let toggle = page?.sections.first?.rows.first { $0.title == title }
        check(toggle != nil && toggle?.action == #selector(AppDelegate.toggleDesktopBar)
              && (toggle?.target as AnyObject? ?? delegate).responds(to: #selector(AppDelegate.toggleDesktopBar)),
              "on the Multi-Desktop page, \"\(title)\", with the switch's target answering it")
        check(page?.sections.first?.rows.map(\.title).firstIndex(of: title)
              == (page?.sections.first?.rows.map(\.title).firstIndex(of: "Groups the Dock by Desktop")).map { $0 + 1 },
              "next to the grouping switch")
        check(UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)["desktopBarEnabled"] as? Bool == true,
              "on by default")

        if let folder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for dark in [false, true] {
                for (name, current, marked) in [("", false, false), ("-current", true, false), ("-drop", false, true), ("-drop-on-current", true, true)] {
                    let url = folder.appendingPathComponent("deskbar\(name)-\(dark ? "dark" : "light").png")
                    if let image = DockGrouper.render(fences[0], layout: layouts[0], dark: dark, current: current, hovered: false, marked: marked) {
                        DockDimmer.save(image, url)
                    }
                    check(FileManager.default.fileExists(atPath: url.path), "drawn to \(url.lastPathComponent)")
                }
            }
        }
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
