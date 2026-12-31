import AppKit

// A screen's row: its name with what the last press did under it, then Columns, Rows and Tile.
final class WindowTileRow: NSView {
    private static let gap: CGFloat = 8
    private static let verticalPadding: CGFloat = 8
    private static let noteGap: CGFloat = 2

    let name = NSTextField(labelWithString: "")
    let note = NSTextField(wrappingLabelWithString: "")
    let columns = NSPopUpButton(frame: .zero, pullsDown: false)
    let rows = NSPopUpButton(frame: .zero, pullsDown: false)
    let tile = NSButton(title: "Tile", target: nil, action: nil)
    var onGrid: (SnapGrid) -> Void = { _ in }
    var onTile: () -> Void = {}
    // The control that had the keyboard when the panel took the row out to put it back in.
    private weak var focused: NSView?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: SettingsRowView.minimumHeight))
        name.font = .systemFont(ofSize: 13)
        name.textColor = .labelColor
        // The end stays: two screens of one model are "… (1)" and "… (2)".
        name.lineBreakMode = .byTruncatingMiddle
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.isSelectable = false
        columns.addItems(withTitles: WindowTilesPlan.columnChoices.map { "\($0) column\($0 == 1 ? "" : "s")" })
        rows.addItems(withTitles: WindowTilesPlan.rowChoices.map { "\($0) row\($0 == 1 ? "" : "s")" })
        for popup in [columns, rows] {
            popup.target = self
            popup.action = #selector(picked)
        }
        tile.target = self
        tile.action = #selector(pressed)
        for control in [columns, rows, tile] as [NSControl] {
            control.controlSize = .small
            control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            control.sizeToFit()
        }
        [name, note, columns, rows, tile].forEach(addSubview)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ screen: String, grid: SnapGrid, note text: String?) {
        name.stringValue = screen
        name.toolTip = screen
        note.stringValue = text ?? ""
        columns.selectItem(at: grid.columns - WindowTilesPlan.columnChoices.lowerBound)
        rows.selectItem(at: grid.rows - WindowTilesPlan.rowChoices.lowerBound)
        columns.setAccessibilityLabel("Columns for \(screen)")
        rows.setAccessibilityLabel("Rows for \(screen)")
        tile.setAccessibilityLabel("Tile windows on \(screen)")
        setFrameSize(frame.size)
    }

    @objc private func picked() {
        onGrid(SnapGrid(columns: columns.indexOfSelectedItem + WindowTilesPlan.columnChoices.lowerBound,
                        rows: rows.indexOfSelectedItem + WindowTilesPlan.rowChoices.lowerBound))
    }

    @objc private func pressed() { onTile() }

    // As tall as its note needs at the width it's given, which the panel then reads back.
    override func setFrameSize(_ size: NSSize) {
        let text = Self.noteHeight(note, textWidth(size.width))
        let needed = name.intrinsicContentSize.height + (text > 0 ? Self.noteGap + text : 0) + 2 * Self.verticalPadding
        super.setFrameSize(NSSize(width: size.width, height: max(SettingsRowView.minimumHeight, needed.rounded(.up))))
        needsLayout = true
    }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        width - 2 * SettingsRowView.padding - [columns, rows, tile].reduce(0) { $0 + $1.frame.width + Self.gap }
    }

    private static func noteHeight(_ note: NSTextField, _ width: CGFloat) -> CGFloat {
        guard !note.stringValue.isEmpty, let cell = note.cell else { return 0 }
        return ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height)
    }

    override func layout() {
        super.layout()
        var x = bounds.width - SettingsRowView.padding
        for control in [tile, rows, columns] as [NSView] {
            x -= control.frame.width
            control.frame.origin = NSPoint(x: x, y: ((bounds.height - control.frame.height) / 2).rounded())
            x -= Self.gap
        }
        let width = textWidth(bounds.width), title = name.intrinsicContentSize.height, text = Self.noteHeight(note, width)
        let top = ((bounds.height - title - (text > 0 ? Self.noteGap + text : 0)) / 2).rounded()
        name.frame = NSRect(x: SettingsRowView.padding, y: top, width: width, height: title)
        note.frame = NSRect(x: SettingsRowView.padding, y: top + title + Self.noteGap, width: width, height: text)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, let responder = window?.firstResponder as? NSView else { return }
        focused = responder.isDescendant(of: self) ? responder : nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, let focused else { return }
        self.focused = nil
        if window.firstResponder === window { window.makeFirstResponder(focused) }
    }
}
