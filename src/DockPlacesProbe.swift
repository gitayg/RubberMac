import AppKit
import ApplicationServices

// --selftest axwindows [seconds]: read only. For 90 seconds unless told, once a second: every regular app's window list
// asked of Accessibility as SwitcherSource asks it (kAXWindowsAttribute, the same 0.25 s timeout), timed, with the error
// it gave; then the reading DockPlaces takes (DockArranger.reading, DockArrange.places, DockPlaces.unresolved), and for
// each app the window server has ordered-in normal-layer windows for, whether the reading gave it a place, and when it
// didn't, whether the reading would keep its last place (unresolved) or drop it. Meanwhile a DockPlaces of the test's
// own listens, and what each reading it hands out leaves out is noted. Nothing is written, moved, posted or brought
// forward, and nothing goes to ScreenTools.log.
enum DockPlacesProbe {
    private struct Stats {
        var name = ""
        var bundle: String?
        var calls = 0
        var errors: [Int32: Int] = [:]
        var ms: [Double] = []
        var withWindows = 0
        var noPlace = 0
        var dropped = 0
        var droppedAXFailed = 0
        var droppedReadNone = 0
        var failedPlaced = 0
        var attrsFailed = 0
        var droppedAttrsFailed = 0
        var attrsMs: [Double] = []
        var unread = 0
        var kept = 0
        var orderedIn: Set<Int> = []
        var onShowing: Set<Int> = []
    }

    static let timeout: Float = 0.25

    static func name(_ error: AXError) -> String {
        switch error {
        case .success: return "success"
        case .cannotComplete: return "cannotComplete"
        case .failure: return "failure"
        case .invalidUIElement: return "invalidUIElement"
        case .attributeUnsupported: return "attributeUnsupported"
        case .noValue: return "noValue"
        case .apiDisabled: return "apiDisabled"
        case .notImplemented: return "notImplemented"
        default: return "other"
        }
    }

    static func report(seconds: Int) -> String {
        var lines: [String] = []
        guard AX.isTrusted else { return "skipped: Accessibility isn't allowed for this copy" }
        let clock = { ProcessInfo.processInfo.systemUptime }
        let started = clock()
        func elapsed() -> Double { clock() - started }
        var stats: [pid_t: Stats] = [:]
        var timeline: [String] = []
        var samples = 0, nilReadings = 0, signatureChanges = 0
        var readMs: [Double] = []
        var lastSignature: [String]?
        var withWindowsEverySample: [pid_t: Int] = [:]

        // A DockPlaces of the test's own, as DockGrouper hears it.
        final class Owner {}
        let owner = Owner()
        let places = DockPlaces()
        var heard: [(t: Double, complete: Bool, placed: Set<String>)] = []
        places.listen(owner) { reading in heard.append((elapsed(), reading.complete, Set(reading.places.keys))) }

        for tick in 0..<seconds {
            let apps = SwitcherSource.regularApps()
            let bundles = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier) },
                                     uniquingKeysWith: { first, _ in first })
            let recent = Settings.focusHistory
            let pids = Set(apps.map(\.pid))

            // Each app's window list as SwitcherSource.entries asks for it, one app per thread as there.
            // Then each listed window's subrole and the rest in one round trip, as SwitcherSource.attributes asks: a window
            // whose subrole doesn't come back isn't kept.
            var direct = [(error: AXError, ms: Double, count: Int, attrsFailed: Int, attrsMs: Double)](repeating: (.success, 0, 0, 0, 0),
                                                                                                    count: apps.count)
            direct.withUnsafeMutableBufferPointer { out in
                DispatchQueue.concurrentPerform(iterations: apps.count) { i in
                    let element = AX.app(apps[i].pid)
                    AXUIElementSetMessagingTimeout(element, timeout)
                    var value: CFTypeRef?
                    let begun = ProcessInfo.processInfo.systemUptime
                    let error = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
                    let ms = (ProcessInfo.processInfo.systemUptime - begun) * 1000
                    let windows = value as? [AXUIElement] ?? []
                    var failed = 0
                    var slowest = 0.0
                    for window in windows {
                        AXUIElementSetMessagingTimeout(window, timeout)
                        let names = [kAXSubroleAttribute, kAXMinimizedAttribute, kAXTitleAttribute, kAXPositionAttribute,
                                     kAXSizeAttribute] as CFArray
                        var values: CFArray?
                        let asked = ProcessInfo.processInfo.systemUptime
                        let result = AXUIElementCopyMultipleAttributeValues(window, names, [], &values)
                        slowest = max(slowest, (ProcessInfo.processInfo.systemUptime - asked) * 1000)
                        let list = values as? [AnyObject]
                        // A window with no subrole at all is the app's own doing; one the app didn't answer for in time isn't.
                        var subrole = AXError.success
                        if let first = list?.first, CFGetTypeID(first) == AXValueGetTypeID() {
                            _ = AXValueGetValue(first as! AXValue, .axError, &subrole)
                        }
                        if result != .success || list?.count != 5 || subrole == .cannotComplete { failed += 1 }
                    }
                    out[i] = (error, ms, value == nil ? -1 : windows.count, failed, slowest)
                }
            }

            // The reading as DockPlaces.look takes it.
            let signature = DockPlaces.signature(pids)
            if let lastSignature, lastSignature != signature { signatureChanges += 1 }
            lastSignature = signature
            let readStart = clock()
            let read = DockArranger.reading(of: apps, bundles: bundles, recent: recent)
            readMs.append((clock() - readStart) * 1000)
            let server = DockDimmer.server(pids)
            samples += 1
            guard let read else {
                nilReadings += 1
                RunLoop.main.run(until: Date(timeIntervalSinceNow: max(0, Double(tick + 1) - elapsed())))
                continue
            }
            let showing = Set(read.showing)
            let missing = DockPlaces.unresolved(server?.windows ?? [], showing: showing, listed: read.listed, unread: read.unread,
                                                bundles: bundles, orderedIn: SpaceWindows.isOrderedIn)
            let placed = DockArrange.places(read.windows, spaces: read.spaces)
            var orderedIn: [pid_t: [SpaceWindows.Window]] = [:]
            for window in server?.windows ?? [] where SpaceWindows.isOrderedIn(window.id) == true {
                orderedIn[window.pid, default: []].append(window)
            }

            for (i, app) in apps.enumerated() {
                var s = stats[app.pid] ?? Stats(name: app.name, bundle: bundles[app.pid] ?? nil)
                let call = direct[i]
                s.calls += 1
                s.ms.append(call.ms)
                if call.error != .success { s.errors[call.error.rawValue, default: 0] += 1 }
                if call.attrsFailed > 0 { s.attrsFailed += 1 }
                if read.unread.contains(app.pid) { s.unread += 1 }
                if call.count > 0 { s.attrsMs.append(call.attrsMs) }
                let windows = orderedIn[app.pid] ?? []
                let bundle = bundles[app.pid] ?? nil
                let hasPlace = bundle.map { placed[$0] != nil } ?? false
                if call.error != .success && hasPlace { s.failedPlaced += 1 }
                if !windows.isEmpty {
                    s.withWindows += 1
                    withWindowsEverySample[app.pid, default: 0] += 1
                    s.orderedIn.insert(windows.count)
                    let shown = windows.filter { !Set($0.spaces).isDisjoint(with: showing) }.count
                    s.onShowing.insert(shown)
                    if !hasPlace {
                        s.noPlace += 1
                        let kept = bundle.map(missing.contains) ?? false
                        let readCount = read.windows.filter { $0.bundleID == bundle }.count
                        if kept { s.kept += 1 }
                        if !kept {
                            s.dropped += 1
                            if call.error != .success { s.droppedAXFailed += 1 }
                            if readCount == 0 { s.droppedReadNone += 1 }
                            if call.attrsFailed > 0 { s.droppedAttrsFailed += 1 }
                        }
                        if timeline.count < 80 {
                            timeline.append(String(format: "t=%3.0fs no place: %@ (pid %d): this second's AX call %@ (%d) in %.0f ms, %ld windows (%ld of them without a subrole, slowest %.0f ms); "
                                                   + "the reading listed %ld of its windows; window server: %ld ordered in, %ld on the desktop showing; the reading counted it %@; %@",
                                                   elapsed(), app.name, app.pid, name(call.error), call.error.rawValue, call.ms, call.count, call.attrsFailed, call.attrsMs,
                                                   readCount, windows.count, shown, read.unread.contains(app.pid) ? "unread" : "read", kept ? "flagged unresolved, its last place kept" : "NOT flagged: dropped"))
                        }
                    }
                }
                stats[app.pid] = s
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: max(0, Double(tick + 1) - elapsed())))
        }
        places.stopListening(owner)

        func p95(_ values: [Double]) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            return sorted[max(0, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
        }
        lines.append(String(format: "samples: %ld over %.0f s; readings nil: %ld; reading took median %.0f ms, p95 %.0f ms, max %.0f ms; "
                            + "window-server signature changed between samples: %ld times", samples, elapsed(), nilReadings,
                            readMs.sorted()[readMs.count / 2], p95(readMs), readMs.max() ?? 0, signatureChanges))
        lines.append("per app (calls, AX failures by code, max/p95 ms, samples with ordered-in windows, of them without a place, of those dropped (not flagged unresolved), dropped while this second's AX call failed, dropped with none of its windows in the reading, AX failed but placed anyway; distinct ordered-in counts; distinct counts on the desktop showing):")
        for (pid, s) in stats.sorted(by: { ($0.value.dropped, $0.value.errors.values.reduce(0, +)) > ($1.value.dropped, $1.value.errors.values.reduce(0, +)) }) {
            let errors = s.errors.isEmpty ? "none" : s.errors.sorted { $0.key < $1.key }
                .map { "\(name(AXError(rawValue: $0.key) ?? .failure)) \($0.key) ×\($0.value)" }.joined(separator: ", ")
            lines.append(String(format: "  %@ (%@, pid %d): calls %ld, failures %@, max %.0f ms, p95 %.0f ms; windows %ld, no place %ld, dropped %ld, "
                                + "dropped+AX failed %ld, dropped+none read %ld, failed-but-placed %ld; subrole calls failed in %ld samples (max %.0f ms), dropped+subrole failed %ld; the reading counted it unread in %ld, no place but kept in %ld; ordered in %@; on showing %@",
                                s.name, s.bundle ?? "no bundle", pid, s.calls, errors, s.ms.max() ?? 0, p95(s.ms), s.withWindows, s.noPlace,
                                s.dropped, s.droppedAXFailed, s.droppedReadNone, s.failedPlaced, s.attrsFailed, s.attrsMs.max() ?? 0, s.droppedAttrsFailed, s.unread, s.kept,
                                s.orderedIn.sorted().map(String.init).joined(separator: "/"), s.onShowing.sorted().map(String.init).joined(separator: "/")))
        }
        let steady = Set(withWindowsEverySample.filter { $0.value == samples }.compactMap { stats[$0.key]?.bundle })
        lines.append("timeline (samples where an app with ordered-in windows had no place; at most 80):")
        lines += timeline.isEmpty ? ["  none"] : timeline.map { "  " + $0 }
        lines.append("the test's own DockPlaces handed out \(heard.count) reading(s); apps with ordered-in windows in every sample (\(steady.count)) left out of them:")
        for reading in heard {
            let absent = steady.subtracting(reading.placed).sorted()
            lines.append(String(format: "  t=%5.1fs complete %@, %ld placed, left out: %@", reading.t, reading.complete ? "yes" : "no",
                                reading.placed.count, absent.isEmpty ? "none" : absent.joined(separator: ", ")))
        }
        return lines.joined(separator: "\n")
    }
}
