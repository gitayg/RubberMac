import AppKit

// Tile Windows: arranges the open windows of a screen into the columns and rows chosen for it, when its Tile button or
// ⌃⌘T is pressed. Nothing runs by itself.
final class WindowTiles: Feature {
    static let shared = WindowTiles()

    // The system's side, swapped out by the self-test. arrange runs off the main thread.
    struct System {
        var isTrusted: () -> Bool = { AX.isTrusted }
        var askForAccess: () -> Void = AX.requestAccess
        var screens: () -> [WindowTileScreen] = WindowTileScreen.connected
        var pointer: () -> CGPoint = OpenOnScreenPlan.pointer
        var apps: () -> [WindowResetMover.App] = WindowResetMover.appsInUse
        var arrange: (Int, [ScreenArea], SnapGrid, [WindowResetMover.App]) -> WindowTilesOutcome = {
            WindowTilesMover.arrange(on: $0, of: $1, grid: $2, apps: $3)
        }
        var report: (String) -> Void = { log($0) }
    }

    var system = System()
    let keys = WindowTilesKeys()
    // What the last press did on each screen, for its row's note. For this session only.
    private(set) var notes: [CGDirectDisplayID: String] = [:]
    var onChange: () -> Void = {}
    private var arranging: Set<CGDirectDisplayID> = []
    private var rows: [CGDirectDisplayID: WindowTileRow] = [:]
    private lazy var tap = EventTap(name: "window tiles", types: [.keyDown, .keyUp], location: .cghidEventTap, ownThread: true, handlers: [keys])
    private var started = false

    init() {
        keys.onPress = { [weak self] in self?.arrangeUnderPointer() }
    }

    var wantsAccess: Bool { Settings.windowTilesKeyEnabled }

    func start() {
        started = true
        applyKey()
    }

    func restartTaps() {
        tap.update()
    }

    func applyKey() {
        keys.isEnabled = Settings.windowTilesKeyEnabled
        if started { tap.update() }
    }

    func arrangeUnderPointer() {
        let screens = system.screens()
        let plan = screens.map { OpenOnScreenPlan.Screen(key: $0.key, name: $0.name, frame: $0.area.frame, visible: $0.area.visible) }
        guard let index = OpenOnScreenPlan.screen(at: system.pointer(), plan) else { return }
        arrange(screens[index].id)
    }

    // A press while the same screen is still being arranged does nothing.
    func arrange(_ id: CGDirectDisplayID) {
        let screens = system.screens()
        guard let index = screens.firstIndex(where: { $0.id == id }), arranging.insert(id).inserted else { return }
        let screen = screens[index], grid = Settings.windowTileGrid(screen.key), apps = system.apps()
        DispatchQueue.global(qos: .userInitiated).async { [system] in
            let outcome = system.arrange(index, screens.map(\.area), grid, apps)
            DispatchQueue.main.async {
                self.arranging.remove(id)
                self.notes[id] = outcome.note
                system.report(outcome.logLine(screen: screen.name, grid: grid))
                self.onChange()
            }
        }
    }

    // The same view each time the page is built, so its popup or button keeps the keyboard.
    func row(for id: CGDirectDisplayID) -> WindowTileRow {
        let row = rows[id] ?? WindowTileRow()
        rows[id] = row
        return row
    }

    static func selfTestReport() -> String { WindowTilesSelfTest.report() }
    static func liveSelfTestReport() -> String { WindowTilesLiveSelfTest.report() }
}

struct WindowTileScreen {
    let id: CGDirectDisplayID
    // Vendor, model and serial, as CameraArea keys a screen.
    let key: String
    let name: String
    let area: ScreenArea

    static func connected() -> [WindowTileScreen] {
        zip(NSScreen.screens, WindowSnapper.screenAreas()).compactMap { screen, area in
            screen.displayID.map { WindowTileScreen(id: $0, key: CameraArea.key(of: $0), name: screen.localizedName, area: area) }
        }
    }
}
