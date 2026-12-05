import AppKit

enum SelectionStartReason: Equatable { case newSelection, existingSelectionAdjustment }

protocol SelectionViewDelegate: AnyObject {
    func selectionDidStart(reason: SelectionStartReason)
    func selectionDidComplete(rect: NSRect, inView view: NSView, isWindowSelection: Bool, windowID: CGWindowID?)
    func selectionDidChange(rect: NSRect, inView view: NSView)
    func selectionDidDoubleClickInsideSelection(inView view: NSView)
}

final class SelectionView: NSView {
    weak var delegate: SelectionViewDelegate?

    private enum State { case idle, drawing, selected }
    private enum DragAction { case none, drawNew, move, resize(HandlePosition) }
    enum HandlePosition: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, topCenter, bottomCenter, leftCenter, rightCenter
    }

    private var state: State = .idle
    private var dragAction: DragAction = .none
    private var selectionOrigin: NSPoint = .zero
    private var selectionRect: NSRect?
    private var dragStart: NSPoint = .zero
    private var dragOriginalRect: NSRect = .zero

    var annotationToolActive = false
    var selectionLocked = false { didSet { if selectionLocked != oldValue { refreshCursorRects() } } }
    var scrollCaptureActive = false
    var selectionInteractionEnabled = true {
        didSet { if selectionInteractionEnabled != oldValue { refreshCursorRects(); needsDisplay = true } }
    }
    var selectionAdjustmentBounds: NSRect?
    var selectionSizeLabelOverride: String? { didSet { needsDisplay = true } }
    var backgroundSnapshot: NSImage?
    var windowDetector: WindowDetector?

    private var hoverWindowRect: NSRect?
    private var hoverWindowFullRect: NSRect?
    private var hoverWindowID: CGWindowID?
    private var pendingWindowRect: NSRect?
    private var pendingWindowID: CGWindowID?

    private let accentColor = NSColor(red: 0, green: 212.0 / 255.0, blue: 106.0 / 255.0, alpha: 1.0)
    private let handleSize: CGFloat = 8
    private let handleHitSize: CGFloat = 12
    private let borderWidth: CGFloat = 2.0

    var currentSelectionRect: NSRect? { selectionRect }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setBackgroundSnapshot(cgImage: CGImage, pointSize: NSSize) {
        backgroundSnapshot = ScreenCapturer.retinaImage(from: cgImage, pointSize: pointSize); needsDisplay = true
    }
    func refreshHoverAtCurrentMouseLocation() {
        if state == .idle, !selectionLocked { updateWindowHover(screenPoint: NSEvent.mouseLocation) }
    }
    func updateSelectionRect(_ rect: NSRect) {
        selectionRect = rect; state = .selected; needsDisplay = true; refreshCursorRects()
    }
    func resizeByExternalDrag(handle: HandlePosition, originalRect: NSRect, currentPoint: NSPoint) {
        let r = Self.resizedRect(from: originalRect, handle: handle, currentPoint: currentPoint, bounds: selectionAdjustmentBounds ?? bounds)
        selectionRect = r; state = .selected; delegate?.selectionDidChange(rect: r, inView: self); needsDisplay = true
    }
    func finalizeExternalResize() {
        if let rect = selectionRect { delegate?.selectionDidComplete(rect: rect, inView: self, isWindowSelection: false, windowID: nil) }
    }
    func refreshCursorRects() { window?.invalidateCursorRects(for: self) }
    func dismissHoverHighlight() { clearHover() }

    override func resetCursorRects() {
        super.resetCursorRects()
        if state == .idle, !selectionLocked { addCursorRect(bounds, cursor: .crosshair) }
        else if state == .selected, selectionInteractionEnabled, let rect = selectionRect {
            for (pos, h) in zip(Self.handlePositions(for: rect), HandlePosition.allCases) {
                let r = NSRect(x: pos.x - handleHitSize / 2, y: pos.y - handleHitSize / 2, width: handleHitSize, height: handleHitSize).intersection(bounds)
                if !r.isNull { addCursorRect(r, cursor: Self.cursorForHandle(h)) }
            }
        }
    }

    @discardableResult
    func setResizeCursorIfNeeded(at point: NSPoint, from sourceView: NSView) -> Bool {
        guard state == .selected, selectionInteractionEnabled, let rect = selectionRect,
              let h = Self.hitTestHandle(point: convert(point, from: sourceView), rect: rect, hitSize: handleHitSize) else { return false }
        Self.cursorForHandle(h).set(); return true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(at: point)
        if event.clickCount >= 2, state == .selected, selectionLocked, selectionInteractionEnabled,
           let rect = selectionRect, rect.contains(point) {
            dragAction = .none; delegate?.selectionDidDoubleClickInsideSelection(inView: self); return
        }
        guard selectionInteractionEnabled else { dragAction = .none; return }
        if state == .idle, let hr = hoverWindowRect {
            pendingWindowRect = hoverWindowFullRect ?? hr; pendingWindowID = hoverWindowID
            hoverWindowRect = nil; hoverWindowFullRect = nil; hoverWindowID = nil
            selectionOrigin = point; dragStart = point; selectionRect = NSRect(origin: point, size: .zero)
            state = .drawing; dragAction = .drawNew; delegate?.selectionDidStart(reason: .newSelection); needsDisplay = true; return
        }
        if let rect = selectionRect, state == .selected {
            if let h = Self.hitTestHandle(point: point, rect: rect, hitSize: handleHitSize) {
                dragAction = .resize(h); dragStart = point; dragOriginalRect = rect
                Self.cursorForHandle(h).set(); delegate?.selectionDidStart(reason: .existingSelectionAdjustment); return
            }
            if rect.contains(point) {
                if annotationToolActive { return }
                dragAction = .move; dragStart = point; dragOriginalRect = rect
                NSCursor.arrow.set(); delegate?.selectionDidStart(reason: .existingSelectionAdjustment); return
            }
            if selectionLocked { dragAction = .none; return }
        }
        selectionOrigin = point; selectionRect = NSRect(origin: point, size: .zero)
        state = .drawing; dragAction = .drawNew; delegate?.selectionDidStart(reason: .newSelection); needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard selectionInteractionEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        switch dragAction {
        case .drawNew:
            NSCursor.crosshair.set()
            if pendingWindowRect != nil {
                guard abs(point.x - dragStart.x) >= 4 || abs(point.y - dragStart.y) >= 4 else { return }
                pendingWindowRect = nil; pendingWindowID = nil
            }
            let raw = NSRect(x: min(selectionOrigin.x, point.x), y: min(selectionOrigin.y, point.y),
                             width: abs(point.x - selectionOrigin.x), height: abs(point.y - selectionOrigin.y))
            selectionRect = NSRect(x: floor(raw.minX), y: floor(raw.minY), width: round(raw.width), height: round(raw.height))
            needsDisplay = true
        case .move:
            NSCursor.arrow.set()
            guard selectionRect != nil else { return }
            let b = selectionAdjustmentBounds ?? bounds
            let raw = dragOriginalRect.offsetBy(dx: point.x - dragStart.x, dy: point.y - dragStart.y)
            let clamped = NSRect(x: max(b.minX, min(b.maxX - raw.width, raw.origin.x)),
                                 y: max(b.minY, min(b.maxY - raw.height, raw.origin.y)), width: raw.width, height: raw.height)
            selectionRect = clamped; delegate?.selectionDidChange(rect: clamped, inView: self); needsDisplay = true
        case .resize(let h):
            Self.cursorForHandle(h).set()
            let r = Self.resizedRect(from: dragOriginalRect, handle: h, currentPoint: point, bounds: selectionAdjustmentBounds ?? bounds)
            selectionRect = r; delegate?.selectionDidChange(rect: r, inView: self); needsDisplay = true
        case .none: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard selectionInteractionEnabled else { dragAction = .none; NSCursor.arrow.set(); return }
        defer { dragAction = .none; refreshCursorRects(); updateCursor(at: point) }
        switch dragAction {
        case .drawNew:
            if let wr = pendingWindowRect {
                let wid = pendingWindowID; pendingWindowRect = nil; pendingWindowID = nil
                selectionRect = wr; state = .selected
                delegate?.selectionDidComplete(rect: wr, inView: self, isWindowSelection: true, windowID: wid)
                needsDisplay = true; return
            }
            guard let rect = selectionRect, rect.width >= 5, rect.height >= 5 else {
                selectionRect = nil; state = .idle; needsDisplay = true; return
            }
            state = .selected
            delegate?.selectionDidComplete(rect: rect, inView: self, isWindowSelection: false, windowID: nil)
            needsDisplay = true
        case .move, .resize:
            if let rect = selectionRect { delegate?.selectionDidComplete(rect: rect, inView: self, isWindowSelection: false, windowID: nil) }
            needsDisplay = true
        case .none: break
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard selectionInteractionEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        if state == .idle && !selectionLocked {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            NSCursor.crosshair.set()
            if let win = window { updateWindowHover(screenPoint: win.convertPoint(toScreen: convert(point, to: nil))) }
            else { clearHover() }
        } else { updateCursor(at: point) }
    }

    override func mouseExited(with event: NSEvent) { if state == .idle { clearHover() } }
    override func mouseEntered(with event: NSEvent) {
        if selectionInteractionEnabled { updateCursor(at: convert(event.locationInWindow, from: nil)) }
    }

    private func updateCursor(at point: NSPoint) {
        guard selectionInteractionEnabled else { NSCursor.arrow.set(); return }
        if setResizeCursorIfNeeded(at: point, from: self) { return }
        ((state == .idle && !selectionLocked) || state == .drawing ? NSCursor.crosshair : NSCursor.arrow).set()
    }

    private func updateWindowHover(screenPoint: NSPoint) {
        guard let det = windowDetector, let screen = window?.screen else { clearHover(); return }
        let ph = NSScreen.screens[0].frame.height
        guard let d = det.windowAt(cgPoint: CGPoint(x: screenPoint.x, y: ph - screenPoint.y)) else { clearHover(); return }
        let vr = NSRect(x: d.frame.origin.x - screen.frame.origin.x, y: (ph - d.frame.origin.y - d.frame.height) - screen.frame.origin.y,
                        width: d.frame.width, height: d.frame.height)
        let cl = vr.intersection(bounds)
        guard !cl.isNull, cl.width > 1, cl.height > 1 else { clearHover(); return }
        if hoverWindowRect != cl || hoverWindowFullRect != vr || hoverWindowID != d.windowID {
            hoverWindowRect = cl; hoverWindowFullRect = vr; hoverWindowID = d.windowID; needsDisplay = true
        }
    }

    private func clearHover() {
        guard hoverWindowRect != nil else { return }
        hoverWindowRect = nil; hoverWindowFullRect = nil; hoverWindowID = nil; needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let snapshot = backgroundSnapshot, !scrollCaptureActive {
            NSGraphicsContext.current?.imageInterpolation = .none
            snapshot.draw(in: bounds)
        }
        func fillCutout(_ cutout: NSRect) {
            let p = CGMutablePath(); p.addRect(bounds); p.addRect(cutout)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor); ctx.addPath(p); ctx.fillPath(using: .evenOdd)
        }
        if state == .idle, let hr = hoverWindowRect {
            fillCutout(hr); ctx.setStrokeColor(accentColor.cgColor); ctx.setLineWidth(borderWidth + 1)
            ctx.stroke(hr.insetBy(dx: -1.5, dy: -1.5)); Self.drawSizeLabel(context: ctx, rect: hr); return
        }
        guard let rect = selectionRect, (state == .drawing || state == .selected), rect.width > 0 || rect.height > 0 else { return }
        fillCutout(scrollCaptureActive ? rect.insetBy(dx: -0.5, dy: -0.5) : rect)
        if scrollCaptureActive {
            let sw = borderWidth + 1, inset = -(sw / 2 + 1)
            ctx.setStrokeColor(NSColor.systemRed.cgColor); ctx.setLineWidth(sw); ctx.stroke(rect.insetBy(dx: inset, dy: inset))
        } else {
            ctx.setStrokeColor(accentColor.cgColor); ctx.setLineWidth(borderWidth); ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.stroke(rect.insetBy(dx: -1, dy: -1)); ctx.setLineDash(phase: 0, lengths: [])
        }
        if state == .selected && selectionInteractionEnabled {
            ctx.setFillColor(accentColor.cgColor)
            for p in Self.handlePositions(for: rect) {
                ctx.fillEllipse(in: NSRect(x: p.x - handleSize / 2, y: p.y - handleSize / 2, width: handleSize, height: handleSize))
            }
            Self.drawSizeLabel(context: ctx, rect: rect)
        } else if state == .selected, let label = selectionSizeLabelOverride {
            Self.drawSizeLabel(context: ctx, rect: rect, text: label)
        }
    }

    static func drawSizeLabel(context: CGContext, rect: NSRect, text: String? = nil) {
        let label = text ?? "\(Int(rect.width)) x \(Int(rect.height))"
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white, .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)]
        let size = label.size(withAttributes: attrs)
        let lr = NSRect(x: rect.origin.x, y: rect.maxY + 4, width: size.width + 8, height: size.height + 4)
        context.setFillColor(NSColor.black.withAlphaComponent(0.6).cgColor)
        context.addPath(CGPath(roundedRect: lr, cornerWidth: 3, cornerHeight: 3, transform: nil)); context.fillPath()
        label.draw(at: NSPoint(x: lr.minX + 4, y: lr.minY + 2), withAttributes: attrs)
    }

    static func handlePositions(for r: NSRect) -> [NSPoint] {
        [NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY),
         NSPoint(x: r.midX, y: r.maxY), NSPoint(x: r.midX, y: r.minY), NSPoint(x: r.minX, y: r.midY), NSPoint(x: r.maxX, y: r.midY)]
    }

    static func hitTestHandle(point: NSPoint, rect: NSRect, hitSize: CGFloat) -> HandlePosition? {
        for (pos, h) in zip(handlePositions(for: rect), HandlePosition.allCases) {
            if NSRect(x: pos.x - hitSize / 2, y: pos.y - hitSize / 2, width: hitSize, height: hitSize).contains(point) { return h }
        }
        return nil
    }

    static func resizedRect(from original: NSRect, handle: HandlePosition, currentPoint: NSPoint, bounds: NSRect) -> NSRect {
        let minSz: CGFloat = 5
        let bp = NSPoint(x: max(bounds.minX, min(bounds.maxX, currentPoint.x)), y: max(bounds.minY, min(bounds.maxY, currentPoint.y)))
        var minX = original.minX, minY = original.minY, maxX = original.maxX, maxY = original.maxY
        switch handle {
        case .topLeft: minX = min(bp.x, maxX - minSz); maxY = max(bp.y, minY + minSz)
        case .topRight: maxX = max(bp.x, minX + minSz); maxY = max(bp.y, minY + minSz)
        case .bottomLeft: minX = min(bp.x, maxX - minSz); minY = min(bp.y, maxY - minSz)
        case .bottomRight: maxX = max(bp.x, minX + minSz); minY = min(bp.y, maxY - minSz)
        case .topCenter: maxY = max(bp.y, minY + minSz)
        case .bottomCenter: minY = min(bp.y, maxY - minSz)
        case .leftCenter: minX = min(bp.x, maxX - minSz)
        case .rightCenter: maxX = max(bp.x, minX + minSz)
        }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func cursorForHandle(_ handle: HandlePosition) -> NSCursor {
        let pos: ResizeHandleCursor.FramePosition
        switch handle {
        case .topLeft: pos = .topLeft; case .topRight: pos = .topRight; case .bottomLeft: pos = .bottomLeft; case .bottomRight: pos = .bottomRight
        case .topCenter: pos = .top; case .bottomCenter: pos = .bottom; case .leftCenter: pos = .left; case .rightCenter: pos = .right
        }
        return ResizeHandleCursor.frameResizeCursor(for: pos)
    }
    static func setCursorForHandle(_ handle: HandlePosition) { cursorForHandle(handle).set() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .mouseEnteredAndExited], owner: self, userInfo: nil))
    }
}
