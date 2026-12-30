import AppKit

struct ExtraScreenFacts {
    var state = ExtraScreen.State.off
    var hub = "", device = "", hasToken = false
    var machine: ExtraScreenMachine?
    var rate: String?
    var side = ExtraScreenDisplay.Side.left
    var noteProblem: String?
}

extension AppDelegate {
    static let extraScreenPageID = "extrascreen"

    func readExtraScreen() -> ExtraScreenFacts {
        let screen = ExtraScreen.shared
        return ExtraScreenFacts(state: screen.state, hub: screen.access.hub, device: screen.access.device, hasToken: !screen.access.token.isEmpty,
                                machine: screen.machine, rate: screen.machine.flatMap(screen.rate)?.id, side: Settings.extraScreenSide,
                                noteProblem: extraScreenNoteProblem)
    }

    func extraScreenPage(_ facts: SettingsFacts) -> SettingsPage {
        let extra = facts.extra
        let ready = extra.machine != nil || (!extra.hub.isEmpty && !extra.device.isEmpty && extra.hasToken)
        let name = extra.machine?.name ?? "The other computer"
        var connection: [SettingsRow]
        switch extra.state {
        case .off:
            connection = [button(name, "Connect", #selector(connectExtraScreen), note: ready ? "Off" : "Paste its access note below first", enabled: ready)]
        case .failed(let why):
            connection = [button(name, "Connect", #selector(connectExtraScreen), note: why, enabled: ready)]
        case .working(let what), .waiting(let what):
            connection = [button(name, "Cancel", #selector(disconnectExtraScreen), note: what)]
        case .on(let link):
            let how = ["cable": "On, over the cable", "wifi": "On, over Wi-Fi, so moving pictures may stutter"][link.rawValue] ?? "On"
            connection = [button(name, "Turn Off", #selector(disconnectExtraScreen), note: how)]
            if extra.machine?.locked == true { connection.append(.note("It's locked, so its screen stays black until you sign in on it.")) }
        }
        var sections = [SettingsSection(title: nil, rows: connection)]
        let windows = SettingsRow.note("The windows you leave on it go back to it when it connects again.")

        if let machine = extra.machine, machine.rates.count > 1 {
            let rates = machine.rates.map { mode in
                let item = action(mode.title, #selector(setExtraScreenRate(_:)), on: mode.id == extra.rate)
                item.representedObject = mode.id
                return item
            }
            sections.append(SettingsSection(title: "Screen", rows: [popup("Refresh Rate", rates), extraScreenSide(extra), windows]))
        } else {
            sections.append(SettingsSection(title: "Screen", rows: [extraScreenSide(extra), windows]))
        }

        var access = [
            button("Access Note", "Paste", #selector(pasteExtraScreenNote),
                   note: extra.noteProblem ?? "In IT-AI, share the computer read/write and copy the note; it fills in all three"),
            field("HC Address", extra.device, "hc-…", #selector(setExtraScreenDevice(_:))),
            field("Token", "", extra.hasToken ? "Saved in your keychain" : "mcp_…", #selector(setExtraScreenToken(_:))),
            field("Hub", extra.hub, "https://…", #selector(setExtraScreenHub(_:))),
        ]
        if extra.machine != nil || extra.hasToken || !extra.device.isEmpty {
            access.append(button("Forget This Computer", "Forget", #selector(forgetExtraScreen),
                                 note: "Also takes RubberMAC's key off it, if it can be reached"))
        }
        access.append(.note("For an Ubuntu or Debian computer with the IT-AI agent. IT-AI only sets it up and says where it is; the picture "
                            + "goes straight to it, encrypted."))
        sections.append(SettingsSection(title: "IT-AI Access", rows: access))
        return SettingsPage(id: Self.extraScreenPageID, title: "Extra Screen", symbol: "display.2", tint: .systemIndigo, sections: sections)
    }

    private func extraScreenSide(_ extra: ExtraScreenFacts) -> SettingsRow {
        popup("Place", ExtraScreenDisplay.Side.allCases.enumerated().map { index, side in
            action(side.title, #selector(setExtraScreenSide(_:)), on: side == extra.side, tag: index)
        })
    }

    private func field(_ title: String, _ text: String, _ placeholder: String, _ selector: Selector) -> SettingsRow {
        SettingsRow(title: title, note: nil, control: .textField(text, placeholder: placeholder), target: self, action: selector)
    }

    @objc func connectExtraScreen() { ExtraScreen.shared.connect() }
    @objc func disconnectExtraScreen() { ExtraScreen.shared.disconnect() }
    @objc func forgetExtraScreen() { ExtraScreen.shared.forget() }

    @objc func pasteExtraScreenNote() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        extraScreenNoteProblem = ExtraScreen.shared.take(note: text) ? nil : "The clipboard has no IT-AI access note. Copy the note, then press Paste"
        settingsPanel.reloadIfShown()
    }

    @objc func setExtraScreenRate(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, id != Settings.extraScreenRate else { return }
        Settings.extraScreenRate = id
        ExtraScreen.shared.applyRate()
    }

    @objc func setExtraScreenSide(_ sender: NSMenuItem) {
        Settings.extraScreenSide = ExtraScreenDisplay.Side.allCases[sender.tag]
        ExtraScreen.shared.display?.place(Settings.extraScreenSide)
    }

    // A whole note pasted into any of the fields fills in all three.
    private func typed(_ sender: Any, isToken: Bool = false, _ set: (inout ExtraScreenAccess, String) -> Void) {
        guard let field = sender as? NSTextField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = ExtraScreenAccess.parse(text)
        if [found.hub, found.device, found.token].filter({ !$0.isEmpty }).count > 1 {
            ExtraScreen.shared.take(note: text)
        } else {
            var next = ExtraScreen.shared.access
            set(&next, text)
            ExtraScreen.shared.save(next, tokenGiven: isToken)
        }
    }

    @objc func setExtraScreenDevice(_ sender: Any) { typed(sender) { $0.device = ExtraScreenAccess.deviceID($1) } }
    @objc func setExtraScreenHub(_ sender: Any) { typed(sender) { $0.hub = ExtraScreenAccess.hubURL($1)?.absoluteString ?? "" } }

    // Saved, it leaves the field: it isn't shown again.
    @objc func setExtraScreenToken(_ sender: Any) {
        guard let field = sender as? NSTextField, !field.stringValue.isEmpty else { return }
        typed(sender, isToken: true) { $0.token = $1 }
        field.stringValue = ""
    }
}
