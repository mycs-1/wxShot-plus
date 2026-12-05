import AppKit

protocol Annotation {
    func draw(in context: CGContext, bounds: NSRect)
    var boundingRect: NSRect { get }
    func containsPoint(_ point: NSPoint) -> Bool
    func translated(by delta: NSPoint) -> Annotation
    var rotation: CGFloat { get }
    var supportsRotation: Bool { get }
    func withRotation(_ rotation: CGFloat) -> Annotation
    func withColor(_ color: NSColor) -> Annotation
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation
    func withFontSize(_ fontSize: CGFloat) -> Annotation
    func withFill(_ filled: Bool) -> Annotation
    func withShapeFillMode(_ fillMode: ShapeFillMode) -> Annotation
    func withShapeStrokeStyle(_ strokeStyle: ShapeStrokeStyle) -> Annotation
}

extension Annotation {
    var rotation: CGFloat { 0 }
    var supportsRotation: Bool { false }
    func withRotation(_ rotation: CGFloat) -> Annotation { self }
    func withColor(_ color: NSColor) -> Annotation { self }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation { self }
    func withFontSize(_ fontSize: CGFloat) -> Annotation { self }
    func withFill(_ filled: Bool) -> Annotation { withShapeFillMode(filled ? .opaque : .none) }
    func withShapeFillMode(_ fillMode: ShapeFillMode) -> Annotation { self }
    func withShapeStrokeStyle(_ strokeStyle: ShapeStrokeStyle) -> Annotation { self }

    func drawApplyingTransforms(in context: CGContext, bounds: NSRect) {
        guard rotation != 0 else { draw(in: context, bounds: bounds); return }
        let c = NSPoint(x: boundingRect.midX, y: boundingRect.midY)
        context.saveGState()
        context.translateBy(x: c.x, y: c.y)
        context.rotate(by: rotation)
        context.translateBy(x: -c.x, y: -c.y)
        draw(in: context, bounds: bounds)
        context.restoreGState()
    }

    func unrotate(_ point: NSPoint) -> NSPoint {
        guard rotation != 0 else { return point }
        let c = NSPoint(x: boundingRect.midX, y: boundingRect.midY)
        let dx = point.x - c.x, dy = point.y - c.y
        let cosR = cos(-rotation), sinR = sin(-rotation)
        return NSPoint(x: c.x + dx * cosR - dy * sinR, y: c.y + dx * sinR + dy * cosR)
    }
}

private let strokeHitTolerance: CGFloat = 8

enum ShapeFillMode: String, CaseIterable {
    case none, opaque, translucent
    var isFilled: Bool { self != .none }
    var alpha: CGFloat {
        switch self { case .none: return 0; case .opaque: return 1; case .translucent: return 0.42 }
    }
}

enum ShapeStrokeStyle: String, CaseIterable {
    case standard, rounded, handDrawn
}

struct RoughShapeStyle: Equatable {
    let seed: UInt64
    let roughness: CGFloat
    let passes: Int
    init(seed: UInt64 = 1, roughness: CGFloat = 1, passes: Int = 1) {
        self.seed = seed; self.roughness = roughness; self.passes = passes
    }
    static func make(seed: UInt64 = 1, rect: NSRect, lineWidth: CGFloat) -> RoughShapeStyle { RoughShapeStyle(seed: seed) }
    func tuned(for rect: NSRect, lineWidth: CGFloat) -> RoughShapeStyle { self }
    static func randomSeed() -> UInt64 { 1 }
}

private func distanceFrom(_ p: NSPoint, toSegment a: NSPoint, _ b: NSPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let lenSq = dx * dx + dy * dy
    guard lenSq > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

private func quadPoint(_ p0: NSPoint, _ c: NSPoint, _ p2: NSPoint, t: CGFloat) -> NSPoint {
    let u = 1 - t
    return NSPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * p2.x,
                   y: u * u * p0.y + 2 * u * t * c.y + t * t * p2.y)
}

private func strokedPathContains(_ path: CGPath, point: NSPoint, lineWidth: CGFloat) -> Bool {
    path.copy(strokingWithWidth: max(lineWidth, strokeHitTolerance * 2), lineCap: .round, lineJoin: .round, miterLimit: 4)
        .contains(point)
}

enum ShapeDrawing {
    private static func rectPath(_ rect: NSRect, style: ShapeStrokeStyle) -> CGPath {
        if style == .rounded {
            let r = min(10, min(rect.width, rect.height) * 0.25)
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }
        return CGPath(rect: rect, transform: nil)
    }

    static func fillRect(_ rect: NSRect, color: NSColor, fillMode: ShapeFillMode, strokeStyle: ShapeStrokeStyle, in ctx: CGContext) {
        guard fillMode.isFilled else { return }
        ctx.saveGState()
        ctx.setFillColor(color.withAlphaComponent(fillMode.alpha).cgColor)
        ctx.addPath(rectPath(rect, style: strokeStyle))
        ctx.fillPath()
        ctx.restoreGState()
    }

    static func strokeRect(_ rect: NSRect, color: NSColor, lineWidth: CGFloat, strokeStyle: ShapeStrokeStyle, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineJoin(.round)
        if strokeStyle == .handDrawn { ctx.setLineDash(phase: 0, lengths: [lineWidth * 2.5, lineWidth * 1.8]) }
        ctx.addPath(rectPath(rect, style: strokeStyle))
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func fillEllipse(_ rect: NSRect, color: NSColor, fillMode: ShapeFillMode, in ctx: CGContext) {
        guard fillMode.isFilled else { return }
        ctx.saveGState()
        ctx.setFillColor(color.withAlphaComponent(fillMode.alpha).cgColor)
        ctx.fillEllipse(in: rect)
        ctx.restoreGState()
    }

    static func strokeEllipse(_ rect: NSRect, color: NSColor, lineWidth: CGFloat, strokeStyle: ShapeStrokeStyle, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        if strokeStyle == .handDrawn { ctx.setLineDash(phase: 0, lengths: [lineWidth * 2.5, lineWidth * 1.8]) }
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }
}

enum ArrowStyle: String, CaseIterable {
    case tapered, doubleEnded, line, dotTail
}

extension NSBezierPath {
    fileprivate func addQuadCurveAsCubic(to endPoint: NSPoint, controlPoint c: NSPoint) {
        let s = currentPoint
        curve(to: endPoint,
              controlPoint1: NSPoint(x: s.x + (c.x - s.x) * 2 / 3, y: s.y + (c.y - s.y) * 2 / 3),
              controlPoint2: NSPoint(x: endPoint.x + (c.x - endPoint.x) * 2 / 3, y: endPoint.y + (c.y - endPoint.y) * 2 / 3))
    }

    static func smoothed(through points: [NSPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineCapStyle = .round; path.lineJoinStyle = .round
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 { return path }
        if points.count == 2 { path.line(to: points[1]); return path }
        path.line(to: NSPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2))
        for i in 1..<points.count - 1 {
            let mid = NSPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurveAsCubic(to: mid, controlPoint: points[i])
        }
        path.line(to: points[points.count - 1])
        return path
    }
}

// MARK: - Pen & Marker

struct PenAnnotation: Annotation {
    let path: NSBezierPath
    let color: NSColor
    let lineWidth: CGFloat
    var rotation: CGFloat = 0

    var boundingRect: NSRect { path.bounds.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2) }
    var supportsRotation: Bool { true }

    func draw(in context: CGContext, bounds: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        color.setStroke()
        path.lineWidth = lineWidth; path.lineCapStyle = .round; path.lineJoinStyle = .round
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        let p = unrotate(point)
        guard boundingRect.insetBy(dx: -strokeHitTolerance, dy: -strokeHitTolerance).contains(p) else { return false }
        return strokedPathContains(path.cgPath, point: p, lineWidth: lineWidth)
    }

    func translated(by delta: NSPoint) -> Annotation {
        let copy = path.copy() as! NSBezierPath
        var t = AffineTransform(); t.translate(x: delta.x, y: delta.y); copy.transform(using: t)
        return PenAnnotation(path: copy, color: color, lineWidth: lineWidth, rotation: rotation)
    }

    func withRotation(_ rotation: CGFloat) -> Annotation { PenAnnotation(path: path, color: color, lineWidth: lineWidth, rotation: rotation) }
    func withColor(_ color: NSColor) -> Annotation { PenAnnotation(path: path, color: color, lineWidth: lineWidth, rotation: rotation) }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation { PenAnnotation(path: path, color: color, lineWidth: lineWidth, rotation: rotation) }
}

struct MarkerAnnotation: Annotation {
    static let brushScale: CGFloat = 6
    static let markerAlpha: CGFloat = 0.35

    let path: NSBezierPath
    let color: NSColor
    let lineWidth: CGFloat
    var rotation: CGFloat = 0

    var effectiveLineWidth: CGFloat { lineWidth * Self.brushScale }
    var boundingRect: NSRect { path.bounds.insetBy(dx: -effectiveLineWidth / 2, dy: -effectiveLineWidth / 2) }
    var supportsRotation: Bool { true }

    func draw(in context: CGContext, bounds: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        context.saveGState()
        context.setAlpha(Self.markerAlpha)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        color.withAlphaComponent(1).setStroke()
        path.lineWidth = effectiveLineWidth; path.lineCapStyle = .round; path.lineJoinStyle = .round
        path.stroke()
        context.endTransparencyLayer()
        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        let p = unrotate(point)
        guard boundingRect.insetBy(dx: -strokeHitTolerance, dy: -strokeHitTolerance).contains(p) else { return false }
        return strokedPathContains(path.cgPath, point: p, lineWidth: effectiveLineWidth)
    }

    func translated(by delta: NSPoint) -> Annotation {
        let copy = path.copy() as! NSBezierPath
        var t = AffineTransform(); t.translate(x: delta.x, y: delta.y); copy.transform(using: t)
        return MarkerAnnotation(path: copy, color: color, lineWidth: lineWidth, rotation: rotation)
    }

    func withRotation(_ rotation: CGFloat) -> Annotation { MarkerAnnotation(path: path, color: color, lineWidth: lineWidth, rotation: rotation) }
    func withColor(_ color: NSColor) -> Annotation { MarkerAnnotation(path: path, color: color, lineWidth: lineWidth, rotation: rotation) }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation { MarkerAnnotation(path: path, color: color, lineWidth: lineWidth, rotation: rotation) }
}

// MARK: - Mosaic & Spotlight

struct MosaicAnnotation: Annotation {
    let rect: NSRect
    let pixelatedImage: NSImage
    let blockSize: CGFloat
    let style: MosaicStyle
    let blurRadius: CGFloat

    init(rect: NSRect, pixelatedImage: NSImage, blockSize: CGFloat = 12, style: MosaicStyle = .blur, blurRadius: CGFloat = 12) {
        self.rect = rect; self.pixelatedImage = pixelatedImage
        self.blockSize = blockSize; self.style = style; self.blurRadius = blurRadius
    }

    var boundingRect: NSRect { rect }
    func draw(in context: CGContext, bounds: NSRect) { pixelatedImage.draw(in: rect) }
    func containsPoint(_ point: NSPoint) -> Bool { rect.contains(point) }
    func translated(by delta: NSPoint) -> Annotation {
        MosaicAnnotation(rect: rect.offsetBy(dx: delta.x, dy: delta.y), pixelatedImage: pixelatedImage,
                         blockSize: blockSize, style: style, blurRadius: blurRadius)
    }
}

struct SpotlightAnnotation: Annotation {
    let rect: NSRect
    static let dimmingAlpha: CGFloat = 0.52
    static let cornerRadius: CGFloat = 6

    var boundingRect: NSRect { rect }
    func draw(in context: CGContext, bounds: NSRect) { Self.drawDimmingOverlay(highlightRects: [rect], in: context, bounds: bounds) }

    static func drawDimmingOverlay(highlightRects: [NSRect], in context: CGContext, bounds: NSRect) {
        guard !highlightRects.isEmpty else { return }
        let visible = highlightRects.map { $0.intersection(bounds) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(NSColor.black.withAlphaComponent(dimmingAlpha).cgColor)
        context.fill(bounds)
        context.setBlendMode(.clear)
        for r in visible {
            let rad = min(cornerRadius, r.width / 2, r.height / 2)
            context.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil))
            context.fillPath()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    func containsPoint(_ point: NSPoint) -> Bool { rect.contains(point) }
    func translated(by delta: NSPoint) -> Annotation { SpotlightAnnotation(rect: rect.offsetBy(dx: delta.x, dy: delta.y)) }
    func withRect(_ rect: NSRect) -> SpotlightAnnotation { SpotlightAnnotation(rect: rect) }
}

// MARK: - Magnifier

struct MagnifierAnnotation: Annotation {
    static let defaultZoom: CGFloat = 2.0
    static let minZoom: CGFloat = 1.5
    static let maxZoom: CGFloat = 6.0
    static let zoomStep: CGFloat = 0.25
    static let minRadius: CGFloat = 24
    static let sourceResetDistance: CGFloat = 12

    let center: NSPoint
    let radius: CGFloat
    let color: NSColor
    let lineWidth: CGFloat
    let zoom: CGFloat
    let sourceImage: NSImage
    var sourceCenter: NSPoint?

    init(center: NSPoint, radius: CGFloat, color: NSColor, lineWidth: CGFloat, zoom: CGFloat = defaultZoom,
         sourceImage: NSImage, sourceCenter: NSPoint? = nil) {
        self.center = center; self.radius = max(radius, Self.minRadius)
        self.color = color; self.lineWidth = lineWidth
        self.zoom = min(max(zoom, Self.minZoom), Self.maxZoom)
        self.sourceImage = sourceImage; self.sourceCenter = sourceCenter
    }

    var boundingRect: NSRect {
        let r = radius + lineWidth / 2
        return NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
    }

    func draw(in context: CGContext, bounds: NSRect) {
        let lensRect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let sampleHalf = radius / zoom
        let focus = sourceCenter ?? center
        let fromRect = NSRect(x: focus.x - sampleHalf, y: focus.y - sampleHalf,
                              width: sampleHalf * 2, height: sampleHalf * 2)
        context.saveGState()
        context.addEllipse(in: lensRect)
        context.clip()
        NSGraphicsContext.saveGraphicsState()
        sourceImage.draw(in: lensRect, from: fromRect, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()

        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.strokeEllipse(in: lensRect)
        context.restoreGState()
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        hypot(point.x - center.x, point.y - center.y) <= radius + max(lineWidth / 2, strokeHitTolerance)
    }

    func translated(by delta: NSPoint) -> Annotation {
        MagnifierAnnotation(center: NSPoint(x: center.x + delta.x, y: center.y + delta.y),
                            radius: radius, color: color, lineWidth: lineWidth, zoom: zoom,
                            sourceImage: sourceImage,
                            sourceCenter: sourceCenter.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) })
    }

    func translatedPreservingSourceFocus(by delta: NSPoint) -> MagnifierAnnotation {
        MagnifierAnnotation(center: NSPoint(x: center.x + delta.x, y: center.y + delta.y),
                            radius: radius, color: color, lineWidth: lineWidth, zoom: zoom,
                            sourceImage: sourceImage, sourceCenter: sourceCenter)
    }

    func withColor(_ color: NSColor) -> Annotation {
        MagnifierAnnotation(center: center, radius: radius, color: color, lineWidth: lineWidth, zoom: zoom, sourceImage: sourceImage, sourceCenter: sourceCenter)
    }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation {
        MagnifierAnnotation(center: center, radius: radius, color: color, lineWidth: lineWidth, zoom: zoom, sourceImage: sourceImage, sourceCenter: sourceCenter)
    }
    func withRadius(_ radius: CGFloat) -> MagnifierAnnotation {
        MagnifierAnnotation(center: center, radius: radius, color: color, lineWidth: lineWidth, zoom: zoom, sourceImage: sourceImage, sourceCenter: sourceCenter)
    }
    func withZoom(_ zoom: CGFloat) -> MagnifierAnnotation {
        MagnifierAnnotation(center: center, radius: radius, color: color, lineWidth: lineWidth, zoom: zoom, sourceImage: sourceImage, sourceCenter: sourceCenter)
    }
    func withSourceCenter(_ sourceCenter: NSPoint?) -> MagnifierAnnotation {
        MagnifierAnnotation(center: center, radius: radius, color: color, lineWidth: lineWidth, zoom: zoom, sourceImage: sourceImage, sourceCenter: sourceCenter)
    }
}

// MARK: - Rect & Ellipse

struct RectAnnotation: Annotation {
    let rect: NSRect
    let color: NSColor
    let lineWidth: CGFloat
    let fillMode: ShapeFillMode
    let strokeStyle: ShapeStrokeStyle
    let roughStyle: RoughShapeStyle
    var rotation: CGFloat = 0

    init(rect: NSRect, color: NSColor, lineWidth: CGFloat, fillMode: ShapeFillMode = .none,
         strokeStyle: ShapeStrokeStyle = .standard, roughStyle: RoughShapeStyle? = nil, rotation: CGFloat = 0) {
        self.rect = rect; self.color = color; self.lineWidth = lineWidth
        self.fillMode = fillMode; self.strokeStyle = strokeStyle
        self.roughStyle = roughStyle ?? RoughShapeStyle(); self.rotation = rotation
    }

    var filled: Bool { fillMode.isFilled }
    var boundingRect: NSRect { rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2) }
    var supportsRotation: Bool { true }

    func draw(in context: CGContext, bounds: NSRect) {
        ShapeDrawing.fillRect(rect, color: color, fillMode: fillMode, strokeStyle: strokeStyle, in: context)
        ShapeDrawing.strokeRect(rect, color: color, lineWidth: lineWidth, strokeStyle: strokeStyle, in: context)
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        let p = unrotate(point)
        if fillMode.isFilled { return rect.insetBy(dx: -strokeHitTolerance, dy: -strokeHitTolerance).contains(p) }
        let tol = max(lineWidth / 2, strokeHitTolerance)
        return rect.insetBy(dx: -tol, dy: -tol).contains(p) && !rect.insetBy(dx: tol, dy: tol).contains(p)
    }

    func translated(by delta: NSPoint) -> Annotation { withRect(rect.offsetBy(dx: delta.x, dy: delta.y)) }
    func withRect(_ rect: NSRect) -> RectAnnotation {
        RectAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withRotation(_ rotation: CGFloat) -> Annotation {
        RectAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withColor(_ color: NSColor) -> Annotation {
        RectAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation {
        RectAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withShapeFillMode(_ fillMode: ShapeFillMode) -> Annotation {
        RectAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withShapeStrokeStyle(_ strokeStyle: ShapeStrokeStyle) -> Annotation {
        RectAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
}

struct EllipseAnnotation: Annotation {
    let rect: NSRect
    let color: NSColor
    let lineWidth: CGFloat
    let fillMode: ShapeFillMode
    let strokeStyle: ShapeStrokeStyle
    let roughStyle: RoughShapeStyle
    var rotation: CGFloat = 0

    init(rect: NSRect, color: NSColor, lineWidth: CGFloat, fillMode: ShapeFillMode = .none,
         strokeStyle: ShapeStrokeStyle = .standard, roughStyle: RoughShapeStyle? = nil, rotation: CGFloat = 0) {
        self.rect = rect; self.color = color; self.lineWidth = lineWidth
        self.fillMode = fillMode; self.strokeStyle = strokeStyle
        self.roughStyle = roughStyle ?? RoughShapeStyle(); self.rotation = rotation
    }

    var filled: Bool { fillMode.isFilled }
    var boundingRect: NSRect { rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2) }
    var supportsRotation: Bool { true }

    func draw(in context: CGContext, bounds: NSRect) {
        ShapeDrawing.fillEllipse(rect, color: color, fillMode: fillMode, in: context)
        ShapeDrawing.strokeEllipse(rect, color: color, lineWidth: lineWidth, strokeStyle: strokeStyle, in: context)
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        let p = unrotate(point)
        guard rect.width > 0, rect.height > 0 else { return false }
        let tol = max(lineWidth / 2, strokeHitTolerance)
        func normDist(_ r: NSRect) -> CGFloat {
            let rx = max(1, r.width / 2), ry = max(1, r.height / 2)
            return hypot((p.x - r.midX) / rx, (p.y - r.midY) / ry)
        }
        let outer = normDist(rect.insetBy(dx: -tol, dy: -tol)) <= 1
        if fillMode.isFilled { return outer }
        let innerRect = rect.insetBy(dx: tol, dy: tol)
        return outer && (innerRect.width <= 0 || innerRect.height <= 0 || normDist(innerRect) >= 1)
    }

    func translated(by delta: NSPoint) -> Annotation { withRect(rect.offsetBy(dx: delta.x, dy: delta.y)) }
    func withRect(_ rect: NSRect) -> EllipseAnnotation {
        EllipseAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withRotation(_ rotation: CGFloat) -> Annotation {
        EllipseAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withColor(_ color: NSColor) -> Annotation {
        EllipseAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation {
        EllipseAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withShapeFillMode(_ fillMode: ShapeFillMode) -> Annotation {
        EllipseAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
    func withShapeStrokeStyle(_ strokeStyle: ShapeStrokeStyle) -> Annotation {
        EllipseAnnotation(rect: rect, color: color, lineWidth: lineWidth, fillMode: fillMode, strokeStyle: strokeStyle, roughStyle: roughStyle, rotation: rotation)
    }
}

// MARK: - Arrow & Line

struct ArrowAnnotation: Annotation {
    let startPoint: NSPoint
    let endPoint: NSPoint
    let color: NSColor
    let lineWidth: CGFloat
    let style: ArrowStyle
    var controlPoint: NSPoint? = nil

    init(startPoint: NSPoint, endPoint: NSPoint, color: NSColor, lineWidth: CGFloat,
         style: ArrowStyle = .tapered, controlPoint: NSPoint? = nil) {
        self.startPoint = startPoint; self.endPoint = endPoint
        self.color = color; self.lineWidth = lineWidth
        self.style = style; self.controlPoint = controlPoint
    }

    var defaultCurveMid: NSPoint { NSPoint(x: (startPoint.x + endPoint.x) / 2, y: (startPoint.y + endPoint.y) / 2) }
    var curveHandlePoint: NSPoint { controlPoint ?? defaultCurveMid }

    var boundingRect: NSRect {
        let pad = max(14, lineWidth * 3.5)
        var xs = [startPoint.x, endPoint.x], ys = [startPoint.y, endPoint.y]
        if let cp = controlPoint { xs.append(cp.x); ys.append(cp.y) }
        return NSRect(x: xs.min()! - pad, y: ys.min()! - pad,
                      width: xs.max()! - xs.min()! + pad * 2, height: ys.max()! - ys.min()! + pad * 2)
    }

    func draw(in context: CGContext, bounds: NSRect) {
        let len = hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y)
        guard len > 1 else { return }
        let headLen = max(12, lineWidth * 3.6)
        let headAngle: CGFloat = .pi / 6.5

        let endTangent = controlPoint.map { atan2(endPoint.y - $0.y, endPoint.x - $0.x) }
            ?? atan2(endPoint.y - startPoint.y, endPoint.x - startPoint.x)
        let shaftEnd = style == .line ? endPoint : NSPoint(
            x: endPoint.x - cos(endTangent) * headLen * 0.65,
            y: endPoint.y - sin(endTangent) * headLen * 0.65
        )
        let startTangent = controlPoint.map { atan2(startPoint.y - $0.y, startPoint.x - $0.x) }
            ?? atan2(startPoint.y - endPoint.y, startPoint.x - endPoint.x)
        let shaftStart = style == .doubleEnded ? NSPoint(
            x: startPoint.x - cos(startTangent) * headLen * 0.65,
            y: startPoint.y - sin(startTangent) * headLen * 0.65
        ) : startPoint

        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        context.beginPath()
        context.move(to: shaftStart)
        if let cp = controlPoint {
            context.addQuadCurve(to: shaftEnd, control: cp)
        } else {
            context.addLine(to: shaftEnd)
        }
        context.strokePath()

        func drawHead(tip: NSPoint, angle: CGFloat, open: Bool) {
            let p1 = CGPoint(x: tip.x - cos(angle - headAngle) * headLen, y: tip.y - sin(angle - headAngle) * headLen)
            let p2 = CGPoint(x: tip.x - cos(angle + headAngle) * headLen, y: tip.y - sin(angle + headAngle) * headLen)
            context.beginPath()
            if open {
                context.move(to: p1); context.addLine(to: tip); context.addLine(to: p2)
                context.strokePath()
            } else {
                let notch = CGPoint(x: tip.x - cos(angle) * headLen * 0.72, y: tip.y - sin(angle) * headLen * 0.72)
                context.move(to: tip); context.addLine(to: p1); context.addLine(to: notch); context.addLine(to: p2)
                context.closePath(); context.fillPath()
            }
        }

        drawHead(tip: endPoint, angle: endTangent, open: style == .line)
        if style == .doubleEnded { drawHead(tip: startPoint, angle: startTangent, open: false) }
        if style == .dotTail {
            let r = max(4, lineWidth * 1.5)
            context.fillEllipse(in: CGRect(x: startPoint.x - r, y: startPoint.y - r, width: r * 2, height: r * 2))
        }
        context.restoreGState()
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        let tol = max(lineWidth, strokeHitTolerance) + 4
        if let cp = controlPoint {
            var prev = startPoint
            for step in 1...16 {
                let cur = quadPoint(startPoint, cp, endPoint, t: CGFloat(step) / 16)
                if distanceFrom(point, toSegment: prev, cur) <= tol { return true }
                prev = cur
            }
            return false
        }
        return distanceFrom(point, toSegment: startPoint, endPoint) <= tol
    }

    func translated(by delta: NSPoint) -> Annotation {
        ArrowAnnotation(startPoint: NSPoint(x: startPoint.x + delta.x, y: startPoint.y + delta.y),
                        endPoint: NSPoint(x: endPoint.x + delta.x, y: endPoint.y + delta.y),
                        color: color, lineWidth: lineWidth, style: style,
                        controlPoint: controlPoint.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) })
    }
    func withStartPoint(_ p: NSPoint) -> ArrowAnnotation { ArrowAnnotation(startPoint: p, endPoint: endPoint, color: color, lineWidth: lineWidth, style: style, controlPoint: controlPoint) }
    func withEndPoint(_ p: NSPoint) -> ArrowAnnotation { ArrowAnnotation(startPoint: startPoint, endPoint: p, color: color, lineWidth: lineWidth, style: style, controlPoint: controlPoint) }
    func withControlPoint(_ cp: NSPoint?) -> ArrowAnnotation { ArrowAnnotation(startPoint: startPoint, endPoint: endPoint, color: color, lineWidth: lineWidth, style: style, controlPoint: cp) }
    func withStyle(_ style: ArrowStyle) -> ArrowAnnotation { ArrowAnnotation(startPoint: startPoint, endPoint: endPoint, color: color, lineWidth: lineWidth, style: style, controlPoint: controlPoint) }
    func withColor(_ color: NSColor) -> Annotation { ArrowAnnotation(startPoint: startPoint, endPoint: endPoint, color: color, lineWidth: lineWidth, style: style, controlPoint: controlPoint) }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation { ArrowAnnotation(startPoint: startPoint, endPoint: endPoint, color: color, lineWidth: lineWidth, style: style, controlPoint: controlPoint) }
}

struct LineAnnotation: Annotation {
    let startPoint: NSPoint
    let endPoint: NSPoint
    let color: NSColor
    let lineWidth: CGFloat

    var boundingRect: NSRect {
        let pad = lineWidth / 2
        return NSRect(x: min(startPoint.x, endPoint.x) - pad, y: min(startPoint.y, endPoint.y) - pad,
                      width: abs(endPoint.x - startPoint.x) + pad * 2, height: abs(endPoint.y - startPoint.y) + pad * 2)
    }

    func draw(in context: CGContext, bounds: NSRect) {
        context.saveGState()
        context.setStrokeColor(color.cgColor); context.setLineWidth(lineWidth); context.setLineCap(.round)
        context.move(to: startPoint); context.addLine(to: endPoint); context.strokePath()
        context.restoreGState()
    }

    func containsPoint(_ point: NSPoint) -> Bool { distanceFrom(point, toSegment: startPoint, endPoint) <= max(lineWidth / 2, strokeHitTolerance) }
    func translated(by delta: NSPoint) -> Annotation {
        LineAnnotation(startPoint: NSPoint(x: startPoint.x + delta.x, y: startPoint.y + delta.y),
                       endPoint: NSPoint(x: endPoint.x + delta.x, y: endPoint.y + delta.y),
                       color: color, lineWidth: lineWidth)
    }
    func withStartPoint(_ p: NSPoint) -> LineAnnotation { LineAnnotation(startPoint: p, endPoint: endPoint, color: color, lineWidth: lineWidth) }
    func withEndPoint(_ p: NSPoint) -> LineAnnotation { LineAnnotation(startPoint: startPoint, endPoint: p, color: color, lineWidth: lineWidth) }
    func withColor(_ color: NSColor) -> Annotation { LineAnnotation(startPoint: startPoint, endPoint: endPoint, color: color, lineWidth: lineWidth) }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation { LineAnnotation(startPoint: startPoint, endPoint: endPoint, color: color, lineWidth: lineWidth) }
}

// MARK: - Image & Emoji

struct ImageAnnotation: Annotation {
    let image: NSImage
    let rect: NSRect
    var rotation: CGFloat = 0

    var boundingRect: NSRect { rect }
    var supportsRotation: Bool { true }
    func draw(in context: CGContext, bounds: NSRect) { NSGraphicsContext.saveGraphicsState(); image.draw(in: rect); NSGraphicsContext.restoreGraphicsState() }
    func containsPoint(_ point: NSPoint) -> Bool { rect.contains(unrotate(point)) }
    func translated(by delta: NSPoint) -> Annotation { ImageAnnotation(image: image, rect: rect.offsetBy(dx: delta.x, dy: delta.y), rotation: rotation) }
    func withRect(_ rect: NSRect) -> ImageAnnotation { ImageAnnotation(image: image, rect: rect, rotation: rotation) }
    func withRotation(_ rotation: CGFloat) -> Annotation { ImageAnnotation(image: image, rect: rect, rotation: rotation) }
}

struct EmojiAnnotation: Annotation {
    let emoji: String
    let rect: NSRect
    var rotation: CGFloat = 0

    var boundingRect: NSRect { rect }
    var supportsRotation: Bool { true }
    func draw(in context: CGContext, bounds: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        EmojiGlyphRenderer.image(for: emoji).draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
    }
    func containsPoint(_ point: NSPoint) -> Bool { rect.contains(unrotate(point)) }
    func translated(by delta: NSPoint) -> Annotation { EmojiAnnotation(emoji: emoji, rect: rect.offsetBy(dx: delta.x, dy: delta.y), rotation: rotation) }
    func withRect(_ rect: NSRect) -> EmojiAnnotation { EmojiAnnotation(emoji: emoji, rect: rect, rotation: rotation) }
    func withRotation(_ rotation: CGFloat) -> Annotation { EmojiAnnotation(emoji: emoji, rect: rect, rotation: rotation) }
}

enum EmojiGlyphRenderer {
    private static var cache: [String: NSImage] = [:]
    static func image(for emoji: String) -> NSImage {
        if let cached = cache[emoji] { return cached }
        let side: CGFloat = 96
        let img = NSImage(size: NSSize(width: side, height: side))
        img.lockFocus()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: side * 0.78)]
        let sz = (emoji as NSString).size(withAttributes: attrs)
        (emoji as NSString).draw(at: NSPoint(x: (side - sz.width) / 2, y: (side - sz.height) / 2), withAttributes: attrs)
        img.unlockFocus()
        cache[emoji] = img
        return img
    }
}

// MARK: - Text & Callout

struct TextAnnotation: Annotation {
    let text: String
    let origin: NSPoint
    let color: NSColor
    let fontSize: CGFloat
    var fontName: String? = nil
    var rotation: CGFloat = 0
    var hasStroke: Bool = false
    var hasCallout: Bool = false
    var calloutTip: NSPoint? = nil
    var secondCalloutTip: NSPoint? = nil

    static let trailingCaretPadding: CGFloat = 10
    static let minimumEditorWidth: CGFloat = 24
    static let calloutHorizontalPadding: CGFloat = 10
    static let calloutVerticalPadding: CGFloat = 4
    static let calloutCornerRadius: CGFloat = 7
    static let calloutHandleOffset: CGFloat = 18
    static let calloutArrowMinDistance: CGFloat = 18
    static let strokeWidthPercent: CGFloat = 6.0

    static func font(named name: String?, size: CGFloat) -> NSFont {
        if let name, !name.isEmpty, let f = NSFont(name: name, size: size) { return f }
        return NSFont(name: "PingFangSC-Regular", size: size) ?? NSFont.systemFont(ofSize: size, weight: .regular)
    }

    static func lineHeight(for font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

    static func editorSize(for text: String, font: NSFont) -> NSSize {
        let lh = lineHeight(for: font)
        let lines = text.isEmpty ? [""] : text.components(separatedBy: "\n")
        let maxW = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return NSSize(width: max(minimumEditorWidth, ceil(maxW) + trailingCaretPadding),
                      height: max(lh, lh * CGFloat(lines.count)))
    }

    static func editorSize(for text: String, fontSize: CGFloat, fontName: String? = nil) -> NSSize {
        editorSize(for: text, font: font(named: fontName, size: fontSize))
    }

    static func contrastingTextColor(for color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return (0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent) > 0.6 ? .black : .white
    }

    var resolvedFont: NSFont { Self.font(named: fontName, size: fontSize) }
    var supportsRotation: Bool { true }

    static let labelPadX: CGFloat = 6
    static let labelPadY: CGFloat = 3
    static let labelCornerRadius: CGFloat = 4

    /// iShot-style committed label plate: rounded rect tightly wrapping the text.
    var labelRect: NSRect {
        let f = resolvedFont
        let lines = text.isEmpty ? [""] : text.components(separatedBy: "\n")
        let maxW = lines.map { ($0 as NSString).size(withAttributes: [.font: f]).width }.max() ?? 0
        let h = Self.lineHeight(for: f) * CGFloat(lines.count)
        return NSRect(x: origin.x - Self.labelPadX, y: origin.y - Self.labelPadY,
                      width: ceil(maxW) + Self.labelPadX * 2, height: h + Self.labelPadY * 2)
    }

    /// Black plate by default; switches to white when the ink itself is too dark to read on black.
    static func labelBackground(for color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let luma = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return luma < 0.25 ? NSColor(white: 0.98, alpha: 1) : NSColor(white: 0.07, alpha: 1)
    }

    var textBounds: NSRect {
        let sz = Self.editorSize(for: text, fontSize: fontSize, fontName: fontName)
        return NSRect(origin: origin, size: sz)
    }

    var calloutBodyRect: NSRect {
        textBounds.insetBy(dx: -Self.calloutHorizontalPadding, dy: -Self.calloutVerticalPadding)
    }

    var hasCalloutArrow: Bool {
        guard hasCallout, let tip = calloutTip else { return false }
        return hypot(tip.x - calloutBodyRect.midX, tip.y - calloutBodyRect.midY) >= Self.calloutArrowMinDistance
    }

    var hasSecondCalloutArrow: Bool {
        guard hasCallout, let tip = secondCalloutTip else { return false }
        return hypot(tip.x - calloutBodyRect.midX, tip.y - calloutBodyRect.midY) >= Self.calloutArrowMinDistance
    }

    var calloutHandlePoint: NSPoint {
        calloutTip ?? NSPoint(x: calloutBodyRect.midX, y: calloutBodyRect.minY - Self.calloutHandleOffset)
    }

    var secondCalloutHandlePoint: NSPoint {
        secondCalloutTip ?? NSPoint(x: calloutBodyRect.maxX + Self.calloutHandleOffset, y: calloutBodyRect.midY)
    }

    func calloutAnchorPoint(for target: NSPoint) -> NSPoint {
        let r = calloutBodyRect
        return NSPoint(x: min(max(target.x, r.minX + 6), r.maxX - 6), y: min(max(target.y, r.minY + 6), r.maxY - 6))
    }

    var boundingRect: NSRect {
        var r = hasCallout ? calloutBodyRect : labelRect
        if hasCalloutArrow, let tip = calloutTip { r = r.union(NSRect(x: tip.x - 4, y: tip.y - 4, width: 8, height: 8)) }
        if hasSecondCalloutArrow, let tip = secondCalloutTip { r = r.union(NSRect(x: tip.x - 4, y: tip.y - 4, width: 8, height: 8)) }
        return r
    }

    func draw(in context: CGContext, bounds: NSRect) {
        let f = resolvedFont
        let lh = Self.lineHeight(for: f)
        let lines = text.components(separatedBy: "\n")
        NSGraphicsContext.saveGraphicsState()
        if hasCallout { drawCalloutBackgroundOnly(in: context, bodyRect: calloutBodyRect) }
        else if !text.isEmpty {
            context.saveGState()
            context.setFillColor(Self.labelBackground(for: color).cgColor)
            context.addPath(CGPath(roundedRect: labelRect, cornerWidth: Self.labelCornerRadius, cornerHeight: Self.labelCornerRadius, transform: nil))
            context.fillPath()
            context.restoreGState()
        }
        let textColor = hasCallout ? Self.contrastingTextColor(for: color) : color
        let fillAttrs: [NSAttributedString.Key: Any] = [.foregroundColor: textColor, .font: f]
        let strokeAttrs: [NSAttributedString.Key: Any]? = (hasStroke && !hasCallout) ? [
            .foregroundColor: Self.contrastingTextColor(for: color),
            .strokeColor: Self.contrastingTextColor(for: color),
            .strokeWidth: -Self.strokeWidthPercent,
            .font: f,
        ] : nil
        for (i, line) in lines.enumerated() where !line.isEmpty {
            let y = origin.y + lh * CGFloat(lines.count - 1 - i)
            if let strokeAttrs { (line as NSString).draw(at: NSPoint(x: origin.x, y: y), withAttributes: strokeAttrs) }
            (line as NSString).draw(at: NSPoint(x: origin.x, y: y), withAttributes: fillAttrs)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    func drawCalloutBackgroundOnly(in context: CGContext, bodyRect: NSRect? = nil) {
        guard hasCallout else { return }
        let body = bodyRect ?? calloutBodyRect
        context.saveGState()
        context.setFillColor(color.cgColor)
        let r = min(Self.calloutCornerRadius, min(body.width, body.height) / 2)
        context.addPath(CGPath(roundedRect: body, cornerWidth: r, cornerHeight: r, transform: nil))
        for tip in [hasCalloutArrow ? calloutTip : nil, hasSecondCalloutArrow ? secondCalloutTip : nil].compactMap({ $0 }) {
            let c = NSPoint(x: body.midX, y: body.midY)
            let ang = atan2(tip.y - c.y, tip.x - c.x) + .pi / 2
            let half: CGFloat = min(10, min(body.width, body.height) * 0.35)
            let b1 = NSPoint(x: c.x + cos(ang) * half, y: c.y + sin(ang) * half)
            let b2 = NSPoint(x: c.x - cos(ang) * half, y: c.y - sin(ang) * half)
            context.move(to: b1); context.addLine(to: tip); context.addLine(to: b2); context.closePath()
        }
        context.fillPath()
        context.restoreGState()
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        let p = unrotate(point)
        if (hasCallout ? calloutBodyRect : labelRect).insetBy(dx: -4, dy: -4).contains(p) { return true }
        if hasCalloutArrow, let tip = calloutTip, distanceFrom(p, toSegment: NSPoint(x: calloutBodyRect.midX, y: calloutBodyRect.midY), tip) <= 10 { return true }
        if hasSecondCalloutArrow, let tip = secondCalloutTip, distanceFrom(p, toSegment: NSPoint(x: calloutBodyRect.midX, y: calloutBodyRect.midY), tip) <= 10 { return true }
        return false
    }

    func translated(by delta: NSPoint) -> Annotation {
        TextAnnotation(text: text, origin: NSPoint(x: origin.x + delta.x, y: origin.y + delta.y),
                       color: color, fontSize: fontSize, fontName: fontName, rotation: rotation,
                       hasStroke: hasStroke, hasCallout: hasCallout,
                       calloutTip: calloutTip.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) },
                       secondCalloutTip: secondCalloutTip.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) })
    }

    func translatedBodyPreservingCalloutTip(by delta: NSPoint) -> TextAnnotation {
        TextAnnotation(text: text, origin: NSPoint(x: origin.x + delta.x, y: origin.y + delta.y),
                       color: color, fontSize: fontSize, fontName: fontName, rotation: rotation,
                       hasStroke: hasStroke, hasCallout: hasCallout,
                       calloutTip: hasCalloutArrow ? calloutTip : calloutTip.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) },
                       secondCalloutTip: hasSecondCalloutArrow ? secondCalloutTip : secondCalloutTip.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) })
    }

    func withRotation(_ rotation: CGFloat) -> Annotation { var c = self; c.rotation = rotation; return c }
    func withColor(_ color: NSColor) -> Annotation { TextAnnotation(text: text, origin: origin, color: color, fontSize: fontSize, fontName: fontName, rotation: rotation, hasStroke: hasStroke, hasCallout: hasCallout, calloutTip: calloutTip, secondCalloutTip: secondCalloutTip) }
    func withFontSize(_ fontSize: CGFloat) -> Annotation { TextAnnotation(text: text, origin: origin, color: color, fontSize: fontSize, fontName: fontName, rotation: rotation, hasStroke: hasStroke, hasCallout: hasCallout, calloutTip: calloutTip, secondCalloutTip: secondCalloutTip) }
    func withFontName(_ fontName: String?) -> TextAnnotation { var c = self; c.fontName = fontName; return c }
    func withStroke(_ hasStroke: Bool) -> TextAnnotation { var c = self; c.hasStroke = hasStroke; return c }
    func withCallout(_ hasCallout: Bool) -> TextAnnotation { var c = self; c.hasCallout = hasCallout; return c }
    func withCalloutTip(_ tip: NSPoint?) -> TextAnnotation { var c = self; c.calloutTip = tip; return c }
    func withSecondCalloutTip(_ tip: NSPoint?) -> TextAnnotation { var c = self; c.secondCalloutTip = tip; return c }
}

// MARK: - Number (Step Marker ① ② ③)

struct NumberAnnotation: Annotation {
    let center: NSPoint
    var tip: NSPoint?
    var controlPoint: NSPoint? = nil
    let number: Int
    let color: NSColor
    let size: CGFloat

    private static let baseRadius: CGFloat = 14

    init(center: NSPoint, tip: NSPoint? = nil, controlPoint: NSPoint? = nil, number: Int,
         color: NSColor, size: CGFloat = CGFloat(Defaults.numberSizeDefault)) {
        self.center = center; self.tip = tip; self.controlPoint = controlPoint
        self.number = number; self.color = color
        self.size = min(max(size, CGFloat(Defaults.numberSizeMin)), CGFloat(Defaults.numberSizeMax))
    }

    private var scale: CGFloat { size / CGFloat(Defaults.numberSizeDefault) }
    var radius: CGFloat { Self.baseRadius * scale }
    var arrowMinDistance: CGFloat { radius + 6 * scale }

    static func arrowMinDistance(for size: CGFloat) -> CGFloat {
        let s = min(max(size, CGFloat(Defaults.numberSizeMin)), CGFloat(Defaults.numberSizeMax)) / CGFloat(Defaults.numberSizeDefault)
        return baseRadius * s + 6 * s
    }

    var hasArrow: Bool {
        guard let tip else { return false }
        return hypot(tip.x - center.x, tip.y - center.y) >= arrowMinDistance
    }

    var defaultCurveMid: NSPoint? {
        guard hasArrow, let tip else { return nil }
        return NSPoint(x: (center.x + tip.x) / 2, y: (center.y + tip.y) / 2)
    }
    var curveHandlePoint: NSPoint? {
        guard hasArrow else { return nil }
        return controlPoint ?? defaultCurveMid
    }

    var boundingRect: NSRect {
        var r = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        if hasArrow, let tip { r = r.union(NSRect(x: tip.x - 10, y: tip.y - 10, width: 20, height: 20)) }
        if let cp = controlPoint { r = r.union(NSRect(x: cp.x - 6, y: cp.y - 6, width: 12, height: 12)) }
        return r
    }

    func draw(in context: CGContext, bounds: NSRect) {
        if hasArrow, let tip {
            ArrowAnnotation(startPoint: center, endPoint: tip, color: color, lineWidth: max(2.5, 3 * scale), style: .tapered, controlPoint: controlPoint)
                .draw(in: context, bounds: bounds)
        }
        let badgeRect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: badgeRect)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(1.5)
        context.strokeEllipse(in: badgeRect)
        context.restoreGState()

        NSGraphicsContext.saveGraphicsState()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 14 * scale),
            .foregroundColor: TextAnnotation.contrastingTextColor(for: color),
        ]
        let s = "\(number)" as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    func containsPoint(_ point: NSPoint) -> Bool {
        if hypot(point.x - center.x, point.y - center.y) <= radius + 4 { return true }
        if hasArrow, let tip {
            return ArrowAnnotation(startPoint: center, endPoint: tip, color: color, lineWidth: 3 * scale, style: .tapered, controlPoint: controlPoint)
                .containsPoint(point)
        }
        return false
    }

    func translated(by delta: NSPoint) -> Annotation {
        NumberAnnotation(center: NSPoint(x: center.x + delta.x, y: center.y + delta.y),
                         tip: tip.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) },
                         controlPoint: controlPoint.map { NSPoint(x: $0.x + delta.x, y: $0.y + delta.y) },
                         number: number, color: color, size: size)
    }

    func withTip(_ tip: NSPoint?) -> NumberAnnotation { NumberAnnotation(center: center, tip: tip, controlPoint: tip == nil ? nil : controlPoint, number: number, color: color, size: size) }
    func withControlPoint(_ cp: NSPoint?) -> NumberAnnotation { NumberAnnotation(center: center, tip: tip, controlPoint: cp, number: number, color: color, size: size) }
    func withNumber(_ n: Int) -> NumberAnnotation { NumberAnnotation(center: center, tip: tip, controlPoint: controlPoint, number: max(1, n), color: color, size: size) }
    func withColor(_ color: NSColor) -> Annotation { NumberAnnotation(center: center, tip: tip, controlPoint: controlPoint, number: number, color: color, size: size) }
    func withLineWidth(_ lineWidth: CGFloat) -> Annotation { NumberAnnotation(center: center, tip: tip, controlPoint: controlPoint, number: number, color: color, size: lineWidth) }
}
