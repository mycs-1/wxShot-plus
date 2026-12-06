import AppKit

/// Compact color-picker loupe shown while dragging a screenshot selection.
final class MagnifierLensPanelWindow: NSPanel {
    enum Format { case hex, rgb }
    struct Sample: Equatable { let r: Int; let g: Int; let b: Int }

    private static weak var current: MagnifierLensPanelWindow?
    private static let panelSize = NSSize(width: 136, height: 184)
    private let lensView: LensView

    init() {
        self.lensView = LensView(frame: NSRect(origin: .zero, size: Self.panelSize))
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver + 1
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        sharingType = .readOnly
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = lensView
    }

    func show() {
        if let old = Self.current, old !== self { old.dismiss() }
        Self.current = self
        orderFrontRegardless()
        positionNear(NSEvent.mouseLocation)
    }

    func dismiss() {
        lensView.clearSnapshot()
        orderOut(nil)
        close()
    }

    func update(snapshot: CGImage?, screenFrame: NSRect, mouseLocation: NSPoint, format: Format) {
        guard let snapshot, screenFrame.width > 0, screenFrame.height > 0 else {
            orderOut(nil)
            return
        }
        if !isVisible { orderFrontRegardless() }
        let nx = min(max(0, (mouseLocation.x - screenFrame.minX) / screenFrame.width), 1)
        let ny = min(max(0, (mouseLocation.y - screenFrame.minY) / screenFrame.height), 1)
        let px = min(snapshot.width - 1, max(0, Int(floor(nx * CGFloat(snapshot.width)))))
        let pyTop = min(snapshot.height - 1, max(0, Int(floor((1 - ny) * CGFloat(snapshot.height)))))
        let sample = Self.samplePixel(in: snapshot, x: px, yTop: pyTop)
        lensView.update(snapshot: snapshot, px: px, pyTop: pyTop, sample: sample, format: format)
        positionNear(mouseLocation)
    }

    func setFormat(_ format: Format) { lensView.format = format }
    func refreshDisplay() { lensView.needsDisplay = true }
    var currentSample: Sample? { lensView.currentSample }

    private func positionNear(_ mouse: NSPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let bounds = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = mouse.x + 18
        var y = mouse.y - Self.panelSize.height - 18
        if x + Self.panelSize.width > bounds.maxX - 8 { x = mouse.x - Self.panelSize.width - 18 }
        if y < bounds.minY + 8 { y = mouse.y + 18 }
        setFrameOrigin(NSPoint(x: floor(x), y: floor(y)))
    }

    private static func samplePixel(in image: CGImage, x: Int, yTop: Int) -> Sample {
        guard let cropped = image.cropping(to: CGRect(x: x, y: yTop, width: 1, height: 1)) else {
            return Sample(r: 0, g: 0, b: 0)
        }
        var px: [UInt8] = [0, 0, 0, 0]
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return Sample(r: 0, g: 0, b: 0)
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Sample(r: Int(px[0]), g: Int(px[1]), b: Int(px[2]))
    }

    private final class LensView: NSView {
        private var snapshot: CGImage?
        private var px = 0
        private var pyTop = 0
        private(set) var currentSample: Sample?
        var format: Format = .hex { didSet { needsDisplay = true } }

        func clearSnapshot() { snapshot = nil }

        func update(snapshot: CGImage, px: Int, pyTop: Int, sample: Sample, format: Format) {
            self.snapshot = snapshot
            self.px = px
            self.pyTop = pyTop
            self.currentSample = sample
            self.format = format
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let bg = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
            NSColor(white: 0.12, alpha: 0.94).setFill()
            bg.fill()

            let previewRect = NSRect(x: 0, y: bounds.height - bounds.width, width: bounds.width, height: bounds.width)
            if let snapshot {
                let grid = 15
                let crop = CGRect(x: px - grid / 2, y: pyTop - grid / 2, width: grid, height: grid)
                if let sub = snapshot.cropping(to: crop) {
                    ctx.saveGState()
                    ctx.addPath(CGPath(roundedRect: previewRect, cornerWidth: 8, cornerHeight: 8, transform: nil))
                    ctx.clip()
                    ctx.interpolationQuality = .none
                    ctx.draw(sub, in: previewRect)
                    ctx.restoreGState()
                }
                let cell = previewRect.width / CGFloat(grid)
                let centerBox = NSRect(
                    x: floor(previewRect.midX - cell / 2),
                    y: floor(previewRect.midY - cell / 2),
                    width: ceil(cell),
                    height: ceil(cell)
                )
                toolbarConfirmGreen.setStroke()
                let boxPath = NSBezierPath(rect: centerBox)
                boxPath.lineWidth = 1.5
                boxPath.stroke()
            }

            if let s = currentSample {
                let text = format == .hex
                    ? String(format: "#%02X%02X%02X", s.r, s.g, s.b)
                    : L10n.magnifierLensPanelRgbString(r: s.r, g: s.g, b: s.b)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.white,
                ]
                let hintAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10),
                    .foregroundColor: NSColor(white: 0.72, alpha: 1),
                ]
                NSColor(srgbRed: CGFloat(s.r) / 255, green: CGFloat(s.g) / 255, blue: CGFloat(s.b) / 255, alpha: 1).setFill()
                NSBezierPath(roundedRect: NSRect(x: 10, y: 26, width: 12, height: 12), xRadius: 3, yRadius: 3).fill()
                (text as NSString).draw(at: NSPoint(x: 28, y: 25), withAttributes: attrs)
                (L10n.wxLensCopyHint as NSString).draw(at: NSPoint(x: 10, y: 8), withAttributes: hintAttrs)
            }
        }
    }
}
