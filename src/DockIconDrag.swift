import AppKit
import Synchronization

// Dragging a running app's Dock icon up onto a desktop's fence moves the app to the desktop it's dropped on. A drag is
// never handed to the Dock and then taken from it midway (that can leave the Dock mid-drag, or have it remove or reorder
// the icon), so the press is held back until it's clear what it is: let go where it was, it's a click, and the Dock
// gets the press and the release; held still for holdTime, the Dock gets the press at once, so its own menu still opens;
// moved sideways (or down), the Dock gets the press and the moves, so the icon can still be reordered; moved up, with a
// drop target that comes up for it, RubberMAC keeps the whole drag, and the Dock sees none of it. What's handed on is
// marked, so it comes back through here untouched. Runs on the pointer tap's thread; the drag's own part runs on main.
final class DockIconDrag: TapHandler {
    var isEnabled = false
    var isActive: Bool { isEnabled }

    var offerAt: (CGPoint) -> DockMoveModel.Offer? = { _ in nil }
    // RubberMAC's menu is open: everything goes on to it.
    var isBusy: () -> Bool = { false }
    var post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    // Tap thread, at the first clear move up: whether the drop target comes up (and will be ended). Asks the main thread.
    var startDrop: () -> Bool = { DockIconDrag.askMain(timeout: DockIconDrag.answerTime) { DesktopDrop.target?.beginDrop() == true } }
    // Main queue: the drag RubberMAC keeps, its moves, and its end (where it was let go; nil when it was cut short).
    var onBegin: (DockMoveModel.Offer, CGPoint) -> Void = { _, _ in }
    var onMove: (CGPoint) -> Void = { _ in }
    var onEnd: (DockMoveModel.Offer, CGPoint?) -> Void = { _, _ in }

    // Marks what this hands on. Neither handler takes an event marked by anyone.
    static let marker: Int64 = 0x5354_4D4F_5645  // "STMOVE"
    // How long the main thread gets to say whether the bar comes up.
    static let answerTime: TimeInterval = 0.15

    enum Handling: Equatable { case click, hold, sideways, up, refused }

    private struct Held {
        let clickState: Int64
        let at: CGPoint
        let offer: DockMoveModel.Offer
        let press: Int
    }

    private enum State {
        case idle, passing
        case held(Held)
        case dragging(DockMoveModel.Offer)
    }

    private var state: State = .idle
    private var presses = 0
    // For the self-tests, from any thread: what each press came to, and how long a handed-on release took to come back
    // through the tap (what holding it back adds to a click).
    private let record = Mutex<(handled: [Handling], handedOn: UInt64?, delays: [Double])>(([], nil, []))

    var handled: [Handling] { record.withLock { $0.handled } }
    var replayDelays: [Double] { record.withLock { $0.delays } }

    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        // Only real presses: one marked by software (this hands on, and DockClicks hands on what it got from here) goes
        // through untouched, or the two would hand each other the same click forever.
        let mark = event.getIntegerValueField(.eventSourceUserData)
        guard mark == 0 else {
            if mark == Self.marker && type == .leftMouseUp { noteReplayed() }
            return event
        }
        switch (type, state) {
        case (.leftMouseDown, _):
            // Another press while one was going on (its release went past unseen): that one is over.
            if case .dragging(let offer) = state { DispatchQueue.main.async { [onEnd] in onEnd(offer, nil) } }
            state = .idle
            let modifiers = Modifiers.control | Modifiers.command | Modifiers.option | Modifiers.shift
            guard isEnabled, event.flags.rawValue & modifiers == 0, !isBusy(), let offer = offerAt(event.location) else { return event }
            presses += 1
            let press = presses
            state = .held(Held(clickState: event.getIntegerValueField(.mouseEventClickState), at: event.location, offer: offer, press: press))
            // On the thread handling events, so the press can't be let go of and handed on at once.
            RunLoop.current.add(Timer(timeInterval: DockMoveModel.holdTime, repeats: false) { [weak self] _ in
                self?.holdElapsed(press)
            }, forMode: .common)
            return nil
        case (.leftMouseDragged, .held(let held)):
            switch DockMoveModel.drag(from: held.at, to: event.location) {
            case .undecided:
                return nil
            case .sideways:
                handOn(held, then: event, as: .sideways)
                return nil
            case .up:
                guard startDrop() else {
                    handOn(held, then: event, as: .refused)
                    return nil
                }
                state = .dragging(held.offer)
                note(.up)
                let offer = held.offer, point = event.location
                DispatchQueue.main.async { [onBegin] in onBegin(offer, point) }
                return nil
            }
        case (.leftMouseDragged, .dragging):
            let point = event.location
            DispatchQueue.main.async { [onMove] in onMove(point) }
            return nil
        case (.leftMouseUp, .held(let held)):
            handOn(held, then: event, as: .click)
            state = .idle
            return nil
        case (.leftMouseUp, .dragging(let offer)):
            state = .idle
            let point = event.location
            DispatchQueue.main.async { [onEnd] in onEnd(offer, point) }
            return nil
        case (.leftMouseUp, .passing):
            state = .idle
            return event
        default:
            return event
        }
    }

    // A press the Dock never saw has nothing to hand on; a drag being kept ends without a drop.
    func tapWasDisabled() {
        if case .dragging(let offer) = state { DispatchQueue.main.async { [onEnd] in onEnd(offer, nil) } }
        state = .idle
    }

    private func holdElapsed(_ press: Int) {
        guard case .held(let held) = state, held.press == press else { return }
        post(Self.fresh(.leftMouseDown, at: held.at, clickState: held.clickState))
        state = .passing
        note(.hold)
    }

    // The press where it was made, then this event (a move, or the release), all marked. The press and the release are
    // made anew, as DockClicks makes them; a copy of the press, already through the tap once, is never posted again.
    private func handOn(_ held: Held, then event: CGEvent, as handling: Handling) {
        if handling == .click { record.withLock { $0.handedOn = mach_absolute_time() } }
        post(Self.fresh(.leftMouseDown, at: held.at, clickState: held.clickState))
        if event.type == .leftMouseUp {
            post(Self.fresh(.leftMouseUp, at: event.location, clickState: held.clickState))
        } else if let next = event.copy() {
            post(Self.marked(next))
        }
        state = .passing
        note(handling)
    }

    private func note(_ handling: Handling) {
        record.withLock { $0.handled.append(handling) }
    }

    private func noteReplayed() {
        record.withLock { record in
            guard let since = record.handedOn else { return }
            record.handedOn = nil
            var timebase = mach_timebase_info()
            mach_timebase_info(&timebase)
            record.delays.append(Double(mach_absolute_time() - since) * Double(timebase.numer) / Double(timebase.denom) / 1e6)
        }
    }

    private static func marked(_ event: CGEvent) -> CGEvent {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        return event
    }

    private static func fresh(_ type: CGEventType, at point: CGPoint, clickState: Int64) -> CGEvent {
        let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type,
                            mouseCursorPosition: point, mouseButton: .left)!
        event.setIntegerValueField(.mouseEventClickState, value: max(1, clickState))
        return marked(event)
    }

    // Tap thread: runs body on the main thread and waits for its answer, at most timeout; false when main is too busy to
    // answer by then, and body then never runs. Once main has started it, its answer is waited for, so a drop target that
    // came up is never left up.
    static func askMain(timeout: TimeInterval, _ body: @escaping () -> Bool) -> Bool {
        final class Ask: Sendable {
            // 0 waiting, 1 started on main, 2 given up on.
            let state = Mutex<(phase: Int, answer: Bool)>((0, false))
            let done = DispatchSemaphore(value: 0)
        }
        let ask = Ask()
        DispatchQueue.main.async {
            guard ask.state.withLock({ state -> Bool in
                guard state.phase == 0 else { return false }
                state.phase = 1
                return true
            }) else { return }
            let answer = body()
            ask.state.withLock { $0.answer = answer }
            ask.done.signal()
        }
        if ask.done.wait(timeout: .now() + timeout) == .success { return ask.state.withLock { $0.answer } }
        let gaveUp = ask.state.withLock { state -> Bool in
            guard state.phase == 0 else { return false }
            state.phase = 2
            return true
        }
        if gaveUp { return false }
        ask.done.wait()
        return ask.state.withLock { $0.answer }
    }
}

// The main thread's part of a drag RubberMAC keeps: a picture of the app's icon follows the pointer, the fence under it
// is marked, and a drop on a fence moves the app to that fence's desktop. Anywhere else, nothing happens. The bar is
// always let go of at the end.
final class DockDropSession {
    let ghost = DockDragGhost()
    var target: () -> DesktopDropTarget? = { DesktopDrop.target }
    var onDrop: (DockMoveModel.Offer, UInt64) -> Void = { _, _ in }
    private(set) var isDragging = false

    func begin(_ offer: DockMoveModel.Offer, at point: CGPoint) {
        isDragging = true
        ghost.show(NSWorkspace.shared.icon(forFile: offer.url.path), at: point)
        move(to: point)
    }

    func move(to point: CGPoint) {
        guard isDragging else { return }
        ghost.move(to: point)
        guard let target = target() else { return }
        target.markDrop(target.dropSpace(at: point))
    }

    func end(_ offer: DockMoveModel.Offer, at point: CGPoint?) {
        isDragging = false
        ghost.hide()
        guard let target = target() else { return }
        let space = point.flatMap(target.dropSpace(at:))
        target.markDrop(nil)
        target.endDrop()
        if let space { onDrop(offer, space) }
    }
}

// The app's icon under the pointer while it's dragged: never key, never clicked, never brings RubberMAC forward.
final class DockDragGhost {
    static let size: CGFloat = 64
    let panel: NSPanel
    private let image = NSImageView()

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0.85
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle, .transient]
        image.imageScaling = .scaleProportionallyUpOrDown
        image.frame = NSRect(x: 0, y: 0, width: Self.size, height: Self.size)
        panel.contentView = image
    }

    var isShown: Bool { panel.isVisible }

    // point in CGEvent coordinates (origin at the top left of the primary screen).
    func show(_ icon: NSImage, at point: CGPoint) {
        image.image = icon
        move(to: point)
        panel.orderFrontRegardless()
    }

    func move(to point: CGPoint) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        panel.setFrameOrigin(NSPoint(x: point.x - Self.size / 2, y: primaryHeight - point.y - Self.size / 2))
    }

    func hide() {
        panel.orderOut(nil)
    }
}
