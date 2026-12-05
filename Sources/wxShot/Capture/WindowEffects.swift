import AppKit
import CoreGraphics

enum WindowEffects {
    static let cornerRadiusPoints: CGFloat = 12

    static func roundedCorners(_ image: NSImage, radiusPoints: CGFloat = cornerRadiusPoints) -> NSImage {
        guard let cg = image.cgImagePreservingBacking(), image.size.width > 0, image.size.height > 0 else { return image }
        let scale = CGFloat(cg.width) / max(1, image.size.width)
        guard let rep = makeRep(width: cg.width, height: cg.height, size: image.size),
              let gctx = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        let rect = NSRect(origin: .zero, size: image.size)
        let r = min(radiusPoints, min(rect.width, rect.height) / 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gctx
        let ctx = gctx.cgContext
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.clip()
        image.draw(in: rect, from: rect, operation: .copy, fraction: 1)
        gctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        _ = scale
        let out = NSImage(size: image.size)
        out.addRepresentation(rep)
        return out
    }

    static func clip(_ context: CGContext, toAlphaOf maskImage: NSImage, in rect: CGRect) -> Bool {
        guard let cg = maskImage.cgImagePreservingBacking() else { return false }
        context.clip(to: rect, mask: cg)
        return true
    }

    static func compositedWindowImage(
        snapshotImage: NSImage,
        directWindowImage: NSImage?,
        captureRect: CGRect,
        displayBounds: CGRect
    ) -> NSImage {
        if shouldBorrowDirectWindowAlpha(captureRect: captureRect, displayBounds: displayBounds),
           let directWindowImage,
           let srcCG = snapshotImage.cgImagePreservingBacking(),
           let maskCG = directWindowImage.cgImagePreservingBacking(),
           let rep = makeRep(width: srcCG.width, height: srcCG.height, size: snapshotImage.size),
           let gctx = NSGraphicsContext(bitmapImageRep: rep) {
            let rect = NSRect(origin: .zero, size: snapshotImage.size)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = gctx
            gctx.cgContext.clip(to: rect, mask: maskCG)
            snapshotImage.draw(in: rect, from: rect, operation: .copy, fraction: 1)
            gctx.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
            let out = NSImage(size: snapshotImage.size)
            out.addRepresentation(rep)
            return out
        }
        return roundedCorners(snapshotImage)
    }

    static func shouldBorrowDirectWindowAlpha(captureRect: CGRect, displayBounds: CGRect) -> Bool {
        let capture = captureRect.standardized
        let display = displayBounds.standardized
        guard capture.width > 0, capture.height > 0, display.width > 0, display.height > 0,
              !capture.isInfinite, !display.isInfinite else { return true }
        let spansWidth = capture.minX <= display.minX + 1 && capture.maxX >= display.maxX - 1
        let visible = capture.intersection(display)
        let fillsHeight = !visible.isNull && visible.height >= display.height * 0.9
        return !(spansWidth && fillsHeight)
    }

    static func withShadow(_ image: NSImage, size: CGFloat) -> NSImage {
        guard let cg = image.cgImagePreservingBacking(), image.size.width > 0, image.size.height > 0 else { return image }
        let scale = CGFloat(cg.width) / max(1, image.size.width)
        let pad = max(8, ceil(size * 1.4))
        let outSize = NSSize(width: image.size.width + pad * 2, height: image.size.height + pad * 2)
        guard let rep = makeRep(
            width: Int(ceil(outSize.width * scale)),
            height: Int(ceil(outSize.height * scale)),
            size: outSize
        ), let gctx = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gctx
        let ctx = gctx.cgContext
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.25),
            blur: size,
            color: NSColor.black.withAlphaComponent(0.32).cgColor
        )
        image.draw(in: NSRect(origin: NSPoint(x: pad, y: pad), size: image.size),
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .sourceOver, fraction: 1)
        gctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: outSize)
        out.addRepresentation(rep)
        return out
    }

    private static func makeRep(width: Int, height: Int, size: NSSize) -> NSBitmapImageRep? {
        guard width > 0, height > 0 else { return nil }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        rep?.size = size
        return rep
    }
}
