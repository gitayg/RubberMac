import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    let lockWarning: LockWarning
    private let hotKeys = HotKeys()
    private let altTab = AltTabRemap(switcher: WindowSwitcher())
    private let clipboard = ClipboardKeys()
    private let windowKeys = WindowKeys()
    private let desktopKeys = DesktopKeys()
    let desktopName = DesktopNameWatcher()
    let dockDimmer = DockDimmer()
    let dockMover = DockMover()
    let desktopBar = DesktopBar()
    // Where each app is, read once for both the Dock's grouping and its fences.
    let dockPlaces = DockPlaces()
    let dockGrouper = DockGrouper()
    var desktopRenaming = DesktopRenaming()
    let desktopsWatcher = DesktopsPageWatcher()
    var dockArranger = DockArranger()
    private let textNav = TextNavKeys()
    private let minimizeAll = MinimizeAllKeys()
    private let spotlight = SpotlightKeys()
    private let inputSwitch = InputSwitchKeys()
    let finderPaste = FinderPathPaste()
    let finderTrash = FinderTrashKey()
    private let padKeys = WritingPadKeys()
    private let dockPicker = DockWindowPicker()
    private let secureInputKeys = SecureInputKeys()
    // spotlight and inputSwitch go first: they must see keys a later handler swallows. spotlight takes only ⌘R, held
    // with nothing else, when inputSwitch's Alt-Shift can't be under way; inputSwitch only watches. finderPaste comes
    // after clipboard, so a Ctrl-V reaches it as ⌘V. secureInputKeys, before them all, only watches ⌘, Ctrl and Alt.
    private lazy var keyboardTap = EventTap(name: "keyboard", types: [.keyDown, .keyUp, .flagsChanged],
                                            location: .cghidEventTap, ownThread: true,
                                            handlers: secureInputKeys.watching([spotlight, inputSwitch, InputPerApp.shared.keys, dockPicker.keys, padKeys, windowKeys, desktopKeys, minimizeAll, altTab, clipboard, finderPaste, finderTrash, textNav, SpotlightFilter.shared.keys]))
    let finderBar = FinderAddressBar()
    private let fullScreenDock = FullScreenDock()
    // dockMover's handlers go before dockPicker's: what they hand on to the Dock reaches the picker as a fresh press.
    private lazy var pointerTap = EventTap(name: "pointer", types: [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged],
                                           location: .cgSessionEventTap, ownThread: true,
                                           handlers: [fullScreenDock, dockMover.clicks, dockMover.drags, dockPicker.clicks])
    private let wheelDrag = WheelDragScroll()
    private let wheelSpeed = WheelSpeed()
    let mice = MouseProfiles()
    // At session level, so it also sees scrolling that mouse drivers like Logi Options+ post themselves.
    private lazy var mouseTap = EventTap(name: "mouse", types: [.scrollWheel, .otherMouseDown, .otherMouseUp, .otherMouseDragged],
                                         location: .cgSessionEventTap, handlers: [wheelDrag, WheelStyle.shared.handler, wheelSpeed])
    let brightness = Brightness()
    let layouts = LayoutKeeper()
    let updater = Updater()
    private let cameraMarker = CameraMarker()
    private let writing = WritingAssistant()
    let eyeCamera = EyeCamera()
    let eyePreview = EyePreview()
    let eyeSwatches = EyeColorSwatches()
    let fontApps = FontAppIcons()
    private var iconEyeColor: String?
    private var iconSecureInput: String?
    var statusItem: NSStatusItem!
    var sliders: [BrightnessSliderView] = []
    let settingsPanel = SettingsPanel()
    // Each starts itself and keeps its own settings, taps and windows.
    private let features: [Feature] = [StartMenu.shared, LevelOverlay.shared, BackgroundDimmer.shared, InputPerApp.shared, DockScreen.shared,
                                       WheelStyle.shared, WindowReset.shared, OpenOnScreen.shared, ScreenResolution.shared,
                                       SpotlightFilter.shared, ExtraScreen.shared]
    // The last reading of Finder control and when the permissions were last read, for the Permissions page.
    var finderState: PermissionCheck.FinderState?
    var permissionsChecked: Date?
    var lastPermissionLine = ""
    // Whether the separate camrelay app is running, read when the Eye Color Camera page is shown rather than each render.
    var eyeSeparateApp = false
    // Why the last Paste on the Extra Screen page didn't help.
    var extraScreenNoteProblem: String?

    init(lockWarning: LockWarning) {
        self.lockWarning = lockWarning
    }

    func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = StatusIcon.image()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleSettingsPanel)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpStatusItem()
        setUpSettingsPanel()
        eyeCamera.onChange = { [weak self] in
            self?.updateStatusIcon()
            self?.updateEyePreview()
            if self?.settingsPanel.shown == Self.eyeCameraPageID { self?.settingsPanel.reloadIfShown() }
        }
        eyePreview.onChange = { [weak self] in
            if self?.settingsPanel.shown == Self.eyeCameraPageID { self?.settingsPanel.reloadIfShown() }
        }

        layouts.onSettled = { ExtraScreen.shared.screensSettled() }
        ExtraScreen.shared.onChange = { [weak self] in
            if self?.settingsPanel.shown == Self.extraScreenPageID { self?.settingsPanel.reloadIfShown() }
        }

        log("accessibility: \(AX.isTrusted ? "granted" : "not granted")")
        lockWarning.start()
        if let added = try? BundledFont.completeEarlierInstall() { log("font: \(BundledFont.monoFamily) added beside Next, \(added.copied) faces copied") }
        FontTargets.applyPending()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            FontTargets.applyPending()
            self?.settingsPanel.reloadIfShown()
        }
        applyHotKeys()
        windowKeys.isEnabled = Settings.snapEnabled
        windowKeys.keys = Settings.snapKeys
        windowKeys.grid = Settings.snapGrid
        altTab.mode = Settings.altTabMode
        altTab.commandTab = Settings.commandTabWindows
        clipboard.isEnabled = Settings.clipboardKeysEnabled
        textNav.isEnabled = Settings.textNavEnabled
        minimizeAll.isEnabled = Settings.minimizeAllEnabled
        desktopKeys.isEnabled = Settings.desktopKeysEnabled
        desktopName.isEnabled = Settings.desktopNameEnabled
        dockDimmer.isEnabled = Settings.dockDimEnabled
        desktopBar.places = dockPlaces
        desktopBar.isEnabled = Settings.desktopBarEnabled
        spotlight.searchKeyEnabled = Settings.spotlightSearchKeyEnabled
        spotlight.appsKeyEnabled = Settings.spotlightAppsKeyEnabled
        let spotlightApps = spotlight.onApps
        spotlight.onApps = { StartMenu.shared.isEnabled ? StartMenu.shared.toggle() : spotlightApps() }
        setUpSecureInputNotice()
        inputSwitch.isEnabled = Settings.inputSwitchEnabled
        finderPaste.isEnabled = Settings.finderPathPasteEnabled
        finderTrash.isEnabled = Settings.finderTrashKeyEnabled
        finderBar.isEnabled = Settings.finderAddressBarEnabled
        padKeys.isEnabled = Settings.writingPadEnabled
        padKeys.onPress = { [writing] in writing.toggle() }
        dockPicker.isEnabled = Settings.dockWindowMenuEnabled
        keyboardTap.update()
        fullScreenDock.isEnabled = Settings.fullScreenDockEnabled
        dockMover.isEnabled = Settings.dockMoveEnabled
        pointerTap.update()
        dockGrouper.places = dockPlaces
        dockGrouper.isBusy = { [dockMover, dockPicker] in
            dockMover.menu.isOpen.load(ordering: .relaxed) || dockMover.session.isDragging || dockPicker.isShown
        }
        dockGrouper.setEnabled(Settings.dockGroupEnabled)
        dockArranger.grouping = { Settings.dockGroupEnabled }
        dockArranger.addedWhileOpen = { [dockGrouper] in dockGrouper.memory.added }
        dockArranger.endGrouping = { [weak self] in
            Settings.dockGroupEnabled = false
            self?.dockGrouper.endForPutBack()
        }
        wheelDrag.isEnabled = Settings.wheelDragScrollEnabled
        mice.onChange = { [weak self] in self?.applyWheelSpeed() }
        mice.start()
        applyWheelSpeed()
        layouts.isEnabled = Settings.layoutsEnabled
        features.forEach { $0.start() }
        brightness.refresh { [brightness] in
            let hardware = brightness.displays.filter(\.hardware).count
            log("brightness: \(brightness.displays.count) screens, \(hardware) on DDC, the rest software")
        }
        // After launch has finished, since the question waits for an answer.
        DispatchQueue.main.async { [weak self] in self?.askForPermissionsDue() }
        if Settings.writingPadEnabled && ScreenText.hasPermission { ScreenText.warmUp() }
        updater.start()
        if Settings.eyeCameraAtLaunch && EyeCamera.isAvailable { eyeCamera.start() }

        // Posted when any app's Accessibility permission changes; start the keyboard tap once granted.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.accessibility.api"),
                                                            object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self?.restartTaps()
                self?.askForScreenRecordingIfDue()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.brightness.refresh { self?.settingsPanel.reloadIfShown() }
        }
    }

    /// Shows the eye colour as a dot on the menu-bar icon while the Eye Color Camera is on, and a "!" while Secure
    /// Input hides the keys.
    private func updateStatusIcon() {
        let shown = eyeCamera.isOn ? eyeCamera.color : nil
        let blocked = SecureInputMonitor.shared.notice.map { _ in SecureInputMonitor.shared.holder?.displayName ?? "an app" }
        guard shown != iconEyeColor || blocked != iconSecureInput else { return }
        iconEyeColor = shown
        iconSecureInput = blocked
        let color = shown.flatMap(EyeCamera.rgb(for:)).map { NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) }
        statusItem.button?.image = StatusIcon.image(eyeColor: color, secureInputHolder: blocked)
        statusItem.button?.toolTip = SecureInputMonitor.shared.notice?.hoverText
    }

    private func setUpSecureInputNotice() {
        SecureInputMonitor.shared.isWatching = { [weak self] in self?.keyboardTap.isRunning == true }
        SecureInputMonitor.shared.onChange = { [weak self] in
            self?.updateStatusIcon()
            self?.settingsPanel.reloadIfShown()
        }
        // The notice says it once per episode instead of a line for each ⌘ press.
        spotlight.onAppsUnseen = { SecureInputMonitor.shared.noteOn() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        eyeCamera.shutdown()
        ExtraScreen.shared.saveWindows()
    }

    // Starts whichever taps are wanted but aren't running, as they can't start until Accessibility is on.
    func restartTaps() {
        keyboardTap.update()
        mouseTap.update()
        pointerTap.update()
        finderBar.refresh(.window)
        features.forEach { $0.restartTaps() }
    }

    var needsAccess: Bool {
        (Settings.snapEnabled || Settings.altTabMode != .off || Settings.clipboardKeysEnabled
            || Settings.textNavEnabled || Settings.minimizeAllEnabled || Settings.desktopKeysEnabled || Settings.spotlightSearchKeyEnabled || Settings.spotlightAppsKeyEnabled || Settings.inputSwitchEnabled || Settings.finderPathPasteEnabled || Settings.finderTrashKeyEnabled
            || Settings.finderAddressBarEnabled || Settings.fullScreenDockEnabled || Settings.dockWindowMenuEnabled || Settings.dockMoveEnabled || Settings.writingPadEnabled || Settings.layoutsEnabled || Settings.wheelDragScrollEnabled || mice.wheelSpeed != 1
            || features.contains { $0.wantsAccess }) && !AX.isTrusted
    }

    // MARK: Actions

    @objc func showClock() {
        let saver = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        NSWorkspace.shared.openApplication(at: saver, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func toggleWarn() {
        Settings.warnEnabled.toggle()
        lockWarning.refresh()
    }

    @objc func setWarnSeconds(_ sender: NSMenuItem) {
        Settings.warnSeconds = sender.tag
        lockWarning.refresh()
    }

    @objc func toggleDim() {
        Settings.dimEnabled.toggle()
        lockWarning.refresh()
    }

    @objc func toggleLockKey() {
        Settings.lockKeyEnabled.toggle()
        applyHotKeys()
    }

    func toggleFontTarget(_ id: String) {
        let problem = FontTargets.toggle(id)
        settingsPanel.reloadIfShown()
        guard let problem else { return }
        let alert = NSAlert()
        alert.messageText = problem
        alert.runModal()
    }

    @objc func toggleBundledFont() {
        let turningOn = !BundledFont.isInstalled()
        if !turningOn { FontTargets.turnAllOff() }
        do {
            let outcome = turningOn ? try BundledFont.install() : try BundledFont.remove()
            log("font: \(BundledFont.family) \(turningOn ? "on, \(outcome.copied) faces copied" : "off, \(outcome.removed) faces removed")"
                + (outcome.leftAlone.isEmpty ? "" : ", \(outcome.leftAlone.count) other file(s) of the same name left alone"))
        } catch {
            log("font: couldn't turn \(BundledFont.family) \(turningOn ? "on" : "off") (error \((error as NSError).code))")
        }
        settingsPanel.reloadIfShown()
    }

    @objc func toggleBrightnessKeys() {
        Settings.brightnessKeysEnabled.toggle()
        applyHotKeys()
    }

    @objc func toggleSnap() {
        Settings.snapEnabled.toggle()
        windowKeys.isEnabled = Settings.snapEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func setSnapKeys(_ sender: NSMenuItem) {
        Settings.snapKeys = SnapKeys.allCases[sender.tag]
        windowKeys.keys = Settings.snapKeys
    }

    @objc func setSnapGrid(_ sender: NSMenuItem) {
        Settings.snapGrid = Settings.snapGridChoices[sender.tag]
        windowKeys.grid = Settings.snapGrid
    }

    // Turning it on with nothing marked yet asks where the camera is first; marking turns it on.
    @objc func toggleCameraAvoid() {
        guard Settings.cameraAvoid || Settings.cameraArea != nil else { markCamera(); return }
        Settings.cameraAvoid.toggle()
    }

    @objc func markCamera() {
        let current = Settings.cameraArea.flatMap { camera in WindowSnapper.screen(of: camera).map { camera.box(on: $0.frame) } }
        cameraMarker.show(current: current) { marked in
            guard let marked, let id = marked.screen.displayID else { return }
            let camera = CameraArea(display: CameraArea.key(of: id), name: marked.screen.localizedName,
                                    box: marked.box, on: marked.screen.frame)
            Settings.cameraArea = camera
            Settings.cameraAvoid = true
            log("camera: marked on \(camera.name), x \(camera.x) y \(camera.y) width \(camera.width) height \(camera.height) of the screen")
        }
    }

    @objc func toggleFullScreenDock() {
        Settings.fullScreenDockEnabled.toggle()
        fullScreenDock.isEnabled = Settings.fullScreenDockEnabled
        pointerTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleDockWindowMenu() {
        Settings.dockWindowMenuEnabled.toggle()
        dockPicker.isEnabled = Settings.dockWindowMenuEnabled
        keyboardTap.update()
        pointerTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleDockMove() {
        Settings.dockMoveEnabled.toggle()
        dockMover.isEnabled = Settings.dockMoveEnabled
        pointerTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleMinimizeAll() {
        Settings.minimizeAllEnabled.toggle()
        minimizeAll.isEnabled = Settings.minimizeAllEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleDesktopKeys() {
        Settings.desktopKeysEnabled.toggle()
        desktopKeys.isEnabled = Settings.desktopKeysEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleSpotlightSearchKey() {
        Settings.spotlightSearchKeyEnabled.toggle()
        spotlight.searchKeyEnabled = Settings.spotlightSearchKeyEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleSpotlightAppsKey() {
        Settings.spotlightAppsKeyEnabled.toggle()
        spotlight.appsKeyEnabled = Settings.spotlightAppsKeyEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleTextNav() {
        Settings.textNavEnabled.toggle()
        textNav.isEnabled = Settings.textNavEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleInputSwitch() {
        Settings.inputSwitchEnabled.toggle()
        inputSwitch.isEnabled = Settings.inputSwitchEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    private func applyWheelSpeed() {
        wheelSpeed.multiplier = mice.wheelSpeed
        mouseTap.update()
    }

    @objc func toggleWheelDrag() {
        Settings.wheelDragScrollEnabled.toggle()
        wheelDrag.isEnabled = Settings.wheelDragScrollEnabled
        mouseTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func setAltTabMode(_ sender: NSMenuItem) {
        Settings.altTabMode = AltTabMode.allCases[sender.tag]
        altTab.mode = Settings.altTabMode
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleCommandTab() {
        Settings.commandTabWindows.toggle()
        altTab.commandTab = Settings.commandTabWindows
    }

    @objc func toggleClipboardKeys() {
        Settings.clipboardKeysEnabled.toggle()
        clipboard.isEnabled = Settings.clipboardKeysEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleFinderPaste() {
        Settings.finderPathPasteEnabled.toggle()
        finderPaste.isEnabled = Settings.finderPathPasteEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleFinderTrash() {
        Settings.finderTrashKeyEnabled.toggle()
        finderTrash.isEnabled = Settings.finderTrashKeyEnabled
        keyboardTap.update()
        if needsAccess { AX.requestAccess() }
    }

    @objc func toggleFinderBar() {
        Settings.finderAddressBarEnabled.toggle()
        finderBar.isEnabled = Settings.finderAddressBarEnabled
        if needsAccess { AX.requestAccess() }
    }

    // Once refused, the system doesn't ask again; the switch is under Automation in System Settings.
    @objc func allowFinderControl() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }

    @objc func toggleWritingPad() {
        Settings.writingPadEnabled.toggle()
        padKeys.isEnabled = Settings.writingPadEnabled
        keyboardTap.update()
        applyHotKeys()
    }

    // The request puts RubberMAC in the list; the switch itself is only in System Settings.
    @objc func allowScreenReading() {
        Settings.screenRecordingAsked = true
        guard PermissionRequest.screenRecording.ask() else { return }
        ScreenText.requestPermission()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    private func askForPermissionsDue() {
        if needsAccess {
            if PermissionRequest.accessibility.ask() { AX.requestAccess() }
        } else {
            askForScreenRecordingIfDue()
        }
    }

    // Once, unprompted, and after Accessibility so that the two questions don't pile up. The panel still offers it.
    private func askForScreenRecordingIfDue() {
        guard PermissionRequest.screenRecordingDue(hasPermission: ScreenText.hasPermission,
                                                   alreadyAsked: Settings.screenRecordingAsked,
                                                   accessibilityDone: !needsAccess) else { return }
        allowScreenReading()
    }

    @objc func openReplies() {
        try? FileManager.default.createDirectory(at: ReplyStore.folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(ReplyStore.folder)
    }

    @objc func toggleEyeCamera() {
        eyeCamera.toggle()
    }

    @objc func setEyeStrength(_ sender: NSMenuItem) {
        guard EyeCamera.strengths.indices.contains(sender.tag) else { return }
        eyeCamera.setStrength(EyeCamera.strengths[sender.tag])
    }

    @objc func setEyeCamera(_ sender: NSMenuItem) {
        eyeCamera.setCamera(sender.tag)
    }

    @objc func refreshEyeCameras() {
        eyeCamera.refreshCameras()
    }

    @objc func toggleEyeCameraAtLaunch() {
        Settings.eyeCameraAtLaunch.toggle()
    }

    @objc func showEyeCameraError() {
        guard let message = eyeCamera.errorMessage else { return }
        let alert = NSAlert()
        alert.messageText = "Eye Color Camera"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // macOS asks once; the answer starts the preview or leaves the button to open System Settings.
    @objc func showEyePreview() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
            DispatchQueue.main.async {
                self?.settingsPanel.reloadIfShown()
                self?.updateEyePreview()
            }
        }
    }

    @objc func allowEyePreviewCamera() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
    }

    @objc func quitSeparateCamrelay() {
        EyeCamera.quitSeparateApp()
    }

    @objc func openOBSDownload() {
        NSWorkspace.shared.open(EyeCamera.obsURL)
    }

    @objc func toggleLayouts() {
        Settings.layoutsEnabled.toggle()
        layouts.isEnabled = Settings.layoutsEnabled
        if needsAccess { AX.requestAccess() }
    }

    @objc func saveLayout() {
        layouts.saveNow()
    }

    @objc func restoreLayout() {
        layouts.restoreNow()
    }

    @objc func checkForUpdates() {
        updater.check(manual: true)
    }

    @objc func installUpdate() {
        if case .available(let release) = updater.state { updater.install(release) }
    }

    @objc func toggleAutoUpdate() {
        Settings.autoUpdate.toggle()
        if Settings.autoUpdate, case .available(let release) = updater.state { updater.install(release) }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func applyHotKeys() {
        hotKeys.unregisterAll()
        if Settings.brightnessKeysEnabled {
            let modifiers = controlKey | optionKey | cmdKey
            hotKeys.register(keyCode: kVK_UpArrow, modifiers: modifiers) { [brightness] in brightness.stepAll(1) }
            hotKeys.register(keyCode: kVK_DownArrow, modifiers: modifiers) { [brightness] in brightness.stepAll(-1) }
        }
        if Settings.writingPadEnabled {
            hotKeys.register(keyCode: kVK_Space, modifiers: cmdKey | shiftKey) { [writing] in writing.toggle() }
        }
        if Settings.lockKeyEnabled {
            hotKeys.register(keyCode: kVK_ANSI_L, modifiers: cmdKey) { ScreenLock.lock() }
        }
    }
}
