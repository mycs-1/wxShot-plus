import AppKit

/// Crisp pixel-aligned vector icons for the editor toolbar (iShot-inspired refined 1.1pt hairlines).
/// All icons share one unified 14x14pt optical bounding box (x: 3...17, y: 3...17 on a 20x20 grid)
/// and render directly into the live Retina CGContext with zero offscreen bitmap blur.
enum ToolbarIcons {
    static let side: CGFloat = 20
    private static let unit: CGFloat = 20

    static func hasVector(for id: ToolbarItemID) -> Bool {
        drawer(for: id) != nil
    }

    /// Draws the vector icon directly into `context` at native display scale inside `rect`.
    @discardableResult
    static func draw(
        _ id: ToolbarItemID,
        in rect: NSRect,
        color: NSColor,
        alpha: CGFloat = 1.0,
        in context: CGContext
    ) -> Bool {
        guard let drawBody = drawer(for: id) else { return false }
        context.saveGState()
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAlpha(alpha)

        let isFlipped = NSGraphicsContext.current?.isFlipped ?? false
        let scaleX = rect.width / unit
        let scaleY = rect.height / unit
        if isFlipped {
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: scaleX, y: scaleY)
        } else {
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: scaleX, y: -scaleY)
        }

        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsCtx
        color.setStroke()
        color.setFill()
        drawBody()
        NSGraphicsContext.restoreGraphicsState()

        context.restoreGState()
        return true
    }

    /// Template NSImage wrapper for NSMenu items (e.g. the "More" overflow menu).
    static func image(for id: ToolbarItemID) -> NSImage? {
        guard let drawBody = drawer(for: id) else { return nil }
        let size = NSSize(width: side, height: side)
        let img = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.scaleBy(x: rect.width / unit, y: rect.height / unit)
            NSColor.black.setStroke()
            NSColor.black.setFill()
            drawBody()
            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        return img
    }

    // MARK: - Vector Primitives (20x20 grid, unified 14x14 optical box, fine 1.1pt hairlines)

    private static func stroke(_ path: NSBezierPath, width: CGFloat = 1.1) {
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private static func line(_ points: [(CGFloat, CGFloat)], close: Bool = false) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: points[0].0, y: points[0].1))
        for p in points.dropFirst() { path.line(to: NSPoint(x: p.0, y: p.1)) }
        if close { path.close() }
        return path
    }

    private static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, r: CGFloat = 1.6) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    }

    private static func wen(cx: CGFloat, cy: CGFloat, s: CGFloat, width: CGFloat) {
        stroke(line([(cx, cy - s * 0.90), (cx, cy - s * 0.50)]), width: width)
        stroke(line([(cx - s * 0.56, cy - s * 0.50), (cx + s * 0.56, cy - s * 0.50)]), width: width)
        stroke(line([(cx - s * 0.42, cy - s * 0.34), (cx + s * 0.48, cy + s * 0.80)]), width: width)
        stroke(line([(cx + s * 0.42, cy - s * 0.34), (cx - s * 0.48, cy + s * 0.80)]), width: width)
    }

    private static func corners(inset: CGFloat, length: CGFloat) -> NSBezierPath {
        let a = inset, b = unit - inset, l = length
        let path = NSBezierPath()
        for (x, y, dx, dy) in [(a, a, 1.0, 1.0), (b, a, -1.0, 1.0), (a, b, 1.0, -1.0), (b, b, -1.0, -1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            path.move(to: NSPoint(x: x + dx * l, y: y))
            path.line(to: NSPoint(x: x + dx * 1.4, y: y))
            path.curve(to: NSPoint(x: x, y: y + dy * 1.4),
                       controlPoint1: NSPoint(x: x + dx * 0.4, y: y),
                       controlPoint2: NSPoint(x: x, y: y + dy * 0.4))
            path.line(to: NSPoint(x: x, y: y + dy * l))
        }
        return path
    }

    // MARK: - Unified 14x14pt Optical Grid Icons (iShot-style fine dark hairlines)

    private static func drawer(for id: ToolbarItemID) -> (() -> Void)? {
        switch id {
        case .rectangle:
            return { stroke(box(3.0, 3.8, 14.0, 12.4, r: 1.5)) }

        case .ellipse:
            return { stroke(NSBezierPath(ovalIn: NSRect(x: 2.9, y: 2.9, width: 14.2, height: 14.2))) }

        case .emoji:
            return {
                stroke(NSBezierPath(ovalIn: NSRect(x: 2.9, y: 2.9, width: 14.2, height: 14.2)))
                NSBezierPath(ovalIn: NSRect(x: 6.9, y: 7.4, width: 1.4, height: 1.4)).fill()
                NSBezierPath(ovalIn: NSRect(x: 11.7, y: 7.4, width: 1.4, height: 1.4)).fill()
                let mouth = NSBezierPath()
                mouth.move(to: NSPoint(x: 7.0, y: 11.4))
                mouth.curve(to: NSPoint(x: 13.0, y: 11.4),
                            controlPoint1: NSPoint(x: 8.0, y: 14.2),
                            controlPoint2: NSPoint(x: 12.0, y: 14.2))
                stroke(mouth, width: 1.05)
            }

        case .arrow:
            return {
                stroke(line([(3.4, 16.6), (16.6, 3.4)]))
                stroke(line([(9.6, 3.4), (16.6, 3.4), (16.6, 10.4)]))
            }

        case .pen:
            return {
                let body = NSBezierPath()
                body.move(to: NSPoint(x: 3.3, y: 16.7))
                body.line(to: NSPoint(x: 4.5, y: 12.8))
                body.line(to: NSPoint(x: 13.3, y: 4.0))
                body.curve(to: NSPoint(x: 15.5, y: 4.0),
                           controlPoint1: NSPoint(x: 13.9, y: 3.4),
                           controlPoint2: NSPoint(x: 14.9, y: 3.4))
                body.line(to: NSPoint(x: 16.0, y: 4.5))
                body.curve(to: NSPoint(x: 16.0, y: 6.7),
                           controlPoint1: NSPoint(x: 16.6, y: 5.1),
                           controlPoint2: NSPoint(x: 16.6, y: 6.1))
                body.line(to: NSPoint(x: 7.2, y: 15.5))
                body.close()
                stroke(body)
                stroke(line([(11.8, 5.5), (14.5, 8.2)]), width: 1.0)
            }

        case .mosaic:
            // Clean iShot-style crisp 2x2 mosaic square (no noisy miniature grid clutter)
            return {
                stroke(box(3.2, 3.2, 13.6, 13.6, r: 1.4))
                NSRect(x: 3.5, y: 3.5, width: 6.5, height: 6.5).fill()
                NSRect(x: 10.0, y: 10.0, width: 6.5, height: 6.5).fill()
            }

        case .text:
            // Clean iShot-style crisp serifless "A" glyph spanning 14pt optical height
            return {
                stroke(line([(4.2, 16.4), (10.0, 3.6), (15.8, 16.4)]), width: 1.15)
                stroke(line([(6.1, 12.4), (13.9, 12.4)]), width: 1.1)
            }

        case .numbered:
            // Crisp iShot-style thin circle + clean centered "1"
            return {
                stroke(NSBezierPath(ovalIn: NSRect(x: 2.9, y: 2.9, width: 14.2, height: 14.2)))
                stroke(line([(8.6, 7.8), (10.2, 6.2), (10.2, 13.8)]), width: 1.15)
                stroke(line([(8.2, 13.8), (12.2, 13.8)]), width: 1.1)
            }

        case .spotlight:
            // Crisp iShot-style nested double square "回"
            return {
                stroke(box(3.2, 3.2, 13.6, 13.6, r: 1.4), width: 1.1)
                stroke(box(6.6, 6.6, 6.8, 6.8, r: 0.8), width: 1.05)
            }

        case .screenshotTranslate:
            // Box-free airy diagonal "文" (top-left) + "A" (bottom-right) with clean minimal swap ticks
            // so every stroke has generous whitespace and stays razor-sharp at 1x/2x sizes.
            return {
                // Top-left crisp "文" (x: 3.0...10.2, y: 3.0...10.4)
                stroke(line([(6.6, 3.0), (6.6, 4.6)]), width: 1.15)
                stroke(line([(3.0, 4.8), (10.2, 4.8)]), width: 1.15)
                stroke(line([(8.6, 4.8), (4.0, 10.4)]), width: 1.1)
                stroke(line([(4.8, 5.8), (9.0, 10.4)]), width: 1.1)
                // Top-right minimal swap corner tick
                stroke(line([(12.4, 4.2), (15.4, 4.2), (15.4, 7.0)]), width: 1.05)
                // Bottom-left minimal swap corner tick
                stroke(line([(4.6, 13.0), (4.6, 15.8), (7.6, 15.8)]), width: 1.05)
                // Bottom-right crisp "A" (x: 10.4...17.0, y: 9.6...17.0)
                stroke(line([(10.6, 16.8), (13.7, 9.6), (16.8, 16.8)]), width: 1.15)
                stroke(line([(11.7, 14.5), (15.7, 14.5)]), width: 1.05)
            }

        case .ocr:
            // Clean fine-line viewfinder corners + open crisp 文
            return {
                stroke(corners(inset: 3.2, length: 3.6), width: 1.1)
                stroke(line([(10.0, 6.4), (10.0, 7.8)]), width: 1.1)
                stroke(line([(6.8, 8.0), (13.2, 8.0)]), width: 1.1)
                stroke(line([(11.8, 8.0), (7.6, 13.4)]), width: 1.05)
                stroke(line([(8.2, 8.9), (12.4, 13.4)]), width: 1.05)
            }

        case .scrollCapture:
            return {
                let frame = box(3.8, 3.2, 12.4, 13.6, r: 1.4)
                frame.setLineDash([2.1, 2.0], count: 2, phase: 0)
                stroke(frame, width: 1.05)
                stroke(line([(10.0, 6.2), (10.0, 13.8)]), width: 1.05)
                stroke(line([(7.9, 8.3), (10.0, 6.2), (12.1, 8.3)]), width: 1.05)
                stroke(line([(7.9, 11.7), (10.0, 13.8), (12.1, 11.7)]), width: 1.05)
            }

        case .undo, .redo:
            let flip = id == .redo
            return {
                if flip {
                    NSGraphicsContext.current?.cgContext.translateBy(x: unit, y: 0)
                    NSGraphicsContext.current?.cgContext.scaleBy(x: -1, y: 1)
                }
                stroke(line([(7.4, 4.2), (3.5, 8.0), (7.4, 11.8)]), width: 1.1)
                let tail = NSBezierPath()
                tail.move(to: NSPoint(x: 3.9, y: 8.0))
                tail.line(to: NSPoint(x: 12.3, y: 8.0))
                tail.curve(to: NSPoint(x: 12.3, y: 15.8),
                           controlPoint1: NSPoint(x: 16.5, y: 8.0),
                           controlPoint2: NSPoint(x: 16.5, y: 15.8))
                tail.line(to: NSPoint(x: 4.2, y: 15.8))
                stroke(tail, width: 1.1)
            }

        case .save:
            return {
                let tray = NSBezierPath()
                tray.move(to: NSPoint(x: 6.2, y: 6.4))
                tray.line(to: NSPoint(x: 4.6, y: 6.4))
                tray.curve(to: NSPoint(x: 3.2, y: 7.8), controlPoint1: NSPoint(x: 3.8, y: 6.4), controlPoint2: NSPoint(x: 3.2, y: 7.0))
                tray.line(to: NSPoint(x: 3.2, y: 15.4))
                tray.curve(to: NSPoint(x: 4.6, y: 16.8), controlPoint1: NSPoint(x: 3.2, y: 16.2), controlPoint2: NSPoint(x: 3.8, y: 16.8))
                tray.line(to: NSPoint(x: 15.4, y: 16.8))
                tray.curve(to: NSPoint(x: 16.8, y: 15.4), controlPoint1: NSPoint(x: 16.2, y: 16.8), controlPoint2: NSPoint(x: 16.8, y: 16.2))
                tray.line(to: NSPoint(x: 16.8, y: 7.8))
                tray.curve(to: NSPoint(x: 15.4, y: 6.4), controlPoint1: NSPoint(x: 16.8, y: 7.0), controlPoint2: NSPoint(x: 16.2, y: 6.4))
                tray.line(to: NSPoint(x: 13.8, y: 6.4))
                stroke(tray, width: 1.1)
                stroke(line([(10.0, 3.2), (10.0, 12.2)]), width: 1.1)
                stroke(line([(6.9, 9.2), (10.0, 12.2), (13.1, 9.2)]), width: 1.1)
            }

        case .pin:
            return {
                stroke(line([(6.4, 3.2), (13.6, 3.2)]), width: 1.1)
                stroke(line([(7.8, 3.2), (7.8, 8.2), (4.8, 11.8), (15.2, 11.8), (12.2, 8.2), (12.2, 3.2)]), width: 1.1)
                stroke(line([(10.0, 11.8), (10.0, 16.8)]), width: 1.1)
            }

        case .share:
            return {
                let arrow = NSBezierPath()
                arrow.move(to: NSPoint(x: 11.6, y: 3.6))
                arrow.line(to: NSPoint(x: 16.8, y: 8.5))
                arrow.line(to: NSPoint(x: 11.6, y: 13.4))
                arrow.line(to: NSPoint(x: 11.6, y: 10.6))
                arrow.curve(to: NSPoint(x: 3.2, y: 16.4),
                            controlPoint1: NSPoint(x: 7.3, y: 10.3),
                            controlPoint2: NSPoint(x: 4.4, y: 12.3))
                arrow.curve(to: NSPoint(x: 11.6, y: 6.5),
                            controlPoint1: NSPoint(x: 3.7, y: 10.4),
                            controlPoint2: NSPoint(x: 6.9, y: 6.5))
                arrow.close()
                stroke(arrow, width: 1.1)
            }

        case .close:
            return {
                stroke(line([(3.8, 3.8), (16.2, 16.2)]), width: 1.25)
                stroke(line([(16.2, 3.8), (3.8, 16.2)]), width: 1.25)
            }

        case .confirm:
            return {
                stroke(line([(3.2, 10.6), (7.8, 15.4), (16.8, 4.6)]), width: 1.3)
            }

        case .more:
            return {
                for x in [4.8, 10.0, 15.2] as [CGFloat] {
                    NSBezierPath(ovalIn: NSRect(x: x - 1.0, y: 9.0, width: 2.0, height: 2.0)).fill()
                }
            }

        case .settings:
            return {
                stroke(NSBezierPath(ovalIn: NSRect(x: 7.6, y: 7.6, width: 4.8, height: 4.8)), width: 1.05)
                stroke(NSBezierPath(ovalIn: NSRect(x: 5.0, y: 5.0, width: 10.0, height: 10.0)), width: 1.05)
                for step in 0..<8 {
                    let angle = CGFloat(step) * .pi / 4.0
                    let r1: CGFloat = 5.4
                    let r2: CGFloat = 6.9
                    let p1 = (10.0 + cos(angle) * r1, 10.0 + sin(angle) * r1)
                    let p2 = (10.0 + cos(angle) * r2, 10.0 + sin(angle) * r2)
                    stroke(line([p1, p2]), width: 1.2)
                }
            }

        default:
            return nil
        }
    }
}
