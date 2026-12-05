import AppKit
import Carbon

/// A row (horizontal) or column (vertical) of editor buttons built from a
/// `[ToolbarItemID]`. Both the primary toolbar and the side toolbar are
/// instances of this class — only `orientation` and the item list differ.
final class ToolbarView: NSView {
    enum Orientation { case horizontal, vertical }

    /// Button run geometry. All values are exact integers so every button and
    /// vector icon sits on whole pixel boundaries on Retina and 1x displays.
    static let buttonSize: CGFloat = 34
    static let symbolPointSize: CGFloat = 17
    static let buttonSpacing: CGFloat = 4
    /// Inset along the main axis at both ends of the run.
    static let endPadding: CGFloat = 6
    /// Inset on the cross axis — keeps a crisp 44pt-tall floating bar.
    static let crossPadding: CGFloat = 5

    let orientation: Orientation
    private let items: [ToolbarItemID]

    /// Items that close a visual group; a thin separator follows them (WeChat's bar groups tools the same way).
    static let groupEnds: Set<ToolbarItemID> = [.more, .spotlight, .scrollCapture]
    static let groupGap: CGFloat = 14

    /// Main-axis start offset of every button, including the extra room for separators.
    private var offsets: [CGFloat] {
        var result: [CGFloat] = []
        var along = Self.endPadding
        for id in items {
            result.append(along)
            along += Self.buttonSize + Self.buttonSpacing + (Self.groupEnds.contains(id) ? Self.groupGap : 0)
        }
        return result
    }

    /// Size that fits the current items in the current orientation.
    var preferredSize: NSSize {
        let n = items.count
        let gaps = items.dropLast().filter { Self.groupEnds.contains($0) }.count
        let run = CGFloat(n) * Self.buttonSize
            + CGFloat(max(0, n - 1)) * Self.buttonSpacing
            + CGFloat(gaps) * Self.groupGap
            + Self.endPadding * 2
        let thickness = Self.buttonSize + Self.crossPadding * 2
        switch orientation {
        case .horizontal: return NSSize(width: max(run, thickness), height: thickness)
        case .vertical:   return NSSize(width: thickness, height: max(run, thickness))
        }
    }

    var onItemTriggered: ((ToolbarItemID) -> Void)?
    /// Press-and-drag callbacks for the "move selection" handle. The first
    /// fires on mouseDown so the controller can capture the starting rect;
    /// the second fires on every drag with the cumulative window-space
    /// delta from the press; the third fires on mouseUp.
    var onMoveSelectionStart: (() -> Void)?
    var onMoveSelectionDrag: ((CGSize) -> Void)?
    var onMoveSelectionEnd: (() -> Void)?

    /// Every button keyed by its id — drives selection state, enable/disable,
    /// and frame lookups. `MoveSelectionDragHandle` values are not `ToolButton`s.
    private var buttons: [ToolbarItemID: NSView] = [:]
    init(items: [ToolbarItemID], orientation: Orientation) {
        self.items = items
        self.orientation = orientation
        super.init(frame: NSRect(origin: .zero, size: .zero))
        setFrameSize(preferredSize)
        setupButtons()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func updateSelection(tool: EditTool) {
        for (id, view) in buttons {
            guard id.kind == .toggleTool, let btn = view as? ToolButton else { continue }
            btn.isSelected = (id.editTool == tool)
        }
    }

    /// Sets the active highlight on a stateful button (scroll capture,
    /// beautify). No-op if this toolbar doesn't hold the item.
    func setActive(_ active: Bool, for id: ToolbarItemID) {
        (buttons[id] as? ToolButton)?.isSelected = active
    }

    /// Enables/disables a button and dims it when disabled.
    func setEnabled(_ enabled: Bool, for id: ToolbarItemID) {
        guard let btn = buttons[id] as? ToolButton else { return }
        btn.isEnabled = enabled
        btn.alphaValue = enabled ? 1.0 : 0.35
    }

    /// `true` if this toolbar holds the given item.
    func contains(_ id: ToolbarItemID) -> Bool { buttons[id] != nil }

    /// Frame of an item's button in this toolbar's coordinate space.
    func frame(for id: ToolbarItemID) -> NSRect? { buttons[id]?.frame }

    // Convenience wrappers so callers don't repeat the id literals.
    func setScrollCaptureActive(_ active: Bool) { setActive(active, for: .scrollCapture) }
    func setTranslateActive(_ active: Bool) { setActive(active, for: .screenshotTranslate) }
    func setScrollCaptureEnabled(_ enabled: Bool) { setEnabled(enabled, for: .scrollCapture) }
    func setUndoEnabled(_ enabled: Bool) { setEnabled(enabled, for: .undo) }
    func setRedoEnabled(_ enabled: Bool) { setEnabled(enabled, for: .redo) }
    var scrollCaptureButtonFrame: NSRect? { frame(for: .scrollCapture) }

    private func setupButtons() {
        let size = Self.buttonSize
        let offsets = self.offsets
        for (index, id) in items.enumerated() {
            let along = offsets[index]
            let frame: NSRect
            switch orientation {
            case .horizontal:
                frame = NSRect(x: along, y: Self.crossPadding, width: size, height: size)
            case .vertical:
                // AppKit y grows upward, so the first item sits at the top.
                let y = bounds.height - size - along
                frame = NSRect(x: Self.crossPadding, y: y, width: size, height: size)
            }
            let view = makeButton(for: id, index: index, frame: frame)
            buttons[id] = view
            addSubview(view)
        }
    }

    private func makeButton(for id: ToolbarItemID, index: Int, frame: NSRect) -> NSView {
        let btn = ToolButton(
            frame: frame,
            symbolName: id.symbolName,
            normalColor: id.normalColor,
            selectedColor: id.selectedColor,
            symbolPointSize: Self.symbolPointSize,
            iconImage: ToolbarIcons.hasVector(for: id) ? nil : id.iconImage(pointSize: Self.symbolPointSize),
            vectorItemID: ToolbarIcons.hasVector(for: id) ? id : nil
        )
        btn.hoverTip = id.tooltip
        btn.setAccessibilityLabel(id.tooltip)
        btn.setAccessibilityIdentifier("wxshot.toolbar.\(id.rawValue)")
        btn.target = self
        btn.action = #selector(buttonTapped(_:))
        btn.tag = index
        return btn
    }

    override func draw(_ dirtyRect: NSRect) {
        // Pure white Muse/iShot-style floating bar with crisp hairline border and subtle group dividers.
        let barRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: barRect, xRadius: 8, yRadius: 8)
        NSColor.white.setFill()
        path.fill()
        NSColor(srgbRed: 0.89, green: 0.90, blue: 0.91, alpha: 1).setStroke()
        path.lineWidth = 0.5
        path.stroke()

        NSColor(srgbRed: 0.91, green: 0.92, blue: 0.93, alpha: 1).setFill()
        let offsets = self.offsets
        for (index, id) in items.enumerated() where index < items.count - 1 && Self.groupEnds.contains(id) {
            let mid = floor(offsets[index] + Self.buttonSize + (Self.buttonSpacing + Self.groupGap) / 2)
            switch orientation {
            case .horizontal:
                NSRect(x: mid, y: 11, width: 1, height: max(1, bounds.height - 22)).fill()
            case .vertical:
                NSRect(x: 11, y: floor(bounds.height - mid), width: max(1, bounds.width - 22), height: 1).fill()
            }
        }
    }

    @objc private func buttonTapped(_ sender: ToolButton) {
        guard sender.tag >= 0, sender.tag < items.count else { return }
        onItemTriggered?(items[sender.tag])
    }
}

// MARK: - Tool Button

final class ToolButton: NSButton {
    var isSelected = false {
        didSet { needsDisplay = true }
    }

    /// Text shown by the dark hover tooltip. nil = no tip.
    var hoverTip: String?

    private let normalColor: NSColor
    private let selectedColor: NSColor
    private let vectorItemID: ToolbarItemID?
    private var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var hoverTrackingArea: NSTrackingArea?

    init(
        frame: NSRect,
        symbolName: String,
        normalColor: NSColor,
        selectedColor: NSColor,
        symbolPointSize: CGFloat = 14,
        iconImage: NSImage? = nil,
        vectorItemID: ToolbarItemID? = nil
    ) {
        self.normalColor = normalColor
        self.selectedColor = selectedColor
        self.vectorItemID = vectorItemID
        super.init(frame: frame)

        bezelStyle = .regularSquare
        isBordered = false
        setButtonType(.momentaryPushIn)

        if vectorItemID == nil {
            if let iconImage {
                image = iconImage
            } else if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
                let config = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .medium)
                // Keep the text tool's Aa glyph independent of the system language.
                let localizedImage = symbolName == "textformat" ? img.withLocale(Locale(identifier: "en")) : img
                image = localizedImage.withSymbolConfiguration(config)
            }
        }

        contentTintColor = normalColor
        wantsLayer = true
        layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor {
            layer?.contentsScale = scale
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = hoverTrackingArea {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        guard let tip = hoverTip, let window else { return }
        let frameInWindow = convert(bounds, to: nil)
        let frameOnScreen = window.convertToScreen(frameInWindow)
        ToolTipWindow.show(text: tip, anchor: frameOnScreen)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        ToolTipWindow.hide()
    }

    override func mouseDown(with event: NSEvent) {
        ToolTipWindow.hide()
        super.mouseDown(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scale = window?.backingScaleFactor {
            layer?.contentsScale = scale
        }
        if window == nil {
            isHovered = false
            ToolTipWindow.hide()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = isSelected ? selectedColor : normalColor
        contentTintColor = color

        if isSelected {
            let bgPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
            AdaptiveChrome.selectedFill.setFill()
            bgPath.fill()
        } else if isHovered && isEnabled {
            let bgPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
            NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.055).setFill()
            bgPath.fill()
        }

        let alpha: CGFloat = !isEnabled ? 0.45 : (isHighlighted ? 0.65 : 1.0)
        guard let cgContext = NSGraphicsContext.current?.cgContext else { return }

        // Direct Retina vector rendering for toolbar icons — zero offscreen bitmap blur.
        if let vectorItemID, ToolbarIcons.hasVector(for: vectorItemID) {
            let iconSide = ToolbarIcons.side
            let iconRect = NSRect(
                x: floor(bounds.midX - iconSide / 2),
                y: floor(bounds.midY - iconSide / 2),
                width: iconSide,
                height: iconSide
            )
            _ = ToolbarIcons.draw(vectorItemID, in: iconRect, color: color, alpha: alpha, in: cgContext)
            return
        }

        guard let image else { return }
        let imageRect = NSRect(
            x: floor(bounds.midX - image.size.width / 2),
            y: floor(bounds.midY - image.size.height / 2),
            width: image.size.width,
            height: image.size.height
        )
        cgContext.saveGState()
        cgContext.setAlpha(alpha)
        cgContext.beginTransparencyLayer(in: imageRect, auxiliaryInfo: nil)
        image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        cgContext.setBlendMode(.sourceAtop)
        cgContext.setFillColor(color.cgColor)
        cgContext.fill(imageRect)
        cgContext.endTransparencyLayer()
        cgContext.restoreGState()
    }
}

// MARK: - Compact Sub-Toolbars & Controls (Muse #FFFFFF crisp surface)

private func drawCleanSubToolbarSurface(in bounds: NSRect) {
    let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
    let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
    NSColor.white.setFill()
    path.fill()
    NSColor(srgbRed: 0.89, green: 0.90, blue: 0.91, alpha: 1).setStroke()
    path.lineWidth = 0.5
    path.stroke()
}

private func makeThinDivider(x: CGFloat, height: CGFloat, barHeight: CGFloat) -> NSView {
    let v = NSView(frame: NSRect(x: floor(x), y: floor((barHeight - height) / 2), width: 1, height: height))
    v.wantsLayer = true
    v.layer?.backgroundColor = NSColor(srgbRed: 0.90, green: 0.91, blue: 0.92, alpha: 1).cgColor
    return v
}

final class ScrollCaptureHintWindow: NSPanel {
    init(text: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]
        let sz = (text as NSString).size(withAttributes: attrs)
        let size = NSSize(width: ceil(sz.width) + 24, height: 30)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver + 2; isOpaque = false; backgroundColor = .clear; ignoresMouseEvents = true
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium); label.textColor = .white; label.alignment = .center
        label.frame = NSRect(x: 12, y: 7, width: size.width - 24, height: 16)
        let box = NSView(frame: NSRect(origin: .zero, size: size))
        box.wantsLayer = true; box.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.84).cgColor; box.layer?.cornerRadius = 15
        box.addSubview(label); contentView = box
    }
    func present(in selectionRect: NSRect) {
        setFrameOrigin(NSPoint(x: floor(selectionRect.midX - frame.width / 2), y: floor(selectionRect.maxY - frame.height - 10)))
        orderFrontRegardless()
    }
    func dismiss() { orderOut(nil) }
}

final class ScrollCaptureControlWindow: NSPanel {
    private let onFinish: () -> Void
    init(buttonFrame: NSRect, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        let size = NSSize(width: 96, height: 34)
        let origin = NSPoint(x: floor(buttonFrame.midX - size.width / 2), y: floor(buttonFrame.midY - size.height / 2))
        super.init(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver + 3; isOpaque = false; backgroundColor = .clear; hasShadow = true
        let btn = NSButton(title: L10n.tipConfirm, target: self, action: #selector(finish))
        btn.bezelStyle = .rounded; btn.frame = NSRect(x: 6, y: 4, width: size.width - 12, height: 26)
        let box = NSView(frame: NSRect(origin: .zero, size: size))
        box.wantsLayer = true; box.layer?.backgroundColor = NSColor.white.cgColor; box.layer?.cornerRadius = 8
        box.addSubview(btn); contentView = box
    }
    func dismiss() { orderOut(nil) }
    @objc private func finish() { onFinish() }
}

final class ScrollCropControlWindow: NSPanel {
    private let onConfirm: () -> Void
    init(onConfirm: @escaping () -> Void) {
        self.onConfirm = onConfirm
        let size = NSSize(width: 112, height: 34)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver + 3; isOpaque = false; backgroundColor = .clear; hasShadow = true
        let btn = NSButton(title: L10n.tipConfirm, target: self, action: #selector(confirmTapped))
        btn.bezelStyle = .rounded; btn.frame = NSRect(x: 6, y: 4, width: size.width - 12, height: 26)
        let box = NSView(frame: NSRect(origin: .zero, size: size))
        box.wantsLayer = true; box.layer?.backgroundColor = NSColor.white.cgColor; box.layer?.cornerRadius = 8
        box.addSubview(btn); contentView = box
    }
    func positionAtBottom(of screen: NSScreen) {
        let vis = screen.visibleFrame
        setFrameOrigin(NSPoint(x: floor(vis.midX - frame.width / 2), y: floor(vis.minY + 24)))
    }
    func dismiss() { orderOut(nil) }
    @objc private func confirmTapped() { onConfirm() }
}

final class ScrollPreviewWindow: NSPanel {
    private let imageView = NSImageView()
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 180, height: 260), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver + 2; isOpaque = false; backgroundColor = .clear; hasShadow = true; ignoresMouseEvents = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true; imageView.layer?.cornerRadius = 6; imageView.layer?.masksToBounds = true
        contentView = imageView
    }
    func updatePreview(_ image: NSImage, anchorRect selectionRect: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(selectionRect) } ?? NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        imageView.image = image
        let maxW: CGFloat = 180, maxH: CGFloat = min(380, vis.height * 0.55)
        let scale = min(maxW / max(1, image.size.width), maxH / max(1, image.size.height))
        let sz = NSSize(width: max(60, floor(image.size.width * scale)), height: max(60, floor(image.size.height * scale)))
        let x = selectionRect.maxX + 12 + sz.width <= vis.maxX ? selectionRect.maxX + 12 : max(vis.minX + 8, selectionRect.minX - sz.width - 12)
        let y = min(max(selectionRect.maxY - sz.height, vis.minY + 8), vis.maxY - sz.height - 8)
        setFrame(NSRect(origin: NSPoint(x: floor(x), y: floor(y)), size: sz), display: true)
        imageView.frame = NSRect(origin: .zero, size: sz)
        if !isVisible { orderFrontRegardless() }
    }
    func dismiss() { orderOut(nil) }
}

final class RotationSubToolbar: NSView {
    var onRotate: ((Bool) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        for (i, (sym, tip)) in [("rotate.left", "左旋 90°"), ("rotate.right", "右旋 90°")].enumerated() {
            let btn = ToolButton(frame: NSRect(x: 10 + CGFloat(i) * 38, y: 4, width: 28, height: 28),
                                 symbolName: sym, normalColor: toolbarIconGray, selectedColor: toolbarConfirmGreen)
            btn.tag = i; btn.hoverTip = tip; btn.target = self; btn.action = #selector(tapped(_:))
            addSubview(btn)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func tapped(_ sender: NSButton) { onRotate?(sender.tag == 1) }
    override func draw(_ dirtyRect: NSRect) { drawCleanSubToolbarSurface(in: bounds) }
}

final class EmojiSubToolbar: NSView {
    static let preferredVisibleWidth: CGFloat = 336
    static let minimumVisibleWidth: CGFloat = 180
    var emojis: [String] { didSet { rebuild() } }
    var selectedEmoji: String? { didSet { updateSelection() } }
    var onEmojiSelected: ((String) -> Void)?
    var onMoreRequested: ((NSView) -> Void)?
    private var buttons: [NSButton] = []

    init(frame: NSRect, emojis: [String], selectedEmoji: String?) {
        self.emojis = emojis; self.selectedEmoji = selectedEmoji
        super.init(frame: frame); rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }; buttons = []
        var x: CGFloat = 8
        for (idx, emoji) in emojis.enumerated() where x + 32 <= bounds.width - 36 {
            let btn = NSButton(title: emoji, target: self, action: #selector(pick(_:)))
            btn.isBordered = false; btn.font = .systemFont(ofSize: 18); btn.tag = idx
            btn.frame = NSRect(x: x, y: 5, width: 32, height: 32)
            btn.wantsLayer = true; btn.layer?.cornerRadius = 6
            addSubview(btn); buttons.append(btn); x += 34
        }
        let more = ToolButton(frame: NSRect(x: bounds.width - 34, y: 7, width: 28, height: 28),
                              symbolName: "ellipsis", normalColor: toolbarIconGray, selectedColor: toolbarConfirmGreen)
        more.target = self; more.action = #selector(moreTapped(_:))
        addSubview(more)
        updateSelection()
    }

    private func updateSelection() {
        for btn in buttons {
            let sel = btn.tag < emojis.count && emojis[btn.tag] == selectedEmoji
            btn.layer?.backgroundColor = sel ? NSColor(white: 0.90, alpha: 1).cgColor : nil
        }
    }

    @objc private func pick(_ sender: NSButton) {
        guard emojis.indices.contains(sender.tag) else { return }
        onEmojiSelected?(emojis[sender.tag])
    }
    @objc private func moreTapped(_ sender: NSButton) { onMoreRequested?(sender) }
    override func draw(_ dirtyRect: NSRect) { drawCleanSubToolbarSurface(in: bounds) }
}

final class EmojiPickerView: NSView {
    static let preferredSize = NSSize(width: 340, height: 196)
    var selectedEmoji: String?
    var onEmojiSelected: ((String) -> Void)?
    private let emojis: [String]

    init(frame: NSRect, emojis: [String], selectedEmoji: String?) {
        self.emojis = emojis; self.selectedEmoji = selectedEmoji
        super.init(frame: frame)
        let cols = 8
        for (i, emoji) in emojis.prefix(40).enumerated() {
            let col = i % cols, row = i / cols
            let btn = NSButton(title: emoji, target: self, action: #selector(pick(_:)))
            btn.isBordered = false; btn.font = .systemFont(ofSize: 20); btn.tag = i
            btn.frame = NSRect(x: 12 + CGFloat(col) * 40, y: frame.height - 42 - CGFloat(row) * 36, width: 36, height: 34)
            addSubview(btn)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func pick(_ sender: NSButton) {
        guard emojis.indices.contains(sender.tag) else { return }
        onEmojiSelected?(emojis[sender.tag])
    }
}

enum ShapeStrokePreviewShape { case rectangle, ellipse }

private final class ColorSwatchView: NSView {
    let color: NSColor
    var isSelected = false { didSet { needsDisplay = true } }
    var onSelect: ((NSColor) -> Void)?
    init(frame: NSRect, color: NSColor) { self.color = color; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onSelect?(color) }
    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3))
        color.setFill(); dot.fill()
        NSColor(white: 0, alpha: 0.16).setStroke(); dot.lineWidth = 0.75; dot.stroke()
        if isSelected {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            toolbarConfirmGreen.setStroke(); ring.lineWidth = 1.6; ring.stroke()
        }
    }
}

final class ColorSizeSubToolbar: NSView {
    static let paletteColors: [NSColor] = EditorStyleDefaults.paletteColors
    private static let sliderWidth: CGFloat = 112

    var onColorChanged: ((NSColor) -> Void)?
    var onSizeBegan: (() -> Void)?
    var onSizeChanged: ((CGFloat) -> Void)?
    var onSizeEnded: (() -> Void)?
    var onShapeFillModeChanged: ((ShapeFillMode) -> Void)?
    var onShapeStrokeStyleChanged: ((ShapeStrokeStyle) -> Void)?
    var onArrowStyleChanged: ((ArrowStyle) -> Void)?

    private var currentColor: NSColor
    private var swatches: [ColorSwatchView] = []
    private let strokeOptions: [ShapeStrokeStyle]

    static func preferredWidth(
        sizes: [CGFloat],
        dynamicColor: NSColor? = nil,
        showsShapeFillModes: Bool = false,
        showsShapeStrokeStyles: Bool = false,
        shapeStrokePreviewShape: ShapeStrokePreviewShape = .rectangle,
        showsArrowStyles: Bool = false
    ) -> CGFloat {
        let colors = Self.paletteColors.count + (dynamicColor != nil ? 1 : 0)
        var w: CGFloat = 10 + CGFloat(colors) * 24 + 10 + sliderWidth + 10
        if showsShapeFillModes { w += 108 }
        if showsShapeStrokeStyles { w += shapeStrokePreviewShape == .rectangle ? 104 : 74 }
        if showsArrowStyles { w += 126 }
        return w
    }

    init(
        frame: NSRect,
        sizes: [CGFloat] = [2, 4, 6],
        currentColor: NSColor = .red,
        dynamicColor: NSColor? = nil,
        currentSize: CGFloat = 3,
        sizeMinValue: CGFloat = CGFloat(Defaults.editorLineWidthMin),
        sizeMaxValue: CGFloat = CGFloat(Defaults.editorLineWidthMax),
        shapeFillMode: ShapeFillMode? = nil,
        shapeStrokeStyle: ShapeStrokeStyle? = nil,
        shapeStrokePreviewShape: ShapeStrokePreviewShape = .rectangle,
        arrowStyle: ArrowStyle? = nil
    ) {
        self.currentColor = currentColor
        self.strokeOptions = shapeStrokePreviewShape == .rectangle ? ShapeStrokeStyle.allCases : [.standard, .handDrawn]
        super.init(frame: frame)
        var x: CGFloat = 10
        let midY = bounds.midY
        var allColors = Self.paletteColors
        if let dynamicColor { allColors.append(dynamicColor) }
        for color in allColors {
            let sw = ColorSwatchView(frame: NSRect(x: floor(x), y: floor(midY - 10), width: 20, height: 20), color: color)
            sw.isSelected = colorsMatch(color, currentColor)
            sw.onSelect = { [weak self] c in self?.pickColor(c) }
            addSubview(sw); swatches.append(sw); x += 24
        }
        addSubview(makeThinDivider(x: x + 2, height: 16, barHeight: bounds.height)); x += 10

        let slider = HUDSlider(value: Double(currentSize), minValue: Double(sizeMinValue), maxValue: Double(sizeMaxValue), target: self, action: #selector(sliderChanged(_:)))
        slider.isContinuous = true
        slider.frame = NSRect(x: floor(x), y: floor(midY - HUDSlider.preferredHeight / 2), width: Self.sliderWidth, height: HUDSlider.preferredHeight)
        slider.onEditingBegan = { [weak self] in self?.onSizeBegan?() }
        slider.onEditingEnded = { [weak self] in self?.onSizeEnded?() }
        addSubview(slider); x += Self.sliderWidth + 8

        if let shapeFillMode {
            addSubview(makeThinDivider(x: x, height: 16, barHeight: bounds.height)); x += 8
            let seg = NSSegmentedControl(labels: ["框", "实", "透"], trackingMode: .selectOne, target: self, action: #selector(fillChanged(_:)))
            seg.controlSize = .small; seg.selectedSegment = ShapeFillMode.allCases.firstIndex(of: shapeFillMode) ?? 0
            seg.frame = NSRect(x: floor(x), y: floor(midY - 11), width: 92, height: 22)
            addSubview(seg); x += 100
        }
        if let shapeStrokeStyle {
            addSubview(makeThinDivider(x: x, height: 16, barHeight: bounds.height)); x += 8
            let labels = strokeOptions.map { $0 == .standard ? "直" : ($0 == .rounded ? "圆" : "虚") }
            let segW: CGFloat = CGFloat(labels.count) * 30
            let seg = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: self, action: #selector(strokeChanged(_:)))
            seg.controlSize = .small; seg.selectedSegment = strokeOptions.firstIndex(of: shapeStrokeStyle) ?? 0
            seg.frame = NSRect(x: floor(x), y: floor(midY - 11), width: segW, height: 22)
            addSubview(seg); x += segW + 8
        }
        if let arrowStyle {
            addSubview(makeThinDivider(x: x, height: 16, barHeight: bounds.height)); x += 8
            let seg = NSSegmentedControl(labels: ["单", "双", "细", "点"], trackingMode: .selectOne, target: self, action: #selector(arrowChanged(_:)))
            seg.controlSize = .small; seg.selectedSegment = ArrowStyle.allCases.firstIndex(of: arrowStyle) ?? 0
            seg.frame = NSRect(x: floor(x), y: floor(midY - 11), width: 112, height: 22)
            addSubview(seg)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { drawCleanSubToolbarSurface(in: bounds) }

    private func pickColor(_ c: NSColor) {
        currentColor = c
        for sw in swatches { sw.isSelected = colorsMatch(sw.color, c) }
        onColorChanged?(c)
    }
    private func colorsMatch(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let ra = a.usingColorSpace(.sRGB), let rb = b.usingColorSpace(.sRGB) else { return a == b }
        return abs(ra.redComponent - rb.redComponent) < 0.02 && abs(ra.greenComponent - rb.greenComponent) < 0.02 && abs(ra.blueComponent - rb.blueComponent) < 0.02
    }
    @objc private func sliderChanged(_ s: HUDSlider) { onSizeChanged?(CGFloat(s.doubleValue)) }
    @objc private func fillChanged(_ s: NSSegmentedControl) {
        guard ShapeFillMode.allCases.indices.contains(s.selectedSegment) else { return }
        onShapeFillModeChanged?(ShapeFillMode.allCases[s.selectedSegment])
    }
    @objc private func strokeChanged(_ s: NSSegmentedControl) {
        guard strokeOptions.indices.contains(s.selectedSegment) else { return }
        onShapeStrokeStyleChanged?(strokeOptions[s.selectedSegment])
    }
    @objc private func arrowChanged(_ s: NSSegmentedControl) {
        guard ArrowStyle.allCases.indices.contains(s.selectedSegment) else { return }
        onArrowStyleChanged?(ArrowStyle.allCases[s.selectedSegment])
    }
}

final class MosaicSubToolbar: NSView {
    private var currentStyle: MosaicStyle
    private var currentBlockSize: CGFloat
    private var currentBlurRadius: CGFloat
    var onAdjustmentBegan: (() -> Void)?
    var onSettingsChanged: ((MosaicStyle, CGFloat, CGFloat) -> Void)?
    var onAdjustmentEnded: (() -> Void)?

    private var slider: HUDSlider!
    private var styleButtons: [ToolButton] = []
    static let preferredWidth: CGFloat = 252

    init(frame: NSRect, style: MosaicStyle, blockSize: CGFloat, blurRadius: CGFloat) {
        self.currentStyle = style; self.currentBlockSize = blockSize; self.currentBlurRadius = blurRadius
        super.init(frame: frame)
        var x: CGFloat = 10
        let midY = bounds.midY
        for (idx, st) in [MosaicStyle.pixelate, .blur].enumerated() {
            let tip = st == .pixelate ? L10n.tipMosaic : L10n.mosaicBlur
            let btn = ToolButton(frame: NSRect(x: floor(x), y: floor(midY - 14), width: 28, height: 28),
                                 symbolName: st == .pixelate ? "square.grid.3x3" : "drop",
                                 normalColor: toolbarIconGray, selectedColor: toolbarConfirmGreen,
                                 iconImage: Self.makeStyleIcon(for: st))
            btn.tag = idx; btn.hoverTip = tip; btn.setAccessibilityLabel(tip)
            btn.target = self; btn.action = #selector(styleChanged(_:))
            addSubview(btn); styleButtons.append(btn); x += 30
        }
        addSubview(makeThinDivider(x: x + 4, height: 16, barHeight: bounds.height)); x += 14
        let s = HUDSlider(value: Double(currentBlockSize), minValue: Defaults.mosaicBlockSizeMin, maxValue: Defaults.mosaicBlockSizeMax, target: self, action: #selector(sliderChanged(_:)))
        s.isContinuous = true
        s.frame = NSRect(x: floor(x), y: floor(midY - HUDSlider.preferredHeight / 2), width: 154, height: HUDSlider.preferredHeight)
        s.onEditingBegan = { [weak self] in self?.onAdjustmentBegan?() }
        s.onEditingEnded = { [weak self] in self?.onAdjustmentEnded?() }
        addSubview(s); slider = s
        updateControls()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { drawCleanSubToolbarSurface(in: bounds) }

    private static func makeStyleIcon(for style: MosaicStyle) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke(); NSColor.black.setFill()
            if style == .pixelate {
                let outer = NSBezierPath(roundedRect: NSRect(x: 2.5, y: 2.5, width: 13, height: 13), xRadius: 1.5, yRadius: 1.5)
                outer.lineWidth = 1.1; outer.stroke()
                NSRect(x: 2.8, y: 2.8, width: 6.2, height: 6.2).fill()
                NSRect(x: 9.0, y: 9.0, width: 6.2, height: 6.2).fill()
            } else {
                let outer = NSBezierPath(ovalIn: NSRect(x: 2.5, y: 2.5, width: 13, height: 13))
                outer.lineWidth = 1.1; outer.setLineDash([2.0, 2.0], count: 2, phase: 0); outer.stroke()
                let mid = NSBezierPath(ovalIn: NSRect(x: 5.5, y: 5.5, width: 7, height: 7))
                mid.lineWidth = 1.05; mid.stroke()
                NSBezierPath(ovalIn: NSRect(x: 7.75, y: 7.75, width: 2.5, height: 2.5)).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    @objc private func styleChanged(_ sender: ToolButton) {
        let style: MosaicStyle = sender.tag == 0 ? .pixelate : .blur
        guard style != currentStyle else { return }
        onAdjustmentBegan?()
        currentStyle = style
        updateControls()
        onSettingsChanged?(currentStyle, currentBlockSize, currentBlurRadius)
        onAdjustmentEnded?()
    }

    private func updateControls() {
        let isBlur = currentStyle == .blur
        for (i, b) in styleButtons.enumerated() { b.isSelected = (i == 1) == isBlur }
        slider.minValue = isBlur ? Defaults.mosaicBlurRadiusMin : Defaults.mosaicBlockSizeMin
        slider.maxValue = isBlur ? Defaults.mosaicBlurRadiusMax : Defaults.mosaicBlockSizeMax
        slider.doubleValue = Double(isBlur ? currentBlurRadius : currentBlockSize)
        let tip = isBlur ? L10n.mosaicBlurAmount : L10n.mosaicGranularity
        slider.toolTip = tip; slider.setAccessibilityLabel(tip)
    }

    @objc private func sliderChanged(_ sender: HUDSlider) {
        let value = CGFloat(min(max(sender.doubleValue, sender.minValue), sender.maxValue))
        if currentStyle == .blur { currentBlurRadius = value } else { currentBlockSize = value }
        onSettingsChanged?(currentStyle, currentBlockSize, currentBlurRadius)
    }
}

final class TextSubToolbar: NSView {
    var onColorChanged: ((NSColor) -> Void)?
    var onFontSizeBegan: (() -> Void)?
    var onFontSizeChanged: ((CGFloat) -> Void)?
    var onFontSizeEnded: (() -> Void)?
    var onFontNameChanged: ((String?) -> Void)?
    var onFontMenuClosed: (() -> Void)?
    var onStrokeChanged: ((Bool) -> Void)?
    var onCalloutChanged: ((Bool) -> Void)?

    private var swatches: [ColorSwatchView] = []
    private var fontChoices: [String?] = [nil]

    static func preferredWidth(dynamicColor: NSColor? = nil) -> CGFloat {
        let colors = ColorSizeSubToolbar.paletteColors.count + (dynamicColor != nil ? 1 : 0)
        return 10 + 96 + 10 + 108 + 10 + CGFloat(colors) * 24 + 10 + 96
    }

    init(frame: NSRect, currentColor: NSColor, currentFontSize: CGFloat, currentFontName: String?,
         dynamicColor: NSColor? = nil, strokeEnabled: Bool, calloutEnabled: Bool) {
        super.init(frame: frame)
        var x: CGFloat = 10
        let midY = bounds.midY

        let popup = NSPopUpButton(frame: NSRect(x: floor(x), y: floor(midY - 11), width: 96, height: 22), pullsDown: false)
        popup.controlSize = .small
        fontChoices = [nil] + FontCatalog.families.prefix(16).map { Optional($0) }
        for f in fontChoices { popup.addItem(withTitle: FontCatalog.title(for: f)) }
        if let idx = fontChoices.firstIndex(of: currentFontName) { popup.selectItem(at: idx) }
        popup.target = self; popup.action = #selector(fontChanged(_:))
        addSubview(popup); x += 102

        let slider = HUDSlider(value: Double(currentFontSize), minValue: Defaults.textFontSizeMin, maxValue: Defaults.textFontSizeMax, target: self, action: #selector(fontSizeChanged(_:)))
        slider.isContinuous = true
        slider.frame = NSRect(x: floor(x), y: floor(midY - HUDSlider.preferredHeight / 2), width: 108, height: HUDSlider.preferredHeight)
        slider.onEditingBegan = { [weak self] in self?.onFontSizeBegan?() }
        slider.onEditingEnded = { [weak self] in self?.onFontSizeEnded?() }
        addSubview(slider); x += 116

        var allColors = ColorSizeSubToolbar.paletteColors
        if let dynamicColor { allColors.append(dynamicColor) }
        for c in allColors {
            let sw = ColorSwatchView(frame: NSRect(x: floor(x), y: floor(midY - 10), width: 20, height: 20), color: c)
            sw.isSelected = (c == currentColor)
            sw.onSelect = { [weak self] col in
                self?.swatches.forEach { $0.isSelected = ($0.color == col) }
                self?.onColorChanged?(col)
            }
            addSubview(sw); swatches.append(sw); x += 24
        }

        let strokeBtn = NSButton(checkboxWithTitle: "描边", target: self, action: #selector(strokeToggled(_:)))
        strokeBtn.controlSize = .small; strokeBtn.state = strokeEnabled ? .on : .off
        strokeBtn.frame = NSRect(x: floor(x + 4), y: floor(midY - 9), width: 46, height: 18)
        addSubview(strokeBtn); x += 50

        let calloutBtn = NSButton(checkboxWithTitle: "气泡", target: self, action: #selector(calloutToggled(_:)))
        calloutBtn.controlSize = .small; calloutBtn.state = calloutEnabled ? .on : .off
        calloutBtn.frame = NSRect(x: floor(x), y: floor(midY - 9), width: 48, height: 18)
        addSubview(calloutBtn)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) { drawCleanSubToolbarSurface(in: bounds) }
    @objc private func fontChanged(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        if fontChoices.indices.contains(i) { onFontNameChanged?(fontChoices[i]) }
        onFontMenuClosed?()
    }
    @objc private func fontSizeChanged(_ s: HUDSlider) { onFontSizeChanged?(CGFloat(s.doubleValue)) }
    @objc private func strokeToggled(_ b: NSButton) { onStrokeChanged?(b.state == .on) }
    @objc private func calloutToggled(_ b: NSButton) { onCalloutChanged?(b.state == .on) }
}

// MARK: - HUD Slider (Crisp uniform 3pt horizontal track + white pill readout)

final class HUDSlider: NSControl {
    var minValue: Double
    var maxValue: Double
    var onEditingBegan: (() -> Void)?
    var onEditingEnded: (() -> Void)?

    override var doubleValue: Double {
        get { value }
        set { setValue(newValue, notify: false) }
    }
    override var isEnabled: Bool {
        didSet { if !isEnabled { isDragging = false }; needsDisplay = true }
    }

    private var value: Double
    private var isDragging = false { didSet { needsDisplay = true } }
    static let preferredHeight: CGFloat = 24
    private let trackHeight: CGFloat = 3
    private let knobHeight: CGFloat = 18
    private let knobMinWidth: CGFloat = 30
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

    init(frame: NSRect = .zero, value: Double, minValue: Double, maxValue: Double, target: AnyObject?, action: Selector?) {
        self.minValue = minValue; self.maxValue = maxValue
        self.value = min(max(value, minValue), maxValue)
        super.init(frame: frame)
        self.target = target; self.action = action; wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.preferredHeight) }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isEnabled }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        let track = currentTrackRect
        let r = trackHeight / 2
        NSColor(srgbRed: 0.88, green: 0.89, blue: 0.90, alpha: alpha).setFill()
        NSBezierPath(roundedRect: track, xRadius: r, yRadius: r).fill()

        let cx = track.minX + normalizedValue * track.width
        if cx > track.minX {
            toolbarConfirmGreen.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(trackHeight, cx - track.minX), height: track.height), xRadius: r, yRadius: r).fill()
        }

        let kw = currentKnobWidth
        let knob = NSRect(x: floor(cx - kw / 2), y: floor(bounds.midY - knobHeight / 2), width: kw, height: knobHeight)
        let knobPath = NSBezierPath(roundedRect: knob, xRadius: knobHeight / 2, yRadius: knobHeight / 2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16 * alpha)
        shadow.shadowBlurRadius = 2.5; shadow.shadowOffset = NSSize(width: 0, height: -1); shadow.set()
        NSColor.white.withAlphaComponent(alpha).setFill(); knobPath.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(srgbRed: 0.80, green: 0.82, blue: 0.84, alpha: alpha).setStroke()
        knobPath.lineWidth = 0.75; knobPath.stroke()

        let attr = NSAttributedString(string: "\(Int(value.rounded()))", attributes: [.font: valueFont, .foregroundColor: toolbarIconGray.withAlphaComponent(alpha)])
        let sz = attr.size()
        attr.draw(in: NSRect(x: floor(knob.midX - sz.width / 2), y: floor(knob.midY - sz.height / 2), width: ceil(sz.width), height: ceil(sz.height)))
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self); isDragging = true; onEditingBegan?(); updateValue(with: event, notify: true)
    }
    override func mouseDragged(with event: NSEvent) { if isEnabled { updateValue(with: event, notify: isContinuous) } }
    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { isDragging = false; return }
        updateValue(with: event, notify: true); isDragging = false; onEditingEnded?()
    }
    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        let step = max((maxValue - minValue) / (event.modifierFlags.contains(.shift) ? 20 : 100), 0.5)
        switch Int(event.keyCode) {
        case kVK_LeftArrow, kVK_DownArrow: onEditingBegan?(); setValue(value - step, notify: true); onEditingEnded?()
        case kVK_RightArrow, kVK_UpArrow: onEditingBegan?(); setValue(value + step, notify: true); onEditingEnded?()
        default: super.keyDown(with: event)
        }
    }

    private var normalizedValue: CGFloat { maxValue > minValue ? CGFloat((value - minValue) / (maxValue - minValue)) : 0 }
    private var currentKnobWidth: CGFloat {
        let w = [minValue, maxValue, value].map { ceil(("\(Int($0.rounded()))" as NSString).size(withAttributes: [.font: valueFont]).width) }.max() ?? 0
        return max(knobMinWidth, w + 10)
    }
    private var currentTrackRect: NSRect {
        let kw = currentKnobWidth
        return NSRect(x: floor(kw / 2), y: floor(bounds.midY - trackHeight / 2), width: max(1, floor(bounds.width - kw)), height: trackHeight)
    }
    private func updateValue(with event: NSEvent, notify: Bool) {
        let p = convert(event.locationInWindow, from: nil)
        let t = currentTrackRect
        let norm = max(0, min(1, (p.x - t.minX) / t.width))
        setValue(minValue + Double(norm) * (maxValue - minValue), notify: notify)
    }
    private func setValue(_ newValue: Double, notify: Bool) {
        value = min(max(newValue, minValue), maxValue); needsDisplay = true
        if notify, let action { sendAction(action, to: target) }
    }
}

// MARK: - Selection Chrome Overlay

/// Sits above the editor's `canvasScrollView` (so the dashed border + handles
/// stay visible even when beautify expands the canvas frame with a gradient
/// background). Empty space falls through; only handle hits are claimed, and
/// they drive `SelectionView`'s external resize API so the rest of the editor
/// reuses the existing resize → relayout pipeline.
final class SelectionChromeOverlay: NSView {
    weak var selectionView: SelectionView?

    private(set) var selectionRectInView: NSRect = .zero
    private(set) var isActiveAndVisible: Bool = false

    private let accentColor = NSColor(red: 0, green: 212.0/255.0, blue: 106.0/255.0, alpha: 1.0)
    private let handleSize: CGFloat = 8
    private let handleHitSize: CGFloat = 12
    private let borderWidth: CGFloat = 2.0
    private let dashPattern: [CGFloat] = [6, 4]

    private var dragHandle: SelectionView.HandlePosition?
    private var dragOriginalRect: NSRect = .zero

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(rect: NSRect, active: Bool) {
        let changed = (rect != selectionRectInView) || (active != isActiveAndVisible)
        selectionRectInView = rect
        isActiveAndVisible = active
        if changed {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isActiveAndVisible else { return }
        let positions = SelectionView.handlePositions(for: selectionRectInView)
        for (index, handle) in SelectionView.HandlePosition.allCases.enumerated() {
            let position = positions[index]
            let cursorRect = NSRect(
                x: position.x - handleHitSize / 2,
                y: position.y - handleHitSize / 2,
                width: handleHitSize,
                height: handleHitSize
            ).intersection(bounds)
            if !cursorRect.isNull {
                addCursorRect(
                    cursorRect,
                    cursor: SelectionView.cursorForHandle(handle)
                )
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isActiveAndVisible else { return nil }
        // `point` is in the superview's coordinate space.
        let local = convert(point, from: superview)
        guard SelectionView.hitTestHandle(
            point: local,
            rect: selectionRectInView,
            hitSize: handleHitSize
        ) != nil else {
            return nil
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let handle = SelectionView.hitTestHandle(
            point: point,
            rect: selectionRectInView,
            hitSize: handleHitSize
        ) else { return }
        dragHandle = handle
        dragOriginalRect = selectionRectInView
        SelectionView.setCursorForHandle(handle)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let handle = dragHandle, let selectionView else { return }
        SelectionView.setCursorForHandle(handle)
        let point = convert(event.locationInWindow, from: nil)
        selectionView.resizeByExternalDrag(
            handle: handle,
            originalRect: dragOriginalRect,
            currentPoint: point
        )
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        defer {
            dragHandle = nil
            updateCursor(at: point)
        }
        guard dragHandle != nil, let selectionView else { return }
        selectionView.finalizeExternalResize()
    }

    override func mouseMoved(with event: NSEvent) {
        guard isActiveAndVisible else { return }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    private func updateCursor(at point: NSPoint) {
        guard isActiveAndVisible else { return }
        if let handle = SelectionView.hitTestHandle(
            point: point,
            rect: selectionRectInView,
            hitSize: handleHitSize
        ) {
            SelectionView.setCursorForHandle(handle)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isActiveAndVisible,
              selectionRectInView.width > 0,
              selectionRectInView.height > 0,
              let context = NSGraphicsContext.current?.cgContext
        else { return }

        let rect = selectionRectInView
        context.saveGState()
        defer { context.restoreGState() }

        context.setStrokeColor(accentColor.cgColor)
        context.setLineWidth(borderWidth)
        context.setLineDash(phase: 0, lengths: dashPattern)
        context.stroke(rect.insetBy(dx: -1, dy: -1))
        context.setLineDash(phase: 0, lengths: [])

        for pos in SelectionView.handlePositions(for: rect) {
            let handleRect = NSRect(
                x: pos.x - handleSize / 2,
                y: pos.y - handleSize / 2,
                width: handleSize,
                height: handleSize
            )
            context.setFillColor(accentColor.cgColor)
            context.fillEllipse(in: handleRect)
        }

        // The SelectionView draws its own size label underneath, but the
        // editor image/beautify frame covers it. Re-draw it here, above the
        // frame, preserving the original-pixel label used by fixed images.
        SelectionView.drawSizeLabel(
            context: context,
            rect: rect,
            text: selectionView?.selectionSizeLabelOverride
        )
    }
}
