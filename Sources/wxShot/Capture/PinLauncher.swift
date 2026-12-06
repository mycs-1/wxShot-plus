import AppKit
import UniformTypeIdentifiers

/// Compact always-on-top pinned screenshot window: drag to move, scroll to zoom,
/// Option+scroll for opacity, hover actions (copy/save/edit/close), Esc to dismiss.
final class PinWindow: NSPanel {
    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss(); return }
        if event.modifierFlags.contains(.command), let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "c": (contentView as? PinContentView)?.copyImage(); return
            case "s": (contentView as? PinContentView)?.saveImage(); return
            case "w": dismiss(); return
            case "+", "=": (contentView as? PinContentView)?.stepZoom(by: 1.15); return
            case "-": (contentView as? PinContentView)?.stepZoom(by: 1 / 1.15); return
            case "0": (contentView as? PinContentView)?.resetZoom(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    func dismiss() {
        PinWindowManager.shared.remove(self)
        contentView = nil
        orderOut(nil)
        close()
    }
}

final class PinWindowManager {
    static let shared = PinWindowManager()
    private var windows: [PinWindow] = []
    private init() {}

    func add(_ window: PinWindow) { windows.append(window) }
    func remove(_ window: PinWindow) { windows.removeAll { $0 === window } }
}

enum PinLauncher {
    static func pin(image: NSImage, at origin: NSPoint) {
        let size = fittedSize(for: image.size)
        let frame = NSRect(origin: clampedOrigin(origin, size: size), size: size)
        let window = PinWindow(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.collectionBehavior = Defaults.pinAcrossSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : [.moveToActiveSpace, .fullScreenAuxiliary]

        let view = PinContentView(frame: NSRect(origin: .zero, size: size), image: image, baseSize: size)
        window.contentView = view
        PinWindowManager.shared.add(window)
        window.orderFrontRegardless()
    }

    private static func fittedSize(for size: NSSize) -> NSSize {
        let maxRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let maxW = max(120, maxRect.width * 0.85)
        let maxH = max(120, maxRect.height * 0.85)
        guard size.width > 0, size.height > 0 else { return NSSize(width: 200, height: 200) }
        let scale = min(1.0, min(maxW / size.width, maxH / size.height))
        return NSSize(width: max(48, floor(size.width * scale)), height: max(48, floor(size.height * scale)))
    }

    private static func clampedOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(origin) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return origin }
        let x = min(max(origin.x, visible.minX + 8), max(visible.minX + 8, visible.maxX - size.width - 8))
        let y = min(max(origin.y, visible.minY + 8), max(visible.minY + 8, visible.maxY - size.height - 8))
        return NSPoint(x: floor(x), y: floor(y))
    }
}

private final class PinContentView: NSView {
    private let image: NSImage
    private let baseSize: NSSize
    private var zoom: CGFloat = 1.0
    private var bar: NSStackView!
    private var tracker: NSTrackingArea?

    init(frame: NSRect, image: NSImage, baseSize: NSSize) {
        self.image = image
        self.baseSize = baseSize
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        setupToolbar()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupToolbar() {
        let copyBtn = makeBtn("doc.on.doc", tip: L10n.ocrCopy, action: #selector(copyImage))
        let saveBtn = makeBtn("square.and.arrow.down", tip: L10n.tipSave, action: #selector(saveImage))
        let editBtn = makeBtn("pencil", tip: L10n.tipPen, action: #selector(editImage))
        let closeBtn = makeBtn("xmark", tip: L10n.tipCancel, action: #selector(closePin))
        let stack = NSStackView(views: [copyBtn, saveBtn, editBtn, closeBtn])
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        stack.layer?.cornerRadius = 8
        stack.layer?.borderColor = NSColor(white: 0.85, alpha: 1).cgColor
        stack.layer?.borderWidth = 0.5
        stack.isHidden = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        bar = stack
    }

    private func makeBtn(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.isBordered = false
        btn.bezelStyle = .regularSquare
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        btn.contentTintColor = toolbarIconGray
        btn.toolTip = tip
        btn.target = self
        btn.action = action
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return btn
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracker { removeTrackingArea(tracker) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracker = area
    }

    override func mouseEntered(with event: NSEvent) { bar.isHidden = false }
    override func mouseExited(with event: NSEvent) { bar.isHidden = true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { copyImage(); return }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.ocrCopy, action: #selector(copyImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.tipSave, action: #selector(saveImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.tipCancel, action: #selector(closePin), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let window else { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.1 else { return }
        if event.modifierFlags.contains(.option) {
            window.alphaValue = min(1.0, max(0.2, window.alphaValue + delta * 0.01))
        } else {
            let factor: CGFloat = delta > 0 ? 1.06 : 1 / 1.06
            stepZoom(by: factor)
        }
    }

    func stepZoom(by factor: CGFloat) {
        applyZoom(min(4.0, max(0.25, zoom * factor)))
    }

    func resetZoom() { applyZoom(1.0) }

    private func applyZoom(_ next: CGFloat) {
        guard let window else { return }
        zoom = next
        let newSize = NSSize(width: max(48, floor(baseSize.width * zoom)), height: max(48, floor(baseSize.height * zoom)))
        let old = window.frame
        let newOrigin = NSPoint(x: floor(old.midX - newSize.width / 2), y: floor(old.midY - newSize.height / 2))
        window.setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSColor(white: 0, alpha: 0.14).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        border.lineWidth = 1
        border.stroke()
    }

    @objc func copyImage() {
        ClipboardManager.copyToClipboard(image: image)
        ToastWindow.show(on: window?.screen)
    }

    @objc func saveImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = FilenameTemplate.imageFileName(for: image, fileExtension: "png", consumeCounters: false)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url, let data = image.pngDataPreservingBacking() {
            try? data.write(to: url)
            ToastWindow.show(message: L10n.screenshotSaved(to: url.lastPathComponent), on: window?.screen)
        }
    }

    @objc func editImage() {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        _ = delegate.handlePinnedImageEditRequest(image) { [weak self] in
            (self?.window as? PinWindow)?.dismiss()
        }
    }

    @objc func closePin() {
        (window as? PinWindow)?.dismiss()
    }
}
