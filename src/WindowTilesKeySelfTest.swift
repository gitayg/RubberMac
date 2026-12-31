import AppKit
import Carbon.HIToolbox

// The part of --selftest windowtiles about ⌃⌘T. The events are handed to the handler, never posted.
enum WindowTilesKeySelfTest {
    static func checks(_ check: WindowTilesSelfTest.Check) {
        let controlCommand = Modifiers.control | Modifiers.command, editor = "com.apple.TextEdit"
        func takes(_ flags: UInt64, _ app: String? = editor, key: Int = kVK_ANSI_T) -> Bool { WindowTilesKeys.takes(keyCode: key, flags: flags, app: app) }
        check(takes(controlCommand) && takes(controlCommand | 0x01 | 0x08) && takes(controlCommand | 0x2000 | 0x10)
              && takes(controlCommand | CGEventFlags.maskAlphaShift.rawValue) && takes(controlCommand, nil),
              "⌃⌘T is taken, with either ⌃ and ⌘, with Caps Lock on and with the front app not known yet")
        let others: [(String, Bool)] = [("⌘T", takes(Modifiers.command)), ("⌃T", takes(Modifiers.control)), ("T", takes(0)),
                                        ("⌃⌥⌘T", takes(controlCommand | Modifiers.option)), ("⌃⌘⇧T", takes(controlCommand | Modifiers.shift)),
                                        ("⌃⌘R", takes(controlCommand, key: kVK_ANSI_R)), ("⌃⌘F", takes(controlCommand, key: kVK_ANSI_F)), ("⌃⌘←", takes(controlCommand, key: kVK_LeftArrow))]
        check(!others.contains(where: \.1), "left alone: \(others.map(\.0).joined(separator: ", "))"
              + (others.contains(where: \.1) ? "; taken: " + others.filter(\.1).map(\.0).joined(separator: ", ") : ""))
        let taken = AppLists.remote.filter { takes(controlCommand, $0) }
        check(taken.isEmpty, "all \(AppLists.remote.count) remote desktops and VMs keep it" + (taken.isEmpty ? "" : "; taken in: " + taken.sorted().joined(separator: ", ")))

        let keys = WindowTilesKeys()
        var presses = 0
        var front: String? = editor
        keys.onPress = { presses += 1 }
        keys.frontmost = { front }
        keys.isEnabled = true
        check(event(keys, true, controlCommand) == nil && event(keys, true, controlCommand, repeating: true) == nil && event(keys, false, 0) == nil,
              "its press, its repeats and its key-up are swallowed, even with ⌃⌘ let go first")
        pump()
        check(presses == 1, "held down, it's one press (\(presses))")
        check(event(keys, false, controlCommand) != nil && event(keys, true, controlCommand, repeating: true) != nil && event(keys, true, Modifiers.command) != nil
              && event(keys, false, Modifiers.command) != nil, "a repeat or key-up of a press that wasn't taken goes on, and so does ⌘T")
        _ = event(keys, true, controlCommand)
        check(event(keys, true, controlCommand, key: kVK_ANSI_S) != nil && event(keys, false, controlCommand, key: kVK_ANSI_S) != nil, "another key pressed meanwhile goes on")
        keys.tapWasDisabled()
        check(event(keys, false, controlCommand) != nil, "after the tap was switched off, a key-up from before goes on")
        pump()
        presses = 0
        front = "com.utmapp.UTM"
        check(event(keys, true, controlCommand) != nil && event(keys, false, controlCommand) != nil, "in a VM it goes to the VM")
        front = editor
        keys.isEnabled = false
        check(!keys.isActive && event(keys, true, controlCommand) != nil && event(keys, false, controlCommand) != nil, "switched off, it goes to the app")
        pump()
        check(presses == 0, "and nothing is arranged either time (\(presses))")
    }

    static func event(_ keys: WindowTilesKeys, _ down: Bool, _ flags: UInt64, key: Int = kVK_ANSI_T, repeating: Bool = false) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: CGKeyCode(key), keyDown: down) else { return nil }
        event.flags = CGEventFlags(rawValue: flags)
        if repeating { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return keys.handle(down ? .keyDown : .keyUp, event)
    }

    static func pump(_ seconds: TimeInterval = 0.05) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
}
