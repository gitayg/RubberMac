import AppKit
import Carbon.HIToolbox

// --selftest desktopkeys-live: the real thing. With ⌃ and ⌘ held down, as when ⌃⌘→ is pressed, the handler gets the
// arrow and swipes; the window server must then show the next desktop to the right, and ⌃⌘← must take it back. Toward
// the left first when there's nothing to the right. Each way it must slide, not jump: the new Space counts only as the
// slide ends, and with Screen Recording already allowed, a recording of the screen must show the desktops part way
// across in many frames. Back where it started, at an end, a press toward that end must make no swipe and stay; and
// ⌃⌘→ then ⌃⌘← in quick succession must end back where it started. It switches desktops and posts keys, so it waits
// for an idle Mac; with one desktop and no full-screen app there's nowhere to go, and it says so.
extension DesktopKeys {
    static func liveSelfTestReport() -> String {
        guard AX.isTrusted else { return "skipped: accessibility not trusted" }
        guard (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
            return "skipped: the screen is locked"
        }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle >= 20 else { return "skipped: the Mac was in use \(Int(idle)) s ago; run it after 20 s without typing or the mouse" }
        guard let row = Desktops.row() else { return "skipped: the window server's list of Spaces can't be read" }
        guard row.spaces.count > 1 else { return "skipped: this screen has one desktop and no full-screen app, so there's nowhere to move" }
        let start = row.spaces[row.index]
        let there: Direction = row.index + 1 < row.spaces.count ? .right : .left
        let back: Direction = there == .right ? .left : .right
        let neighbour = row.spaces[row.index + (there == .right ? 1 : -1)]
        func current() -> UInt64? { Desktops.row().map { $0.spaces[$0.index] } }
        func number(_ space: UInt64?) -> String { space.flatMap { row.spaces.firstIndex(of: $0) }.map { "\($0 + 1)" } ?? "?" }

        var lines = ["note: \(row.spaces.count) Spaces on the menu bar's screen, starting on number \(row.index + 1); "
                     + "natural scrolling \(DesktopSwipe.naturalScrolling() ? "on" : "off")"]
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }
        func pump(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        // Milliseconds until the condition held, nil if it didn't within the time.
        func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Int? {
            let begin = Date()
            while -begin.timeIntervalSinceNow < seconds {
                if condition() { return Int(-begin.timeIntervalSinceNow * 1000) }
                pump(0.02)
            }
            return condition() ? Int(seconds * 1000) : nil
        }
        let source = CGEventSource(stateID: .hidSystemState)
        func modifier(_ key: Int, _ flags: CGEventFlags) {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true)
            event?.type = .flagsChanged
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
        let control = CGEventFlags(rawValue: Modifiers.control | 0x01)
        let controlCommand = CGEventFlags(rawValue: control.rawValue | Modifiers.command | 0x08)

        let handler = DesktopKeys()
        handler.isEnabled = true
        var outcomes: [Desktops.Outcome] = []
        var moves: [CFTimeInterval] = []
        handler.onMove = {
            moves.append(CACurrentMediaTime())
            outcomes.append(Desktops.move($0))
        }
        // ⌃⌘ held, the arrow through the handler, ⌃⌘ let go. True when the handler swallowed the arrow.
        func press(_ direction: Direction, pause: TimeInterval = 0.05) -> Bool {
            let arrow = direction == .left ? kVK_LeftArrow : kVK_RightArrow
            modifier(kVK_Control, control)
            modifier(kVK_Command, controlCommand)
            pump(pause)
            var swallowed = true
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(arrow), keyDown: down)!
                event.flags = CGEventFlags(rawValue: controlCommand.rawValue | Modifiers.arrowKey)
                swallowed = handler.handle(down ? .keyDown : .keyUp, event) == nil && swallowed
                pump(pause)
            }
            modifier(kVK_Command, control)
            modifier(kVK_Control, [])
            return swallowed
        }
        func menuBar() -> String {
            let owner = NSWorkspace.shared.menuBarOwningApplication?.localizedName ?? "none"
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
            return "menu bar \(owner), front \(front)"
        }

        let recorder = DesktopSlideRecorder.start(pump: pump)
        lines.append("note: " + (recorder != nil ? "recording the screen to see the slide"
                                 : "Screen Recording isn't allowed (or wouldn't start), so only the window server's timing shows the slide"))
        defer { recorder?.stop(pump: pump) }
        // The slide that the last move started, from the last frame before it to the one at `settled`: how far across
        // each frame in between was.
        func slid(settled: CFTimeInterval) -> [(ms: Int, at: Double, misfit: Double)]? {
            guard let recorder, let began = moves.last else { return nil }
            let frames = recorder.recorded(), size = recorder.size
            guard let before = frames.last(where: { $0.time < began }), let after = frames.last(where: { $0.time <= settled }) else { return nil }
            return frames.filter { $0.time >= began && $0.time < settled }.map { frame in
                let p = DesktopSlideRecorder.position(frame.luma, before: before.luma, after: after.luma, width: size.width, height: size.height)
                return (Int((frame.time - began) * 1000), p.at, p.misfit)
            }
        }
        // From the move to the window server's new Space; then, in the recording, the frames part way across.
        func checkSlide(_ way: String, arrivedAt: CFTimeInterval?) {
            guard let began = moves.last, let arrivedAt else { return }
            let ms = Int((arrivedAt - began) * 1000)
            check(ms >= 200, "\(way): it slides: the window server takes the new Space only as the slide ends, \(ms) ms after the press "
                  + "(at once, with no slide, it reads about 100 ms here, as long as the press itself takes)")
            guard let path = slid(settled: CACurrentMediaTime()) else { return }
            let between = path.filter { $0.at > 0.1 && $0.at < 0.9 }
            let span = (between.last?.ms ?? 0) - (between.first?.ms ?? 0)
            let onward = zip(between, between.dropFirst()).allSatisfy { $1.at >= $0.at - 0.03 }
            check(between.count >= 6 && span >= 150 && onward,
                  "\(way): and on the screen: \(between.count) frames part way across over \(span) ms, each as far or further ("
                  + path.prefix(32).map { "\($0.ms):\(Int(($0.at * 100).rounded()))%" }.joined(separator: " ") + ")")
        }

        lines.append("note: before: \(menuBar())")
        check(press(there), "⌃⌘\(there.arrow) is swallowed")
        var arrivedAt: CFTimeInterval?
        let arrived = waitFor(3) { current() == neighbour && { arrivedAt = CACurrentMediaTime(); return true }() }
        check(arrived != nil, "⌃⌘\(there.arrow) shows the Space to the \(there), number \(number(neighbour))"
              + (arrived.map { ", after \($0) ms" } ?? "; still on number \(number(current())) after 3 s"))
        check(outcomes.last == .moved(to: row.spaces.firstIndex(of: neighbour)!, of: row.spaces.count), "and says so (\(outcomes))")
        pump(1)
        checkSlide("there", arrivedAt: arrivedAt)
        let thereFrame = recorder?.recorded().last
        lines.append("note: there: \(menuBar())")
        if arrived != nil {
            check(press(back), "⌃⌘\(back.arrow) is swallowed")
            arrivedAt = nil
            let returned = waitFor(3) { current() == start && { arrivedAt = CACurrentMediaTime(); return true }() }
            check(returned != nil, "⌃⌘\(back.arrow) goes back to number \(row.index + 1)" + (returned.map { ", after \($0) ms" } ?? "; not back after 3 s"))
            pump(1.2)
            checkSlide("back", arrivedAt: arrivedAt)
            lines.append("note: back: \(menuBar())")
            let end: Direction? = row.index == 0 ? .left : row.index == row.spaces.count - 1 ? .right : nil
            if let end, current() == start {
                outcomes = []
                check(press(end), "at the \(end) end, ⌃⌘\(end.arrow) is swallowed")
                pump(1)
                check(outcomes == [.atEnd] && current() == start, "makes no swipe and stays on number \(row.index + 1) (\(outcomes))")
            }
            if current() == start {
                outcomes = []
                moves = []
                let pressed = press(there, pause: 0.01) && press(back, pause: 0.01)
                let gap = moves.count == 2 ? Int((moves[1] - moves[0]) * 1000) : -1
                var wentThere = false
                let until = Date(timeIntervalSinceNow: 2)
                while Date() < until {
                    if current() == neighbour { wentThere = true }
                    pump(0.01)
                }
                pump(0.5)
                let ended = current()
                check(pressed && outcomes == [.moved(to: row.spaces.firstIndex(of: neighbour)!, of: row.spaces.count), .moved(to: row.index, of: row.spaces.count)],
                      "⌃⌘\(there.arrow) then ⌃⌘\(back.arrow) \(gap) ms apart: both taken, there and back (\(outcomes))")
                check(ended == start && wentThere, "the second slide waits for the first: it went to number \(number(neighbour)) "
                      + "\(wentThere ? "and" : "NEVER, but") ended back on number \(number(ended))")
                if let recorder, let first = moves.first, let thereFrame {
                    let frames = recorder.recorded(), size = recorder.size
                    if let before = frames.last(where: { $0.time < first }), let last = frames.last {
                        func across(_ frame: DesktopSlideRecorder.Frame) -> (at: Double, misfit: Double) {
                            DesktopSlideRecorder.position(frame.luma, before: before.luma, after: thereFrame.luma, width: size.width, height: size.height)
                        }
                        let furthest = frames.filter { $0.time >= first }.map { across($0).at }.max() ?? 0
                        let end = across(last)
                        check(furthest >= 0.9 && end.at < 0.05 && end.misfit < 3,
                              "and the screen shows it: \(Int(furthest * 100))% across at most, then back, not stuck part way "
                              + "(\(Int(end.at * 100))%, misfit \(String(format: "%.1f", end.misfit)))")
                    }
                }
            }
        }
        if current() != start { lines.append("note: left on another Space; press ⌃⌘\(back.arrow) or swipe to get back") }
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
