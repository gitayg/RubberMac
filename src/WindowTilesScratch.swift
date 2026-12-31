import Foundation

// The app --selftest windowtiles-live arranges: an ordinary app of its own, built from this source with swiftc, so the
// test moves only windows it made. Each copy is told by files in its own folder: "windows" holds "<kind> x y width height"
// a line, in the Accessibility space, for the windows it opens with ("plain", "big", which won't go under 700 × 500,
// "fixed", "panel", "minimized"); "hang", put there later, holds how many seconds to stop answering. It never comes to
// the front, and quits once the test does.
enum WindowTilesScratch {
    static let bundleID = "app.rubbermac.selftest.windowtiles"
    static let name = "Tile Windows Test"
    static let smallest = CGSize(width: 700, height: 500)

    // nil once built and signed, else what went wrong.
    static func build(_ app: URL) -> String? {
        let folder = app.deletingLastPathComponent(), contents = app.appendingPathComponent("Contents")
        try? FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("main.swift")
        try? source.write(to: file, atomically: true, encoding: .utf8)
        let info: NSDictionary = ["CFBundleIdentifier": bundleID, "CFBundleName": name, "CFBundleExecutable": "WindowTilesTest",
                                  "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.0", "NSPrincipalClass": "NSApplication",
                                  "NSHighResolutionCapable": true]
        info.write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
        let compiled = WindowResetScratchApp.run("/usr/bin/swiftc", ["-Onone", "-module-cache-path", folder.appendingPathComponent("cache").path,
                                                                    "-o", contents.appendingPathComponent("MacOS/WindowTilesTest").path, file.path])
        if compiled != 0 { return "swiftc exited \(compiled)" }
        let signed = WindowResetScratchApp.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        return signed == 0 ? nil : "codesign exited \(signed)"
    }

    static let source = #"""
        import AppKit

        final class Scratch: NSObject, NSApplicationDelegate {
            let args = CommandLine.arguments
            var windows: [NSWindow] = []

            func argument(_ name: String) -> String {
                args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? ""
            }

            func applicationDidFinishLaunching(_ notification: Notification) {
                let folder = URL(fileURLWithPath: argument("--folder")), parent = Int32(argument("--parent")) ?? 0
                let lines = ((try? String(contentsOf: folder.appendingPathComponent("windows"), encoding: .utf8)) ?? "").split(separator: "\n")
                for (index, line) in lines.enumerated() { open(line.split(separator: " ").map(String.init), "\(argument("--name")) \(index + 1)") }
                let hang = folder.appendingPathComponent("hang")
                Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                    if kill(parent, 0) != 0 { exit(0) }
                    guard let text = try? String(contentsOf: hang, encoding: .utf8), let seconds = Double(text) else { return }
                    try? FileManager.default.removeItem(at: hang)
                    Thread.sleep(forTimeInterval: seconds)
                }
            }

            func open(_ parts: [String], _ title: String) {
                let numbers = parts.dropFirst().compactMap(Double.init)
                guard parts.count == 5, numbers.count == 4 else { return }
                let top = NSScreen.screens[0].frame.maxY
                let frame = NSRect(x: numbers[0], y: top - numbers[1] - numbers[3], width: numbers[2], height: numbers[3])
                let kind = parts[0]
                var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
                if kind != "fixed" { style.insert(.resizable) }
                let window = kind == "panel"
                    ? NSPanel(contentRect: frame, styleMask: [.titled, .closable, .utilityWindow, .resizable], backing: .buffered, defer: false)
                    : NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
                // At the ordinary level, so what it is keeps it out and not where it floats.
                (window as? NSPanel)?.isFloatingPanel = false
                (window as? NSPanel)?.hidesOnDeactivate = false
                window.isReleasedWhenClosed = false
                window.isRestorable = false
                window.tabbingMode = .disallowed
                window.title = title
                if kind == "big" { window.minSize = NSSize(width: 700, height: 500) }
                window.setFrame(frame, display: false)
                window.orderFront(nil)
                if kind == "minimized" { window.miniaturize(nil) }
                windows.append(window)
            }
        }

        let scratch = Scratch()
        NSApplication.shared.delegate = scratch
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.run()
        """#
}
