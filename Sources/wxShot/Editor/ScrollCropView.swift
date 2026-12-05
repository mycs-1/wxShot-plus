import AppKit

/// Interactive top/bottom crop overlay for stitched long screenshots.
final class ScrollCropView: NSView {
    private let image: NSImage
    private var topRatio: CGFloat = 0
    private var bottomRatio: CGFloat = 1
    private enum DragEdge { case top, bottom }
    private var dragging: DragEdge?

    init(frame: NSRect, image: NSImage) {
        self.image = image
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var displayRect: NSRect {
        let avail = bounds.insetBy(dx: 48, dy: 64)
        guard image.size.width > 0, image.size.height > 0, avail.width > 0, avail.height > 0 else { return avail }
        let scale = min(avail.width / image.size.width, avail.height / image.size.height, 1.0)
        let w = floor(image.size.width * scale), h = floor(image.size.height * scale)
        return NSRect(x: floor(bounds.midX - w / 2), y: floor(bounds.midY - h / 2), width: w, height: h)
    }

    private var topY: CGFloat { displayRect.maxY - topRatio * displayRect.height }
    private var bottomY: CGFloat { displayRect.maxY - bottomRatio * displayRect.height }

    func croppedImage() -> NSImage {
        guard let cg = image.cgImagePreservingBacking() else { return image }
        let y0 = max(0, min(cg.height - 1, Int(floor(topRatio * CGFloat(cg.height)))))
        let y1 = max(y0 + 1, min(cg.height, Int(ceil(bottomRatio * CGFloat(cg.height)))))
        let rect = CGRect(x: 0, y: y0, width: cg.width, height: y1 - y0)
        guard let cropped = cg.cropping(to: rect) else { return image }
        let scale = CGFloat(cg.height) / max(1, image.size.height)
        return NSImage(cgImage: cropped, size: NSSize(width: image.size.width, height: CGFloat(cropped.height) / scale))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.62).setFill()
        bounds.fill()
        let rect = displayRect
        image.draw(in: rect)

        NSColor.black.withAlphaComponent(0.55).setFill()
        NSRect(x: rect.minX, y: topY, width: rect.width, height: max(0, rect.maxY - topY)).fill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, bottomY - rect.minY)).fill()

        toolbarConfirmGreen.setStroke()
        let cropBox = NSRect(x: rect.minX, y: bottomY, width: rect.width, height: max(1, topY - bottomY))
        let path = NSBezierPath(rect: cropBox)
        path.lineWidth = 2; path.stroke()

        toolbarConfirmGreen.setFill()
        for y in [topY, bottomY] {
            NSBezierPath(roundedRect: NSRect(x: rect.midX - 24, y: y - 3, width: 48, height: 6), xRadius: 3, yRadius: 3).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if abs(p.y - topY) <= 14 { dragging = .top }
        else if abs(p.y - bottomY) <= 14 { dragging = .bottom }
        else { dragging = nil }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragging else { return }
        let rect = displayRect
        guard rect.height > 1 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let ratio = min(1, max(0, (rect.maxY - p.y) / rect.height))
        let minSpan: CGFloat = 0.05
        if dragging == .top { topRatio = min(ratio, bottomRatio - minSpan) }
        else { bottomRatio = max(ratio, topRatio + minSpan) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { dragging = nil }
}
