import AppKit

struct ExtraScreenFacts {
    struct Computer {
        var device: String
        var name: String
        var state = ExtraScreen.State.off
        var machine: ExtraScreenMachine?
        var rate: String?
        var isReady = true
    }

    var computers: [Computer] = []
    var tiles: [ExtraScreenCanvas.Tile] = []
    // What's filled in by hand so far.
    var hub = "", device = "", hasToken = false
    var problem: String?
}

extension AppDelegate {
    static let extraScreenPageID = "extrascreen"

    func readExtraScreen() -> ExtraScreenFacts { ExtraScreens.shared.facts() }

    func extraScreenPage(_ facts: SettingsFacts) -> SettingsPage {
        let extra = facts.extra
        var sections: [SettingsSection] = []
        if !extra.computers.isEmpty {
            extraScreenCanvas.onPut = { ExtraScreens.shared.put($0, at: $1) }
            extraScreenCanvas.show(extra.tiles)
            sections.append(SettingsSection(title: "Arrangement", rows: [
                SettingsRow(title: "Arrangement", note: nil, control: .custom(extraScreenCanvas)),
                .note("Drag a computer's screen to where it stands on your desk. Your Mac's own screens are arranged in System Settings › Displays. "
                      + "The windows you leave on a computer's screen go back to it when it connects again."),
            ]))
        }
        sections += extra.computers.map { SettingsSection(title: nil, rows: rows($0, extra)) }
        sections.append(SettingsSection(title: extra.computers.isEmpty ? "IT-AI Access" : "Add a Computer", rows: [
            button("Access Note", "Paste", #selector(pasteExtraScreenNote),
                   note: extra.problem ?? "In IT-AI, share the computer with “Can use it as an extra screen” ticked and copy the note; it fills in all three. "
                       + "On an older IT-AI, share it read/write"),
            field("HC Address", extra.device, "hc-…", #selector(setExtraScreenDevice(_:))),
            field("Token", "", extra.hasToken ? "Kept until the others are filled in" : "mcp_…", #selector(setExtraScreenToken(_:))),
            field("Hub", extra.hub, "https://…", #selector(setExtraScreenHub(_:))),
            .note("For an Ubuntu or Debian computer with the IT-AI agent, and for Windows once its agent can show a picture. "
                  + "IT-AI only gives leave and says where the computer is; the picture goes straight to it, encrypted. "
                  + "A note for a computer that's here already gives it the new token."),
        ]))
        return SettingsPage(id: Self.extraScreenPageID, title: "Extra Screens", symbol: "display.2", tint: .systemIndigo, sections: sections)
    }

    private func rows(_ computer: ExtraScreenFacts.Computer, _ extra: ExtraScreenFacts) -> [SettingsRow] {
        func act(_ title: String, _ label: String, _ selector: Selector, note: String?, enabled: Bool = true) -> SettingsRow {
            var row = button(title, label, selector, note: note, enabled: enabled)
            row.key = computer.device
            return row
        }
        var rows: [SettingsRow]
        switch computer.state {
        case .off:
            rows = [act(computer.name, "Connect", #selector(connectExtraScreen(_:)), note: computer.isReady ? "Off" : "Paste a new access note for it below first", enabled: computer.isReady)]
        case .failed(let why):
            rows = [act(computer.name, "Connect", #selector(connectExtraScreen(_:)), note: why, enabled: computer.isReady)]
        case .working(let what), .waiting(let what):
            rows = [act(computer.name, "Cancel", #selector(disconnectExtraScreen(_:)), note: what)]
        case .on(let link):
            let how = ["cable": "On, over the cable", "wifi": "On, over Wi-Fi, so moving pictures may stutter"][link.rawValue] ?? "On"
            rows = [act(computer.name, "Turn Off", #selector(disconnectExtraScreen(_:)), note: how)]
            if computer.machine?.locked == true { rows.append(.note("It's locked, so its screen stays black until you sign in on it.")) }
        }
        if let machine = computer.machine, machine.rates.count > 1 {
            rows.append(popup("Refresh Rate", machine.rates.map { mode in
                let item = action(mode.title, #selector(setExtraScreenRate(_:)), on: mode.id == computer.rate)
                item.representedObject = [computer.device, mode.id]
                return item
            }))
        }
        let places = placeItems(computer.device, extra.tiles)
        if !places.isEmpty { rows.append(popup("Place", places)) }
        rows.append(act("Forget This Computer", "Forget", #selector(forgetExtraScreen(_:)),
                        note: computer.machine?.isSetUpForSSH == true ? "Also takes RubberMAC's key off it, if it can be reached" : nil))
        return rows
    }

    // The same as dragging it, for the keyboard and VoiceOver.
    private func placeItems(_ device: String, _ tiles: [ExtraScreenCanvas.Tile]) -> [NSMenuItem] {
        guard let mine = tiles.first(where: { $0.id == device }) else { return [] }
        let others = tiles.filter { $0.id != device }
        let sides = others.map { ExtraScreenArrangement.side(of: mine.frame, to: $0.frame) }, current = sides.firstIndex { $0 != nil }
        return others.enumerated().flatMap { index, other in
            (index == 0 ? [] : [.separator()]) + ExtraScreenArrangement.Side.allCases.map { side in
                let item = action("\(side.title) \(other.name)", #selector(placeExtraScreen(_:)), on: index == current && sides[index] == side)
                item.representedObject = [device, other.id, side.rawValue]
                return item
            }
        }
    }

    private func field(_ title: String, _ text: String, _ placeholder: String, _ selector: Selector) -> SettingsRow {
        SettingsRow(title: title, note: nil, control: .textField(text, placeholder: placeholder), target: self, action: selector)
    }

    private func extraScreen(_ sender: Any) -> ExtraScreen? {
        (sender as? NSView)?.identifier.flatMap { ExtraScreens.shared.screen($0.rawValue) }
    }

    @objc func connectExtraScreen(_ sender: Any) { extraScreen(sender)?.connect() }
    @objc func disconnectExtraScreen(_ sender: Any) { extraScreen(sender)?.disconnect() }
    @objc func forgetExtraScreen(_ sender: Any) { extraScreen(sender).map { ExtraScreens.shared.forget($0.device) } }
    @objc func pasteExtraScreenNote() { ExtraScreens.shared.take(note: NSPasteboard.general.string(forType: .string) ?? "") }

    @objc func setExtraScreenRate(_ sender: NSMenuItem) {
        guard let chosen = sender.representedObject as? [String], chosen.count == 2 else { return }
        ExtraScreens.shared.screen(chosen[0])?.setRate(chosen[1])
    }

    @objc func placeExtraScreen(_ sender: NSMenuItem) {
        guard let chosen = sender.representedObject as? [String], chosen.count == 3, let side = ExtraScreenArrangement.Side(rawValue: chosen[2]) else { return }
        ExtraScreens.shared.put(chosen[0], side, of: chosen[1])
    }

    // A whole note pasted into any of the fields fills in all three.
    private func typed(_ sender: Any, isToken: Bool = false, _ set: (inout ExtraScreenAccess, String) -> Void) {
        guard let field = sender as? NSTextField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = ExtraScreenAccess.parse(text)
        if [found.hub, found.device, found.token].filter({ !$0.isEmpty }).count > 1 {
            ExtraScreens.shared.take(note: text)
        } else {
            var next = ExtraScreens.shared.draft
            set(&next, text)
            if next != ExtraScreens.shared.draft { ExtraScreens.shared.fill(next, tokenGiven: isToken) }
        }
    }

    @objc func setExtraScreenDevice(_ sender: Any) { typed(sender) { $0.device = ExtraScreenAccess.deviceID($1) } }
    @objc func setExtraScreenHub(_ sender: Any) { typed(sender) { $0.hub = ExtraScreenAccess.hubURL($1)?.absoluteString ?? "" } }

    // It leaves the field: it isn't shown again.
    @objc func setExtraScreenToken(_ sender: Any) {
        guard let field = sender as? NSTextField, !field.stringValue.isEmpty else { return }
        typed(sender, isToken: true) { $0.token = $1 }
        field.stringValue = ""
    }
}
