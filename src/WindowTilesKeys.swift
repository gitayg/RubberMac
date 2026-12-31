import AppKit
import Carbon.HIToolbox

// ⌃⌘T arranges the windows of the screen under the pointer. Remote desktops and VMs keep the keys.
final class WindowTilesKeys: TapHandler {
    var isEnabled = false
    var isActive: Bool { isEnabled }

    // Called on the main thread.
    var onPress: () -> Void = {}
    var frontmost: () -> String? = { Frontmost.bundleID }

    // Set once ⌃⌘T's key-down was taken, so its repeats and key-up are swallowed too, even if ⌃⌘ was let go first.
    private var taken = false

    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        guard isEnabled, type == .keyDown || type == .keyUp else { return event }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyUp || event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            guard taken, keyCode == kVK_ANSI_T else { return event }
            if type == .keyUp { taken = false }
            return nil
        }
        guard Self.takes(keyCode: keyCode, flags: event.flags.rawValue, app: frontmost()) else { return event }
        taken = true
        DispatchQueue.main.async { [onPress] in onPress() }
        return nil
    }

    func tapWasDisabled() {
        taken = false
    }

    // By key position, so it works with the keyboard set to another language.
    static func takes(keyCode: Int, flags: UInt64, app: String?) -> Bool {
        keyCode == kVK_ANSI_T && !AppLists.remote.contains(app ?? "")
            && flags & (Modifiers.control | Modifiers.command | Modifiers.option | Modifiers.shift) == Modifiers.control | Modifiers.command
    }
}
