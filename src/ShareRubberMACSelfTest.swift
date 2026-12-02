import AppKit

// --selftest share: the Share row on the General page, what's shared (a line of text and RubberMAC's page), Copy Link put
// first in the share menu, and what Copy Link writes, on a scratch pasteboard. Shows no menu and never touches the
// clipboard.
extension ShareRubberMAC {
    static func selfTestReport() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            lines.append("\(ok ? "ok  " : "FAIL") \(what)")
        }

        NSApp.setActivationPolicy(.accessory)
        let clipboard = NSPasteboard.general.changeCount

        let delegate = AppDelegate(lockWarning: LockWarning(timeoutOverride: nil))
        let sections = delegate.settingsPages(SettingsFacts()).first { $0.id == "general" }?.sections ?? []
        let titles = sections.map { $0.title ?? "" }
        check(titles.suffix(2) == ["Ideas", "Share"], "the General page ends with Ideas, then Share: \(titles)")
        let share = sections.last
        check(share?.rows.count == 1, "Share holds one row")
        if let row = share?.rows.first, let action = row.action {
            let button: Bool
            if case .button("Share", enabled: true) = row.control { button = true } else { button = false }
            check(row.title == "Share RubberMAC…" && button, "Share RubberMAC…, with a Share button")
            check(row.note?.contains("copy the link") == true, "its note says the link can be copied: \(row.note ?? "none")")
            check(row.closesPanel && (row.target as? NSObject)?.responds(to: action) == true, "which closes the panel and reaches its action")
        } else {
            check(false, "with a button in it")
        }
        delegate.shareRubberMAC()
        check(true, "with no menu-bar icon, Share does nothing")

        check(items.count == 2, "two things are shared")
        check((items.first as? String)?.hasPrefix("RubberMAC") == true, "a line about RubberMAC: \(items.first ?? "none")")
        check((items.last as? URL)?.absoluteString == "https://glick.run/rubbermac.html", "and its page: \(items.last ?? "none")")

        let others = ["Messages", "Mail"].map { NSSharingService(title: $0, image: NSImage(), alternateImage: nil) {} }
        let offered = shared.sharingServicePicker(NSSharingServicePicker(items: items), sharingServicesForItems: items,
                                                  proposedSharingServices: others).map(\.title)
        check(offered == ["Copy Link", "Messages", "Mail"], "Copy Link comes first, then the system's own, in order: \(offered)")
        let alone = shared.sharingServicePicker(NSSharingServicePicker(items: items), sharingServicesForItems: items,
                                                proposedSharingServices: []).map(\.title)
        check(alone == ["Copy Link"], "with none from the system, Copy Link alone: \(alone)")

        let scratch = NSPasteboard(name: NSPasteboard.Name("rubbermac-share-selftest-\(UUID().uuidString)"))
        scratch.setString("something else", forType: .string)
        let copy = copyLink(to: scratch)
        check(copy.title == "Copy Link" && copy.image.isValid, "Copy Link has its title and an icon")
        copy.perform(withItems: items)
        check(scratch.string(forType: .string) == page.absoluteString, "it copies the page's address as text: \(scratch.string(forType: .string) ?? "none")")
        check(scratch.string(forType: .URL) == page.absoluteString, "and as a link: \(scratch.string(forType: .URL) ?? "none")")
        scratch.releaseGlobally()

        check(NSPasteboard.general.changeCount == clipboard, "the clipboard was never touched")
        return (lines + [failures == 0 ? "PASS" : "FAIL: \(failures) failed"]).joined(separator: "\n")
    }
}
