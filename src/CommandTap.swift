import CoreGraphics

// ⌘ pressed and let go on its own, like a press of the Windows key, held at least `minimumHold`, so a quick ⌘ on the way
// to or from a ⌘ shortcut opens nothing. It counts only if ⌘ (either one) was the only modifier from press to release,
// with no key, click or scroll in between. The keyboard tap sees no mouse, and a key an earlier tap took never reaches
// it, so the system's own event counters are compared as well.
struct CommandTap {
    static let minimumHold: UInt64 = 500_000_000

    struct Counters: Equatable {
        var keyDowns: UInt32
        var clicks: UInt32
        var scrolls: UInt32
        // The scrolls RubberMAC's own mouse tap saw, which the system's count misses for some mice.
        var seen: UInt32 = 0

        static func now() -> Counters {
            func count(_ type: CGEventType) -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: type) }
            return Counters(keyDowns: count(.keyDown),
                            clicks: count(.leftMouseDown) &+ count(.rightMouseDown) &+ count(.otherMouseDown),
                            scrolls: count(.scrollWheel), seen: ScrollSeen.count)
        }
    }

    static func uptime() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    private var held: UInt64 = 0
    // The counters and the time when ⌘ went down on its own; nil once anything else happened.
    private var pressed: (counters: Counters, at: UInt64)?
    // Set on a release that was ⌘ alone but let go too soon: how long it was held, in ms.
    private(set) var tooShort: Int?

    // Feed every flagsChanged and keyDown; returns true on the release that ends a hold. The counters and the clock
    // are read only when ⌘ goes down alone and when it comes back up.
    mutating func feed(_ type: CGEventType, flags: UInt64, counters: () -> Counters, clock: () -> UInt64) -> Bool {
        tooShort = nil
        if type == .keyDown { pressed = nil }
        guard type == .flagsChanged else { return false }
        let now = flags & (Modifiers.control | Modifiers.command | Modifiers.option | Modifiers.shift)
        defer { held = now }
        switch now {
        case Modifiers.command:
            if held == 0 { pressed = (counters(), clock()) }
        case 0:
            defer { pressed = nil }
            guard let pressed, pressed.counters == counters() else { return false }
            let elapsed = clock() &- pressed.at
            guard elapsed >= Self.minimumHold else {
                tooShort = Int(elapsed / 1_000_000)
                return false
            }
            return true
        default:
            pressed = nil
        }
        return false
    }

    mutating func reset() {
        held = 0
        pressed = nil
        tooShort = nil
    }
}
