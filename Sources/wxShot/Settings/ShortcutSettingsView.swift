import AppKit

/// Compact read-only overview of editor tool shortcuts inside Settings.
final class ShortcutSettingsView: NSView {
    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        let rows: [(String, String)] = [
            (L10n.tipRectangle, "R"), (L10n.tipEllipse, "O"), (L10n.tipArrow, "A"),
            (L10n.tipPen, "P"), (L10n.tipMosaic, "M"), (L10n.tipText, "T"),
            (L10n.tipNumbered, "N"), (L10n.tipSpotlight, "H"),
            (L10n.tipScreenshotTranslate, "F"), (L10n.tipOCR, "E"),
            (L10n.tipSave, "⌘S"), (L10n.tipPin, "⌘P"), (L10n.tipUndo, "⌘Z"),
        ]
        let grid = NSStackView()
        grid.orientation = .vertical; grid.alignment = .leading; grid.spacing = 4
        grid.translatesAutoresizingMaskIntoConstraints = false
        for pair in stride(from: 0, to: rows.count, by: 2) {
            let line = NSStackView()
            line.spacing = 24
            for col in pair..<min(pair + 2, rows.count) {
                let lbl = NSTextField(labelWithString: "\(rows[col].0)：\(rows[col].1)")
                lbl.font = .systemFont(ofSize: 12); lbl.textColor = .secondaryLabelColor
                lbl.translatesAutoresizingMaskIntoConstraints = false
                lbl.widthAnchor.constraint(equalToConstant: 195).isActive = true
                line.addArrangedSubview(lbl)
            }
            grid.addArrangedSubview(line)
        }
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
