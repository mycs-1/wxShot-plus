import AppKit
import Carbon
import QuartzCore
import UniformTypeIdentifiers

enum EditorToolbarPlacement {
    private static let edgeMargin: CGFloat = 8

    static func primaryToolbarRect(referenceRect: NSRect, in bounds: NSRect, size: NSSize, topSafeInset: CGFloat) -> NSRect {
        let m = edgeMargin
        let x = max(bounds.minX + m, min(bounds.maxX - size.width - m, referenceRect.maxX - size.width))
        let minY = bounds.minY + m, maxY = bounds.maxY - max(0, topSafeInset) - size.height - m
        var y = referenceRect.minY - size.height - m
        if y < minY { y = min(referenceRect.maxY + m, maxY) }
        return NSRect(x: x, y: max(minY, min(maxY, y)), width: size.width, height: size.height)
    }
}

struct FixedImageCropGeometry {
    static func adjustedSourceRect(_ sourceRect: NSRect, from oldViewport: NSRect, to newViewport: NSRect, imageBounds: NSRect) -> NSRect {
        guard oldViewport.width > 0, oldViewport.height > 0, sourceRect.width > 0, sourceRect.height > 0,
              imageBounds.width > 0, imageBounds.height > 0 else { return sourceRect }
        let sx = sourceRect.width / oldViewport.width, sy = sourceRect.height / oldViewport.height
        let proposed = NSRect(
            x: sourceRect.minX + (newViewport.minX - oldViewport.minX) * sx,
            y: sourceRect.minY + (newViewport.minY - oldViewport.minY) * sy,
            width: sourceRect.width + (newViewport.width - oldViewport.width) * sx,
            height: sourceRect.height + (newViewport.height - oldViewport.height) * sy
        ).standardized
        let clipped = proposed.intersection(imageBounds)
        return (!clipped.isNull && clipped.width > 0 && clipped.height > 0) ? clipped : sourceRect
    }
}

enum FixedImageCropRenderer {
    static func crop(_ image: NSImage, to sourceRect: NSRect) -> NSImage? {
        let imgBounds = NSRect(origin: .zero, size: image.size)
        let clipped = sourceRect.standardized.intersection(imgBounds)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        if clipped.equalTo(imgBounds) { return image }
        guard let cg = image.cgImagePreservingBacking() else { return nil }
        let pw = max(1, Int(round(clipped.width * CGFloat(cg.width) / imgBounds.width)))
        let ph = max(1, Int(round(clipped.height * CGFloat(cg.height) / imgBounds.height)))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = clipped.size
        guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc; gc.imageInterpolation = .none
        image.draw(in: NSRect(origin: .zero, size: clipped.size), from: clipped, operation: .copy, fraction: 1)
        gc.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: clipped.size); out.addRepresentation(rep); return out
    }
}

final class EditWindowController {
    private var canvasView: EditCanvasView?
    private var canvasContainerView: CanvasContainerView?
    private var canvasScrollView: EditorScrollView?
    private var selectionChromeOverlay: SelectionChromeOverlay?
    private weak var hostSelectionView: SelectionView?
    private var toolbarView: ToolbarView?
    private var subToolbarView: NSView?
    private var captureRect: CGRect
    private var screen: NSScreen
    private var selectionRect: NSRect
    private var selectionViewRect: NSRect
    private let onComplete: (NSImage?) -> Void
    private let onRequestFocusReturn: (() -> Void)?
    private let isLiveScreenCapture: Bool
    private var activeTool: EditTool = .none
    var isWindowCapture: Bool = false

    private var preSnapshot: CGImage?
    private var overrideBaseImage: NSImage?
    private var overrideBaseImageCropRect: NSRect?
    private var croppedOverrideBaseImage: NSImage?
    private var windowBaseImage: NSImage?
    private let keepsHostWindowAcrossSpaces: Bool

    private var scrollCapturer: ScrollCapturer?
    private var isScrollCapturing = false
    private var isScrollCaptureFinalizing = false
    private var scrollCaptureControlWindow: ScrollCaptureControlWindow?
    private var scrollPreviewWindow: ScrollPreviewWindow?
    private var scrollCaptureHintWindow: ScrollCaptureHintWindow?
    private var manualScrollCaptureTimer: DispatchSourceTimer?
    private var scrollCaptureKeyMonitor: Any?
    private var isCropping = false
    private var scrollCropView: ScrollCropView?
    private var scrollCropControlWindow: ScrollCropControlWindow?

    private var isScrollCaptureBusy: Bool { isScrollCapturing || isScrollCaptureFinalizing }
    private var shouldShowSelectionChrome: Bool {
        Self.shouldShowSelectionChrome(hasPreviewImage: canvasView?.hasPreviewImage == true, isScrollCaptureBusy: isScrollCaptureBusy, isCropping: isCropping)
    }
    static func shouldShowSelectionChrome(hasPreviewImage: Bool, isScrollCaptureBusy: Bool, isCropping: Bool) -> Bool {
        !hasPreviewImage && !isScrollCaptureBusy && !isCropping
    }
    private var isScrollCaptureAllowed: Bool { overrideBaseImage == nil && isLiveScreenCapture && !isWindowCapture }

    private var currentColor: NSColor = EditorStyleDefaults.primaryColor
    private var currentLineWidth: CGFloat = EditorStyleDefaults.standardLineWidth
    private var currentNumberSize: CGFloat = EditorStyleDefaults.numberSize
    private var currentArrowStyle: ArrowStyle = Defaults.lastArrowStyle
    private var currentMosaicBlockSize: CGFloat = CGFloat(Defaults.mosaicBlockSize)
    private var currentMosaicStyle: MosaicStyle = Defaults.mosaicStyle
    private var currentMosaicBlurRadius: CGFloat = CGFloat(Defaults.mosaicBlurRadius)
    private var currentFontSize: CGFloat = CGFloat(Defaults.lastTextFontSize)
    private var currentFontName: String? = Defaults.textFontName
    private var currentTextStroke: Bool = Defaults.lastTextStroke
    private var currentTextCallout: Bool = Defaults.lastTextCallout
    private var currentShapeFillMode: ShapeFillMode = Defaults.lastShapeFillMode
    private var currentShapeStrokeStyle: ShapeStrokeStyle = Defaults.lastShapeStrokeStyle
    private var currentMarkerColor: NSColor = EditorStyleDefaults.markerColor
    private var currentMarkerLineWidth: CGFloat = EditorStyleDefaults.markerLineWidth
    private var currentEmoji: String?
    private var recentEmojis: [String] = Defaults.recentEmojis
    private var emojiPopover: NSPopover?
    private var pickedColorSwatch: NSColor?
    private var inPlaceTranslationTask: Task<Void, Never>?
    private var prefetchedOCRTask: Task<[RecognizedTextLine], Never>?
    private var prefetchedOCRRect: CGRect = .null
    private var prefetchDebounceWork: DispatchWorkItem?
    private var isTranslatingInPlace = false
    private var settingsArmedUntil: Date?

    var isTextEditing: Bool { canvasView?.isTextEditing == true }
    var hasEditsAtRisk: Bool { canvasView?.canUndo == true || (NSEvent.pressedMouseButtons & 1) != 0 }

    init(
        captureRect: CGRect, screen: NSScreen, selectionRect: NSRect, selectionViewRect: NSRect,
        hostSelectionView: SelectionView, preSnapshot: CGImage? = nil, overrideBaseImage: NSImage? = nil,
        windowBaseImage: NSImage? = nil, isWindowCapture: Bool = false, onRequestFocusReturn: (() -> Void)? = nil,
        isLiveScreenCapture: Bool = false, keepsHostWindowAcrossSpaces: Bool = false, onComplete: @escaping (NSImage?) -> Void
    ) {
        self.captureRect = captureRect; self.screen = screen; self.selectionRect = selectionRect
        self.selectionViewRect = selectionViewRect; self.hostSelectionView = hostSelectionView
        self.preSnapshot = preSnapshot; self.overrideBaseImage = overrideBaseImage
        if let img = overrideBaseImage {
            self.overrideBaseImageCropRect = NSRect(origin: .zero, size: img.size)
            self.croppedOverrideBaseImage = img
        }
        self.windowBaseImage = windowBaseImage; self.keepsHostWindowAcrossSpaces = keepsHostWindowAcrossSpaces
        self.isWindowCapture = isWindowCapture; self.onRequestFocusReturn = onRequestFocusReturn
        self.isLiveScreenCapture = isLiveScreenCapture; self.onComplete = onComplete
    }

    func show() {
        guard let hostSelectionView else { onComplete(nil); onRequestFocusReturn?(); return }
        let canvasSize = canvasContentSize(for: selectionViewRect.size)
        let scrollView = EditorScrollView(frame: selectionViewRect)
        scrollView.drawsBackground = false; scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false; scrollView.hasVerticalScroller = canvasSize.height > selectionViewRect.height + 0.5
        scrollView.autohidesScrollers = true; scrollView.scrollerStyle = .overlay; scrollView.automaticallyAdjustsContentInsets = false

        let canvas = EditCanvasView(frame: NSRect(origin: .zero, size: canvasSize))
        canvas.hostSelectionView = hostSelectionView; canvas.captureRect = captureRect; canvas.captureScreen = screen
        canvas.preSnapshot = preSnapshot; canvas.overrideBaseImage = effectiveOverrideBaseImage; canvas.windowBaseImage = windowBaseImage
        canvas.autoresizingMask = []
        canvas.onAnnotationSelected = { [weak self] in self?.handleAnnotationSelectionChanged($0) }
        canvas.onMultiSelectionChanged = { [weak self] in if $0 { self?.selectTool(.none) } }
        canvas.onHistoryStateChanged = { [weak self] u, r in self?.updateHistoryButtons(canUndo: u, canRedo: r) }
        canvas.onImageRotationChanged = { [weak self] in self?.layoutRotatedImage() }
        canvas.onEmojiStamped = { [weak self] in self?.handleEmojiStamped() }

        let container = CanvasContainerView(canvasView: canvas)
        container.autoresizingMask = []
        scrollView.documentView = container; scrollView.editorCanvasView = canvas; scrollView.isInteractionEnabled = overrideBaseImage != nil
        self.canvasScrollView = scrollView; self.canvasView = canvas; self.canvasContainerView = container
        hostSelectionView.addSubview(scrollView)
        resetCanvasScrollPosition()

        let overlay = SelectionChromeOverlay(frame: hostSelectionView.bounds)
        overlay.autoresizingMask = [.width, .height]; overlay.selectionView = hostSelectionView
        hostSelectionView.addSubview(overlay); self.selectionChromeOverlay = overlay

        showToolbar()
        repositionFloatingChrome()
        updateEditorInteractionState()
        updateHistoryButtons(canUndo: canvas.canUndo, canRedo: canvas.canRedo)
        bringEditorToFront()
        scheduleSpeculativeOCRPrefetch(delay: 0)
    }

    private func showToolbar() {
        guard let hostSelectionView else { return }
        let items = Defaults.toolbarLayout.primary
        guard !items.isEmpty else { return }
        let tv = ToolbarView(items: items, orientation: .horizontal)
        tv.onItemTriggered = { [weak self] in _ = self?.performToolbarItem($0, togglesSelectedTool: true) }
        tv.frame = toolbarRect(in: hostSelectionView.bounds, size: tv.preferredSize)
        styleFloatingHUD(tv); self.toolbarView = tv; hostSelectionView.addSubview(tv)
        updateCaptureActionAvailability()
    }

    @discardableResult
    private func performToolbarItem(_ item: ToolbarItemID, togglesSelectedTool: Bool) -> Bool {
        if let tool = item.editTool { selectTool(togglesSelectedTool && activeTool == tool ? .none : tool); return true }
        switch item {
        case .insertImage: showInsertImageMenu()
        case .undo: _ = canvasView?.undo()
        case .redo: _ = canvasView?.redo()
        case .scrollCapture: toggleScrollCapture()
        case .rotate: showRotationSubToolbar()
        case .ocr: performOCR()
        case .screenshotTranslate: performTranslate()
        case .share: share()
        case .more: showMoreMenu()
        case .save: save()
        case .pin: pin()
        case .close: close()
        case .confirm: confirm()
        case .settings: openSettings()
        default: return false
        }
        return true
    }

    private var toolbars: [ToolbarView] { toolbarView.map { [$0] } ?? [] }
    private var subToolbarAnchorFrame: NSRect? { toolbarView?.frame }
    private func updateHistoryButtons(canUndo: Bool, canRedo: Bool) { toolbars.forEach { $0.setUndoEnabled(canUndo); $0.setRedoEnabled(canRedo) } }
    private func updateCaptureActionAvailability() {
        let on = isScrollCaptureAllowed && !isScrollCaptureBusy && canvasView?.hasPreviewImage != true
        toolbars.forEach { $0.setScrollCaptureEnabled(on) }
    }

    func updateLayout(selectionRect: NSRect, selectionViewRect: NSRect, captureRect: CGRect) {
        if selectionViewRect != self.selectionViewRect || captureRect != self.captureRect {
            resetInPlaceTranslation(dismissToast: isTranslatingInPlace)
        }
        if !isWindowCapture, overrideBaseImage == nil { windowBaseImage = nil }
        let prev = self.selectionViewRect
        self.selectionRect = selectionRect; self.selectionViewRect = selectionViewRect; self.captureRect = captureRect

        if let img = overrideBaseImage, let cropRect = overrideBaseImageCropRect {
            let rot = canvasView?.imageRotation ?? .none, xf = rot.transform(for: img.size)
            let oriented = FixedImageCropGeometry.adjustedSourceRect(cropRect.applying(xf), from: prev, to: selectionViewRect,
                                                                     imageBounds: NSRect(origin: .zero, size: rot.orientedSize(img.size)))
            let adjusted = oriented.applying(xf.inverted())
            canvasView?.preserveAnnotationImagePositions(from: cropRect, to: adjusted)
            overrideBaseImageCropRect = adjusted
            croppedOverrideBaseImage = FixedImageCropRenderer.crop(img, to: adjusted) ?? croppedOverrideBaseImage
            canvasView?.overrideBaseImage = effectiveOverrideBaseImage
            let sz = rot.orientedSize(adjusted.size)
            hostSelectionView?.selectionSizeLabelOverride = "\(max(1, Int(round(sz.width)))) x \(max(1, Int(round(sz.height))))"
        }
        if !isWindowCapture { canvasView?.windowBaseImage = nil }
        let canvasSize = canvasContentSize(for: selectionViewRect.size)
        if overrideBaseImage == nil { canvasView?.preserveAnnotationScreenPositions(from: prev, to: selectionViewRect) }
        canvasView?.updateViewportSize(canvasSize); canvasContainerView?.canvasSizeDidChange()
        canvasView?.captureRect = captureRect; canvasView?.captureScreen = screen; canvasView?.needsDisplay = true
        updateCanvasFrame(); updateCaptureActionAvailability(); repositionFloatingChrome()
        scheduleSpeculativeOCRPrefetch(delay: 0.14)
    }

    private func canvasContentSize(for viewport: NSSize) -> NSSize {
        guard let img = effectiveOverrideBaseImage, img.size.width > 0, img.size.height > 0, viewport.width > 0 else { return viewport }
        let rot = canvasView?.imageRotation ?? .none, ps = canvasView?.presentationScale ?? 1
        let scale = viewport.width / rot.orientedSize(img.size).width / ps
        return NSSize(width: img.size.width * scale, height: max(1, floor(img.size.height * scale)))
    }
    private var effectiveOverrideBaseImage: NSImage? { croppedOverrideBaseImage ?? overrideBaseImage }

    private func selectTool(_ tool: EditTool) {
        if tool != .none { canvasView?.clearMultiSelection() }
        activeTool = tool; canvasView?.activeTool = tool
        if tool == .ellipse, currentShapeStrokeStyle == .rounded { currentShapeStrokeStyle = .standard }
        pushCurrentStyleToCanvas()
        toolbars.forEach { $0.updateSelection(tool: tool) }
        updateEditorInteractionState(); showSubToolbar(for: tool); bringEditorToFront()
    }

    private func handleAnnotationSelectionChanged(_ annotation: Annotation?) {
        guard let annotation, let tool = tool(for: annotation), tool != .none else { return }
        seedCurrentValues(from: annotation); pushCurrentStyleToCanvas()
        if activeTool != tool { selectTool(tool) } else { showSubToolbar(for: tool) }
    }

    private func pushCurrentStyleToCanvas() {
        guard let c = canvasView else { return }
        c.currentColor = currentColor; c.currentLineWidth = currentLineWidth; c.currentNumberSize = currentNumberSize
        c.currentArrowStyle = currentArrowStyle; c.currentMosaicBlockSize = currentMosaicBlockSize
        c.currentMosaicStyle = currentMosaicStyle; c.currentMosaicBlurRadius = currentMosaicBlurRadius
        c.currentFontSize = currentFontSize; c.currentFontName = currentFontName
        c.currentTextStroke = currentTextStroke; c.currentTextCallout = currentTextCallout
        c.currentShapeFillMode = currentShapeFillMode; c.currentShapeStrokeStyle = currentShapeStrokeStyle
        c.currentEmoji = currentEmoji; c.currentMarkerColor = currentMarkerColor; c.currentMarkerLineWidth = currentMarkerLineWidth
    }

    private func tool(for a: Annotation) -> EditTool? {
        switch a {
        case is TextAnnotation: return .text; case is RectAnnotation: return .rectangle
        case is EllipseAnnotation: return .ellipse; case is ArrowAnnotation: return .arrow
        case is LineAnnotation: return .line; case is PenAnnotation: return .pen
        case is MarkerAnnotation: return .marker; case is SpotlightAnnotation: return .spotlight
        case is MosaicAnnotation: return .mosaic; case is MagnifierAnnotation: return .magnifier
        case is NumberAnnotation: return .numbered; case is EmojiAnnotation: return .emoji
        default: return nil
        }
    }

    private func seedCurrentValues(from a: Annotation) {
        switch a {
        case let t as TextAnnotation:
            currentColor = t.color; currentFontSize = t.fontSize; currentFontName = t.fontName
            currentTextStroke = t.hasStroke; currentTextCallout = t.hasCallout
        case let p as PenAnnotation: currentColor = p.color; currentLineWidth = p.lineWidth
        case let m as MarkerAnnotation: currentMarkerColor = m.color; currentMarkerLineWidth = m.lineWidth
        case let m as MosaicAnnotation:
            currentMosaicBlockSize = m.blockSize; currentMosaicStyle = m.style; currentMosaicBlurRadius = m.blurRadius
        case let m as MagnifierAnnotation: currentColor = m.color; currentLineWidth = m.lineWidth
        case let r as RectAnnotation:
            currentColor = r.color; currentLineWidth = r.lineWidth; currentShapeFillMode = r.fillMode; currentShapeStrokeStyle = r.strokeStyle
        case let e as EllipseAnnotation:
            currentColor = e.color; currentLineWidth = e.lineWidth; currentShapeFillMode = e.fillMode
            currentShapeStrokeStyle = e.strokeStyle == .rounded ? .standard : e.strokeStyle
        case let ar as ArrowAnnotation:
            currentColor = ar.color; currentLineWidth = ar.lineWidth; currentArrowStyle = ar.style
        case let l as LineAnnotation: currentColor = l.color; currentLineWidth = l.lineWidth
        case let n as NumberAnnotation: currentColor = n.color; currentNumberSize = n.size
        case is EmojiAnnotation: currentEmoji = nil; canvasView?.currentEmoji = nil
        default: break
        }
    }

    private func showSubToolbar(for tool: EditTool) {
        dismissEmojiPopover(); subToolbarView?.removeFromSuperview(); subToolbarView = nil
        toolbars.forEach { $0.setActive(false, for: .rotate) }
        switch tool {
        case .pen, .line, .magnifier:
            showColorSizeSubToolbar(sizes: EditorStyleDefaults.standardLineSizes, currentSize: currentLineWidth,
                                    onSize: { [weak self] in self?.setCurrentDrawingLineWidth($0) })
        case .arrow:
            showColorSizeSubToolbar(sizes: EditorStyleDefaults.standardLineSizes, currentSize: currentLineWidth,
                                    onSize: { [weak self] in self?.setCurrentDrawingLineWidth($0) },
                                    arrowStyle: currentArrowStyle, onArrowStyle: { [weak self] in self?.setArrowStyle($0) })
        case .rectangle, .ellipse:
            showColorSizeSubToolbar(sizes: EditorStyleDefaults.standardLineSizes, currentSize: currentLineWidth,
                                    onSize: { [weak self] in self?.setCurrentDrawingLineWidth($0) },
                                    shapeFillMode: currentShapeFillMode, onShapeFillMode: { [weak self] in self?.setShapeFillMode($0) },
                                    shapeStrokeStyle: currentShapeStrokeStyle,
                                    shapeStrokePreviewShape: tool == .ellipse ? .ellipse : .rectangle,
                                    onShapeStrokeStyle: { [weak self] in self?.setShapeStrokeStyle($0) })
        case .marker:
            showColorSizeSubToolbar(sizes: EditorStyleDefaults.markerLineSizes, currentColor: currentMarkerColor,
                                    currentSize: currentMarkerLineWidth, sizeMaxValue: CGFloat(Defaults.markerLineWidthMax),
                                    onColor: { [weak self] in self?.setCurrentMarkerColor($0) },
                                    onSize: { [weak self] in self?.setCurrentMarkerLineWidth($0) })
        case .numbered:
            showColorSizeSubToolbar(sizes: [CGFloat(Defaults.numberSizeDefault)], currentSize: currentNumberSize,
                                    sizeMinValue: CGFloat(Defaults.numberSizeMin), sizeMaxValue: CGFloat(Defaults.numberSizeMax),
                                    onSize: { [weak self] in self?.setCurrentNumberSize($0) })
        case .text: showTextSubToolbar()
        case .emoji: showEmojiSubToolbar()
        case .mosaic: showMosaicSubToolbar()
        default: break
        }
    }

    private func showColorSizeSubToolbar(
        sizes: [CGFloat], currentColor: NSColor? = nil, currentSize: CGFloat,
        sizeMinValue: CGFloat = CGFloat(Defaults.editorLineWidthMin), sizeMaxValue: CGFloat = CGFloat(Defaults.editorLineWidthMax),
        onColor: ((NSColor) -> Void)? = nil, onSize: ((CGFloat) -> Void)? = nil,
        shapeFillMode: ShapeFillMode? = nil, onShapeFillMode: ((ShapeFillMode) -> Void)? = nil,
        shapeStrokeStyle: ShapeStrokeStyle? = nil, shapeStrokePreviewShape: ShapeStrokePreviewShape = .rectangle,
        onShapeStrokeStyle: ((ShapeStrokeStyle) -> Void)? = nil, arrowStyle: ArrowStyle? = nil, onArrowStyle: ((ArrowStyle) -> Void)? = nil
    ) {
        guard let host = hostSelectionView, let anchor = subToolbarAnchorFrame else { return }
        let w = ColorSizeSubToolbar.preferredWidth(sizes: sizes, dynamicColor: pickedColorSwatch, showsShapeFillModes: shapeFillMode != nil,
                                                   showsShapeStrokeStyles: shapeStrokeStyle != nil, shapeStrokePreviewShape: shapeStrokePreviewShape,
                                                   showsArrowStyles: arrowStyle != nil)
        let view = ColorSizeSubToolbar(frame: subToolbarRect(width: w, height: 36, toolbarFrame: anchor, in: host.bounds),
                                       sizes: sizes, currentColor: currentColor ?? self.currentColor, dynamicColor: pickedColorSwatch,
                                       currentSize: currentSize, sizeMinValue: sizeMinValue, sizeMaxValue: sizeMaxValue,
                                       shapeFillMode: shapeFillMode, shapeStrokeStyle: shapeStrokeStyle,
                                       shapeStrokePreviewShape: shapeStrokePreviewShape, arrowStyle: arrowStyle)
        view.onColorChanged = { [weak self] c in
            if let onColor { onColor(c) } else { self?.setCurrentDrawingColor(c) }
            self?.canvasView?.mutateSelectedAnnotationAtomic { $0.withColor(c) }
        }
        view.onSizeBegan = { [weak self] in self?.canvasView?.beginSelectionAdjustment() }
        view.onSizeChanged = { [weak self] s in onSize?(s); self?.canvasView?.mutateSelectedAnnotationLive { $0.withLineWidth(s) } }
        view.onSizeEnded = { [weak self] in self?.canvasView?.commitSelectionAdjustment() }
        view.onShapeFillModeChanged = onShapeFillMode; view.onShapeStrokeStyleChanged = onShapeStrokeStyle; view.onArrowStyleChanged = onArrowStyle
        attachSubToolbar(view, to: host)
    }

    private func showTextSubToolbar() {
        guard let host = hostSelectionView, let anchor = subToolbarAnchorFrame else { return }
        let view = TextSubToolbar(frame: subToolbarRect(width: TextSubToolbar.preferredWidth(dynamicColor: pickedColorSwatch), height: 36, toolbarFrame: anchor, in: host.bounds),
                                  currentColor: currentColor, currentFontSize: currentFontSize, currentFontName: currentFontName,
                                  dynamicColor: pickedColorSwatch, strokeEnabled: currentTextStroke, calloutEnabled: currentTextCallout)
        view.onColorChanged = { [weak self] c in self?.setCurrentDrawingColor(c); self?.canvasView?.mutateSelectedAnnotationAtomic { $0.withColor(c) } }
        view.onStrokeChanged = { [weak self] on in
            self?.currentTextStroke = on; self?.canvasView?.currentTextStroke = on; Defaults.lastTextStroke = on
            self?.canvasView?.mutateSelectedAnnotationAtomic { ($0 as? TextAnnotation)?.withStroke(on) ?? $0 }
        }
        view.onCalloutChanged = { [weak self] on in
            self?.currentTextCallout = on; self?.canvasView?.currentTextCallout = on; Defaults.lastTextCallout = on
            self?.canvasView?.mutateSelectedAnnotationAtomic { ($0 as? TextAnnotation)?.withCallout(on) ?? $0 }
        }
        view.onFontSizeBegan = { [weak self] in self?.canvasView?.beginSelectionAdjustment() }
        view.onFontSizeChanged = { [weak self] s in
            self?.currentFontSize = s; self?.canvasView?.currentFontSize = s; Defaults.lastTextFontSize = Double(s)
            self?.canvasView?.mutateSelectedAnnotationLive { $0.withFontSize(s) }
        }
        view.onFontSizeEnded = { [weak self] in self?.canvasView?.commitSelectionAdjustment() }
        view.onFontNameChanged = { [weak self] fn in
            self?.currentFontName = fn; self?.canvasView?.currentFontName = fn; Defaults.textFontName = fn
            self?.canvasView?.mutateSelectedAnnotationAtomic { ($0 as? TextAnnotation)?.withFontName(fn) ?? $0 }
        }
        view.onFontMenuClosed = { [weak self] in self?.bringEditorToFront() }
        attachSubToolbar(view, to: host)
    }

    private func showMosaicSubToolbar() {
        guard let host = hostSelectionView, let anchor = subToolbarAnchorFrame else { return }
        let view = MosaicSubToolbar(frame: subToolbarRect(width: MosaicSubToolbar.preferredWidth, height: 36, toolbarFrame: anchor, in: host.bounds),
                                    style: currentMosaicStyle, blockSize: currentMosaicBlockSize, blurRadius: currentMosaicBlurRadius)
        view.onAdjustmentBegan = { [weak self] in self?.canvasView?.beginSelectionAdjustment(forMosaic: true) }
        view.onSettingsChanged = { [weak self] style, blockSize, blurRadius in
            guard let self else { return }
            self.currentMosaicStyle = style; self.currentMosaicBlockSize = blockSize; self.currentMosaicBlurRadius = blurRadius
            self.canvasView?.currentMosaicStyle = style; self.canvasView?.currentMosaicBlockSize = blockSize; self.canvasView?.currentMosaicBlurRadius = blurRadius
            Defaults.mosaicStyle = style; Defaults.mosaicBlockSize = Double(blockSize); Defaults.mosaicBlurRadius = Double(blurRadius)
            self.canvasView?.mutateSelectedMosaicLive(style: style, blockSize: blockSize, blurRadius: blurRadius)
        }
        view.onAdjustmentEnded = { [weak self] in self?.canvasView?.commitSelectionAdjustment(); self?.bringEditorToFront() }
        attachSubToolbar(view, to: host)
    }

    private func showEmojiSubToolbar() {
        guard let host = hostSelectionView, let anchor = subToolbarAnchorFrame else { return }
        let w = min(EmojiSubToolbar.preferredVisibleWidth, max(EmojiSubToolbar.minimumVisibleWidth, host.bounds.width - 16))
        let view = EmojiSubToolbar(frame: subToolbarRect(width: w, height: 42, toolbarFrame: anchor, in: host.bounds),
                                   emojis: Self.recentEmojiChoices(from: recentEmojis), selectedEmoji: currentEmoji)
        view.onEmojiSelected = { [weak self, weak view] in self?.selectEmoji($0, subToolbar: view, promotesToRecent: false) }
        view.onMoreRequested = { [weak self, weak view] in self?.showEmojiPicker(anchoredTo: $0, subToolbar: view) }
        attachSubToolbar(view, to: host)
    }

    private func attachSubToolbar(_ view: NSView, to host: SelectionView) {
        styleFloatingHUD(view); host.addSubview(view); subToolbarView = view
    }

    private func selectEmoji(_ emoji: String, subToolbar: EmojiSubToolbar?, promotesToRecent: Bool) {
        currentEmoji = emoji; canvasView?.currentEmoji = emoji
        if promotesToRecent, !Self.recentEmojiChoices(from: recentEmojis).contains(emoji) {
            var next = [emoji]
            for e in Self.recentEmojiChoices(from: recentEmojis) + Self.defaultRecentEmojiChoices where !next.contains(e) { next.append(e) }
            recentEmojis = Array(next.prefix(10)); Defaults.recentEmojis = recentEmojis
            subToolbar?.emojis = Self.recentEmojiChoices(from: recentEmojis)
        }
        subToolbar?.selectedEmoji = emoji; dismissEmojiPopover(); bringEditorToFront()
    }

    private func showEmojiPicker(anchoredTo anchor: NSView, subToolbar: EmojiSubToolbar?) {
        dismissEmojiPopover()
        let picker = EmojiPickerView(frame: NSRect(origin: .zero, size: EmojiPickerView.preferredSize),
                                     emojis: Self.emojiPickerChoices, selectedEmoji: currentEmoji)
        picker.onEmojiSelected = { [weak self, weak subToolbar] in self?.selectEmoji($0, subToolbar: subToolbar, promotesToRecent: true) }
        let vc = NSViewController(); vc.view = picker
        let pop = NSPopover(); pop.behavior = .transient; pop.animates = true
        pop.contentSize = EmojiPickerView.preferredSize; pop.contentViewController = vc
        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY); emojiPopover = pop
    }

    private func dismissEmojiPopover() { emojiPopover?.performClose(nil); emojiPopover = nil }
    private func handleEmojiStamped() {
        currentEmoji = nil; canvasView?.currentEmoji = nil
        (subToolbarView as? EmojiSubToolbar)?.selectedEmoji = nil; dismissEmojiPopover(); NSCursor.arrow.set()
    }

    private func repositionFloatingChrome() {
        guard let host = hostSelectionView else { return }
        if let tv = toolbarView { tv.frame = toolbarRect(in: host.bounds, size: tv.preferredSize) }
        if let sub = subToolbarView, let anchor = subToolbarAnchorFrame {
            sub.frame = subToolbarRect(width: sub.frame.width, height: sub.frame.height, toolbarFrame: anchor, in: host.bounds)
        }
        let vis = shouldShowSelectionChrome
        selectionChromeOverlay?.isHidden = !vis
        selectionChromeOverlay?.update(rect: selectionViewRect, active: vis)
    }

    // MARK: - Rotation & Scroll Capture

    private func showRotationSubToolbar() {
        guard !isScrollCaptureBusy, !isCropping, let host = hostSelectionView, let anchor = subToolbarAnchorFrame else { return }
        if subToolbarView is RotationSubToolbar { showSubToolbar(for: activeTool); return }
        selectTool(.none)
        let view = RotationSubToolbar(frame: subToolbarRect(width: 92, height: 36, toolbarFrame: anchor, in: host.bounds))
        view.onRotate = { [weak self] in self?.rotateImage(clockwise: $0) }
        attachSubToolbar(view, to: host)
        toolbars.forEach { $0.setActive(true, for: .rotate) }
    }

    private func rotateImage(clockwise: Bool) {
        guard !isScrollCaptureBusy, !isCropping, let canvasView else { return }
        canvasView.commitActiveTextEditing()
        if overrideBaseImage == nil, !canvasView.hasPreviewImage, let image = canvasView.resolveBaseImageForEditing() {
            overrideBaseImage = image; overrideBaseImageCropRect = NSRect(origin: .zero, size: image.size)
            croppedOverrideBaseImage = image; canvasView.overrideBaseImage = image
        }
        canvasView.rotateImage(clockwise: clockwise)
        resetInPlaceTranslation(dismissToast: isTranslatingInPlace)
    }

    private func layoutRotatedImage() {
        guard let canvasView, let host = hostSelectionView, let win = host.window else { return }
        let oriented = canvasView.imageRotation.orientedSize(canvasView.bounds.size)
        guard oriented.width > 0, oriented.height > 0 else { return }
        let vis = NSRect(x: screen.visibleFrame.minX - screen.frame.minX, y: screen.visibleFrame.minY - screen.frame.minY,
                         width: screen.visibleFrame.width, height: screen.visibleFrame.height)
        canvasView.setPresentationScale(min(1, floor(vis.width * 0.70) / oriented.width))
        let ds = canvasView.orientedDisplaySize
        let vp = NSSize(width: ds.width, height: min(ds.height, max(1, vis.height - 120)))
        let org = NSPoint(x: max(vis.minX, min(selectionViewRect.midX - vp.width / 2, vis.maxX - vp.width)),
                          y: max(vis.minY, min(selectionViewRect.midY - vp.height / 2, vis.maxY - vp.height)))
        selectionViewRect = NSRect(origin: org, size: vp)
        selectionRect = win.convertToScreen(host.convert(selectionViewRect, to: nil))
        let ph = NSScreen.screens.first?.frame.height ?? screen.frame.height
        captureRect = CGRect(x: selectionRect.minX, y: ph - selectionRect.maxY, width: selectionRect.width, height: selectionRect.height)
        host.updateSelectionRect(selectionViewRect); host.selectionLocked = true
        if let src = overrideBaseImage, let crop = overrideBaseImageCropRect {
            let rot = canvasView.imageRotation, oc = crop.applying(rot.transform(for: src.size)), full = rot.orientedSize(src.size)
            let ss = ds.width / oc.width
            host.selectionAdjustmentBounds = NSRect(x: org.x - oc.minX * ss, y: org.y - oc.minY * ss,
                                                    width: full.width * ss, height: full.height * ss).intersection(vis)
        }
        if let img = canvasView.resolveBaseImageForEditing() {
            host.selectionSizeLabelOverride = Self.sizeLabelText(for: canvasView.imageRotation.orientedSize(img.size))
        }
        canvasContainerView?.canvasSizeDidChange(); updateCanvasFrame()
        updateEditorInteractionState(); updateCaptureActionAvailability(); repositionFloatingChrome()
    }

    private func toggleScrollCapture() {
        guard isScrollCaptureAllowed, !isScrollCaptureFinalizing, canvasView?.hasPreviewImage != true else { return }
        isScrollCapturing ? stopScrollCapture() : startScrollCapture()
    }

    private func startScrollCapture() {
        guard isScrollCaptureAllowed, !isScrollCaptureBusy, canvasView?.hasPreviewImage != true else { return }
        isScrollCapturing = true; activeTool = .none; canvasView?.activeTool = .none
        toolbars.forEach { $0.updateSelection(tool: .none); $0.setScrollCaptureActive(true) }
        dismissEmojiPopover(); subToolbarView?.removeFromSuperview(); subToolbarView = nil
        hostSelectionView?.scrollCaptureActive = true; updateEditorInteractionState()
        hostSelectionView?.display(); CATransaction.flush()

        let hint = ScrollCaptureHintWindow(text: L10n.scrollCaptureManualHint)
        hint.present(in: selectionRect); scrollCaptureHintWindow = hint
        let capturer = ScrollCapturer(rect: captureRect, screen: screen,
                                      excludingWindowNumbers: Self.scrollCaptureExcludedWindowNumbers(selectionWindow: hostSelectionView?.window, hintWindow: hint))
        capturer.onPreviewUpdated = { [weak self] img in
            guard let self, self.isScrollCapturing else { return }
            if self.scrollPreviewWindow == nil { self.scrollPreviewWindow = ScrollPreviewWindow() }
            self.scrollPreviewWindow?.updatePreview(img, anchorRect: self.selectionRect)
        }
        capturer.onScrollingTooFast = { [weak self] in
            if let self, self.isScrollCapturing { ToastWindow.show(message: L10n.wxScrollTooFast, on: self.screen, duration: 2.0) }
        }
        scrollCapturer = capturer
        removeScrollCaptureKeyMonitor()
        scrollCaptureKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            if self?.isScrollCapturing == true { self?.stopScrollCapture() }
        }
        if let host = hostSelectionView, let win = host.window,
           let tb = toolbars.first(where: { $0.contains(.scrollCapture) }), let bf = tb.scrollCaptureButtonFrame {
            let screenRect = win.convertToScreen(host.convert(tb.convert(bf, to: host), to: nil))
            let cw = ScrollCaptureControlWindow(buttonFrame: screenRect) { [weak self] in self?.toggleScrollCapture() }
            scrollCaptureControlWindow = cw; cw.orderFrontRegardless()
        }
        toolbars.forEach { $0.isHidden = true }
        hostSelectionView?.window?.ignoresMouseEvents = true
        NSApp.deactivate()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "wxshot.manual-scroll-capture", qos: .userInitiated))
        manualScrollCaptureTimer = timer
        timer.schedule(deadline: .now() + 0.1, repeating: 0.06, leeway: .milliseconds(10))
        timer.setEventHandler { [weak capturer] in capturer?.captureManualSynchronously() }
        timer.resume()
    }

    static func scrollCaptureExcludedWindowNumbers(selectionWindow: NSWindow?, hintWindow: NSWindow) -> [CGWindowID] {
        [selectionWindow, hintWindow].compactMap { ($0?.windowNumber ?? 0) > 0 ? CGWindowID($0!.windowNumber) : nil }
    }

    private func stopManualScrollCapture() {
        manualScrollCaptureTimer?.setEventHandler {}; manualScrollCaptureTimer?.cancel(); manualScrollCaptureTimer = nil
    }
    private func removeScrollCaptureKeyMonitor() {
        if let m = scrollCaptureKeyMonitor { NSEvent.removeMonitor(m); scrollCaptureKeyMonitor = nil }
    }

    private func stopScrollCapture() {
        guard isScrollCapturing else { return }
        isScrollCapturing = false; isScrollCaptureFinalizing = true
        stopManualScrollCapture(); removeScrollCaptureKeyMonitor()
        let finishing = scrollCapturer; finishing?.onPreviewUpdated = nil; scrollCapturer = nil
        scrollCaptureControlWindow?.dismiss(); scrollCaptureControlWindow = nil
        scrollPreviewWindow?.dismiss(); scrollPreviewWindow = nil
        scrollCaptureHintWindow?.dismiss(); scrollCaptureHintWindow = nil
        hostSelectionView?.window?.ignoresMouseEvents = false; hostSelectionView?.scrollCaptureActive = false; hostSelectionView?.needsDisplay = true
        toolbars.forEach { $0.setScrollCaptureActive(false) }
        updateEditorInteractionState(); updateCaptureActionAvailability()
        guard let finishing else { finishScrollCapture(stitchedImage: nil); return }
        finishing.stopAndStitch { [weak self] in self?.finishScrollCapture(stitchedImage: $0) }
    }

    private func finishScrollCapture(stitchedImage: NSImage?) {
        guard isScrollCaptureFinalizing else { return }
        isScrollCaptureFinalizing = false
        guard let img = stitchedImage else {
            toolbars.forEach { $0.isHidden = false }; updateEditorInteractionState(); updateCaptureActionAvailability(); bringEditorToFront(); return
        }
        ClipboardManager.copyToClipboard(image: img)
        guard let host = hostSelectionView else {
            loadScrollCaptureImageIntoEditor(img); toolbars.forEach { $0.isHidden = false }; bringEditorToFront(); return
        }
        isCropping = true; activeTool = .none; canvasView?.activeTool = .none
        toolbars.forEach { $0.updateSelection(tool: .none); $0.isHidden = true }
        selectionChromeOverlay?.isHidden = true
        let cropView = ScrollCropView(frame: host.bounds, image: img)
        cropView.autoresizingMask = [.width, .height]; host.addSubview(cropView); scrollCropView = cropView
        let cw = ScrollCropControlWindow(onConfirm: { [weak self] in self?.confirmCrop() })
        cw.positionAtBottom(of: screen); scrollCropControlWindow = cw; cw.orderFrontRegardless()
        bringEditorToFront(); ToastWindow.show(message: L10n.cropLongScreenshotHint, on: screen)
    }

    private func confirmCrop() {
        let cropped = isCropping ? scrollCropView?.croppedImage() : nil
        isCropping = false; scrollCropView?.removeFromSuperview(); scrollCropView = nil
        scrollCropControlWindow?.dismiss(); scrollCropControlWindow = nil
        selectionChromeOverlay?.isHidden = false; toolbars.forEach { $0.isHidden = false }; bringEditorToFront()
        guard let cropped else { return }
        loadScrollCaptureImageIntoEditor(cropped)
        ClipboardManager.copyToClipboard(image: cropped)
        ToastWindow.show(message: L10n.wxLongShotCopied, on: screen)
    }

    private func loadScrollCaptureImageIntoEditor(_ image: NSImage) {
        resetInPlaceTranslation(dismissToast: isTranslatingInPlace)
        canvasView?.loadPreviewImage(image)
        hostSelectionView?.selectionSizeLabelOverride = Self.sizeLabelText(for: image.size)
        canvasContainerView?.canvasSizeDidChange(); updateCanvasScrollAvailability(); canvasScrollView?.scrollToTop()
        updateEditorInteractionState(); updateCaptureActionAvailability()
    }

    private static func sizeLabelText(for sz: NSSize) -> String? {
        sz.width > 0 && sz.height > 0 ? "\(Int(sz.width.rounded())) x \(Int(sz.height.rounded()))" : nil
    }

    // MARK: - Output Actions (Save / Translate / Share / OCR / Pin / Confirm)

    private func save() {
        canvasView?.commitActiveTextEditing()
        guard let finalImage = currentCompositeImage() else { return }
        let quality = Defaults.screenshotSaveQuality
        if Defaults.askSaveLocation {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]; panel.canCreateDirectories = true; panel.isExtensionHidden = false
            panel.directoryURL = Defaults.screenshotSaveDirectory
            panel.nameFieldStringValue = FilenameTemplate.imageFileName(for: finalImage, fileExtension: quality.fileExtension, consumeCounters: false)
            let finish: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
                guard let self else { return }
                if resp == .OK, let url = panel.url { self.finishSave(image: finalImage, destinationOverride: url) }
                else { self.bringEditorToFront() }
            }
            NSApp.activate(ignoringOtherApps: true)
            if let win = hostSelectionView?.window { panel.beginSheetModal(for: win, completionHandler: finish) }
            else { panel.begin(completionHandler: finish) }
            return
        }
        finishSave(image: finalImage, destinationOverride: nil)
    }

    private func finishSave(image finalImage: NSImage, destinationOverride: URL?) {
        let targetScreen = screen, focusReturn = onRequestFocusReturn, quality = Defaults.screenshotSaveQuality
        tearDown(); onComplete(nil)
        if quality.usesLossyCompression { ToastWindow.show(message: L10n.screenshotQualityCompressingSave, on: targetScreen, duration: 600) }
        ImageOutputEncoder.encodeAsync(image: finalImage, quality: quality) { result in
            if quality.usesLossyCompression { ToastWindow.dismiss() }
            var shouldReturnFocus = true
            switch result {
            case .failure: ToastWindow.show(message: L10n.screenshotCompressionFailed, on: targetScreen, duration: 3.0)
            case .success(let output):
                do {
                    let dest: URL
                    if let destinationOverride {
                        dest = destinationOverride
                        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    } else {
                        let name = FilenameTemplate.imageFileName(for: finalImage, fileExtension: output.fileExtension, imageSize: output.pixelSize)
                        dest = try SaveDestination.uniqueFile(in: Defaults.screenshotSaveDirectory, fileName: name)
                    }
                    try output.data.write(to: dest, options: .atomic)
                    ToastWindow.show(message: L10n.screenshotSaved(to: SaveDestination.displayPath(dest.deletingLastPathComponent())), on: targetScreen)
                    if Defaults.autoRevealSavedFiles { NSWorkspace.shared.activateFileViewerSelecting([dest]); shouldReturnFocus = false }
                } catch {
                    ToastWindow.show(message: L10n.screenshotSaveFailed(error.localizedDescription), on: targetScreen, duration: 3.5)
                }
            }
            if shouldReturnFocus { focusReturn?() }
        }
    }

    private func cancelSpeculativeOCRPrefetch() {
        prefetchDebounceWork?.cancel(); prefetchDebounceWork = nil
        prefetchedOCRTask?.cancel(); prefetchedOCRTask = nil
        prefetchedOCRRect = .null
    }

    /// Quietly runs OCR during the ~0.4-1.2s while the user moves the cursor from the selection box to the Translate button,
    /// eliminating OCR wait on click; cancelled & discarded immediately on teardown/resize for zero retained RAM.
    private func scheduleSpeculativeOCRPrefetch(delay: TimeInterval) {
        cancelSpeculativeOCRPrefetch()
        guard !isScrollCaptureBusy, !isCropping, !isTranslatingInPlace,
              canvasView?.hasVisibleTranslationOverlay != true else { return }
        let targetRect = captureRect
        let launch = { [weak self] in
            guard let self, self.captureRect == targetRect,
                  !self.isScrollCaptureBusy, !self.isCropping, !self.isTranslatingInPlace,
                  let baseImage = self.canvasView?.resolveBaseImageForEditing() else { return }
            self.prefetchedOCRRect = targetRect
            self.prefetchedOCRTask = Task {
                await OCRService.recognizeRawFragments(image: baseImage)
            }
        }
        if delay <= 0 {
            launch()
        } else {
            let work = DispatchWorkItem(block: launch)
            prefetchDebounceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func performTranslate() {
        guard !isScrollCaptureBusy, !isCropping, let canvasView else { return }
        canvasView.commitActiveTextEditing()
        if isTranslatingInPlace { resetInPlaceTranslation(dismissToast: true); return }
        if canvasView.isTranslationOverlayVisible {
            canvasView.isTranslationOverlayVisible = false; toolbars.forEach { $0.setTranslateActive(false) }; return
        }
        if !canvasView.translationOverlayItems.isEmpty {
            canvasView.isTranslationOverlayVisible = true; toolbars.forEach { $0.setTranslateActive(true) }; return
        }
        // Safety hang-guard ceiling (8s): normal clicks still finish in <1.3s via speculative OCR + 600ms hedge,
        // while 2-3s fallback recoveries (e.g. Google HTTP 429 -> Bing) are never killed prematurely with -1001.
        let deadline = DispatchTime.now() + .milliseconds(8000)
        guard let baseImage = canvasView.resolveBaseImageForEditing() else { ToastWindow.show(message: L10n.ocrNoText, on: screen); return }
        let pendingPrefetch = (prefetchedOCRRect == captureRect) ? prefetchedOCRTask : nil
        prefetchDebounceWork?.cancel(); prefetchDebounceWork = nil
        prefetchedOCRTask = nil; prefetchedOCRRect = .null
        isTranslatingInPlace = true; toolbars.forEach { $0.setTranslateActive(true) }
        let center = NSPoint(x: selectionRect.midX, y: selectionRect.midY)
        ToastWindow.show(message: L10n.wxTranslating, on: screen, centerAnchor: center, duration: 45)
        inPlaceTranslationTask?.cancel()
        inPlaceTranslationTask = Task { @MainActor [weak self] in
            do {
                let now = DispatchTime.now()
                guard now < deadline else { throw AsyncDeadline.TimedOut() }
                let remaining = Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000_000
                let items = try await AsyncDeadline.run(seconds: remaining) {
                    let precomputed: [RecognizedTextLine]?
                    if let pendingPrefetch {
                        precomputed = await withTaskCancellationHandler {
                            await pendingPrefetch.value
                        } onCancel: {
                            pendingPrefetch.cancel()
                        }
                    } else {
                        precomputed = nil
                    }
                    try Task.checkCancellation()
                    return try await OverlayTranslationService.translateOverlay(image: baseImage, precomputedFragments: precomputed)
                }
                guard let self, self.isTranslatingInPlace, !Task.isCancelled else { return }
                self.isTranslatingInPlace = false; self.inPlaceTranslationTask = nil; ToastWindow.dismiss()
                guard !items.isEmpty else {
                    self.toolbars.forEach { $0.setTranslateActive(false) }
                    ToastWindow.show(message: L10n.ocrNoText, on: self.screen, centerAnchor: center, duration: 1.8); return
                }
                self.canvasView?.translationOverlayItems = items
                self.canvasView?.isTranslationOverlayVisible = true
                self.toolbars.forEach { $0.setTranslateActive(true) }
            } catch {
                guard let self, self.isTranslatingInPlace, !Task.isCancelled else { return }
                self.isTranslatingInPlace = false; self.inPlaceTranslationTask = nil
                self.toolbars.forEach { $0.setTranslateActive(false) }; ToastWindow.dismiss()
                let reason = error is AsyncDeadline.TimedOut ? "网络响应超时，请重试" : error.localizedDescription
                ToastWindow.show(message: "\(L10n.ocrTranslateFailedPrefix)：\(reason)", on: self.screen, centerAnchor: center, duration: 2.5)
            }
        }
    }

    private func resetInPlaceTranslation(dismissToast: Bool) {
        cancelSpeculativeOCRPrefetch()
        inPlaceTranslationTask?.cancel(); inPlaceTranslationTask = nil
        if isTranslatingInPlace && dismissToast { ToastWindow.dismiss() }
        isTranslatingInPlace = false; canvasView?.clearTranslationOverlay()
        toolbars.forEach { $0.setTranslateActive(false) }
    }

    private static var sharePickerAnchor: NSWindow?
    private static var sharePickerDelegate: SharePickerDelegate?

    private func share() {
        canvasView?.commitActiveTextEditing()
        guard let finalImage = currentCompositeImage() else { return }
        let anchorRect = selectionRect
        tearDown(); onComplete(nil)
        let anchor = NSWindow(contentRect: NSRect(x: anchorRect.midX, y: anchorRect.midY, width: 2, height: 2),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false; anchor.backgroundColor = .clear; anchor.isOpaque = false
        anchor.hasShadow = false; anchor.level = .floating; anchor.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Self.sharePickerAnchor = anchor
        let picker = NSSharingServicePicker(items: [finalImage])
        let del = SharePickerDelegate { [weak anchor] in anchor?.close(); Self.sharePickerAnchor = nil; Self.sharePickerDelegate = nil }
        Self.sharePickerDelegate = del; picker.delegate = del
        if let v = anchor.contentView { picker.show(relativeTo: v.bounds, of: v, preferredEdge: .minY) }
    }

    private func showMoreMenu() {
        canvasView?.commitActiveTextEditing()
        let menu = NSMenu(); menu.autoenablesItems = false
        for item in ToolbarLayout.moreMenuItems {
            let entry = ClosureMenuItem(title: item.localizedTitle) { [weak self] in
                DispatchQueue.main.async { _ = self?.performToolbarItem(item, togglesSelectedTool: true) }
            }
            entry.image = ToolbarIcons.image(for: item) ?? item.iconImage(pointSize: 14)
            if item == .redo { entry.isEnabled = canvasView?.canRedo == true }
            menu.addItem(entry)
        }
        popUpToolbarMenu(menu, anchoredTo: .more)
    }

    private func performOCR() {
        canvasView?.commitActiveTextEditing()
        let base = canvasView?.resolveBaseImageForEditing().flatMap { canvasView?.imageRotation.render($0) } ?? currentCompositeImage()
        let anchor = selectionRect, s = screen
        tearDown(); onComplete(nil)
        if let base { TextRecognitionPanel.present(image: base, anchorRect: anchor, screen: s) }
    }

    private func pin() {
        canvasView?.commitActiveTextEditing()
        guard let img = currentCompositeImage() else { return }
        PinLauncher.pin(image: img, at: selectionRect.origin)
        tearDown(); onComplete(nil)
    }

    private func close() { tearDown(); onComplete(nil); onRequestFocusReturn?() }

    private func openSettings() {
        if hasEditsAtRisk {
            guard let until = settingsArmedUntil, until > Date() else {
                settingsArmedUntil = Date().addingTimeInterval(2.5)
                ToastWindow.show(message: L10n.wxConfirmDiscard, on: screen, duration: 2.0); return
            }
        }
        tearDown(); onComplete(nil); SettingsWindowController.shared.showAsSettings()
    }

    private func setShapeFillMode(_ mode: ShapeFillMode) {
        currentShapeFillMode = mode; canvasView?.currentShapeFillMode = mode; Defaults.lastShapeFillMode = mode
        canvasView?.mutateSelectedAnnotationAtomic { $0.withShapeFillMode(mode) }
    }
    private func setShapeStrokeStyle(_ style: ShapeStrokeStyle) {
        currentShapeStrokeStyle = style; canvasView?.currentShapeStrokeStyle = style; Defaults.lastShapeStrokeStyle = style
        canvasView?.mutateSelectedAnnotationAtomic { $0.withShapeStrokeStyle(style) }
    }
    private func setCurrentDrawingColor(_ color: NSColor) {
        currentColor = color; canvasView?.currentColor = color
        if let hex = Self.hex(from: color) { Defaults.lastEditorColorHex = hex }
    }
    private func setCurrentDrawingLineWidth(_ s: CGFloat) {
        currentLineWidth = s; canvasView?.currentLineWidth = s; Defaults.lastEditorLineWidth = Double(s)
    }
    private func setCurrentNumberSize(_ s: CGFloat) {
        let c = min(max(s, CGFloat(Defaults.numberSizeMin)), CGFloat(Defaults.numberSizeMax))
        currentNumberSize = c; canvasView?.currentNumberSize = c; Defaults.lastNumberSize = Double(c)
    }
    private func setCurrentMarkerColor(_ color: NSColor) {
        currentMarkerColor = color; canvasView?.currentMarkerColor = color
        if let hex = Self.hex(from: color) { Defaults.lastMarkerColorHex = hex }
    }
    private func setCurrentMarkerLineWidth(_ s: CGFloat) {
        let c = min(max(s, CGFloat(Defaults.editorLineWidthMin)), CGFloat(Defaults.markerLineWidthMax))
        currentMarkerLineWidth = c; canvasView?.currentMarkerLineWidth = c; Defaults.lastMarkerLineWidth = Double(c)
    }
    private func setArrowStyle(_ style: ArrowStyle) {
        currentArrowStyle = style; canvasView?.currentArrowStyle = style; Defaults.lastArrowStyle = style
        canvasView?.mutateSelectedAnnotationAtomic { ($0 as? ArrowAnnotation)?.withStyle(style) ?? $0 }
    }
    private static func hex(from color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) else { return nil }
        return String(format: "#%02X%02X%02X", Int(round(max(0, min(1, rgb.redComponent)) * 255)),
                      Int(round(max(0, min(1, rgb.greenComponent)) * 255)), Int(round(max(0, min(1, rgb.blueComponent)) * 255)))
    }

    private func showInsertImageMenu() {
        canvasView?.commitActiveTextEditing()
        let menu = NSMenu(); menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem(title: L10n.insertImageFromClipboard) { [weak self] in
            guard let self else { return }
            guard let img = ClipboardImageSource.currentImage() else {
                ToastWindow.show(message: L10n.insertImageNoClipboardImage, on: self.screen); self.bringEditorToFront(); return
            }
            self.selectTool(.none); _ = self.canvasView?.insertImage(img); self.bringEditorToFront()
        })
        menu.addItem(ClosureMenuItem(title: L10n.insertImageFromFile) { [weak self] in self?.insertImageFromFile() })
        popUpToolbarMenu(menu, anchoredTo: .insertImage)
    }

    private func insertImageFromFile() {
        canvasView?.commitActiveTextEditing()
        let panel = NSOpenPanel()
        panel.title = L10n.insertImageChooseFile; panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false; panel.allowedContentTypes = [.image]
        let done: (NSApplication.ModalResponse) -> Void = { [weak self, panel] resp in
            guard resp == .OK, let url = panel.url, let img = Self.loadImageForInsertion(from: url) else {
                self?.bringEditorToFront(); return
            }
            self?.selectTool(.none); _ = self?.canvasView?.insertImage(img); self?.bringEditorToFront()
        }
        if let win = hostSelectionView?.window { panel.beginSheetModal(for: win, completionHandler: done) }
        else { panel.begin(completionHandler: done) }
    }

    private func popUpToolbarMenu(_ menu: NSMenu, anchoredTo itemID: ToolbarItemID) {
        guard let host = hostSelectionView else { return }
        func frameInHost(_ id: ToolbarItemID) -> NSRect? {
            for tb in toolbars { if let f = tb.frame(for: id) { return tb.convert(f, to: host) } }
            return nil
        }
        let anchor = frameInHost(itemID) ?? frameInHost(.more) ?? NSRect(x: host.bounds.midX, y: host.bounds.midY, width: 1, height: 1)
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: anchor.maxY + 4), in: host)
        bringEditorToFront()
    }

    private static func loadImageForInsertion(from url: URL) -> NSImage? {
        if let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            let sz = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh); rep.size = sz
            let img = NSImage(size: sz); img.addRepresentation(rep); return img
        }
        return NSImage(contentsOf: url)
    }

    private static let defaultRecentEmojiChoices = ["⭐️", "❤️", "👍", "👎", "🚀", "😀", "😂", "😍", "🔥", "✅"]
    private static let emojiPickerChoices = [
        "😀", "😄", "😂", "🤣", "😍", "🤔", "😎", "🤯", "😱", "😤", "🥳", "🤡", "💩", "👻", "🤖", "👽", "😈",
        "🙈", "🙉", "🙊", "💪", "👏", "🙌", "🤝", "🫡", "⭐️", "❤️", "👍", "👎", "🚀", "✅", "❌", "⚠️", "❓",
        "🔥", "✨", "🎉", "💡", "📌", "🚩", "☝️",
    ]
    private static func recentEmojiChoices(from stored: [String]) -> [String] {
        var out: [String] = []
        for e in stored + defaultRecentEmojiChoices where !e.isEmpty && !out.contains(e) {
            out.append(e); if out.count == 10 { break }
        }
        return out
    }

    // MARK: - Keyboard Routing

    func confirmFromKeyboard() {
        guard !isScrollCaptureFinalizing else { return }
        if isScrollCapturing { stopScrollCapture(); return }
        if isCropping { confirmCrop(); return }
        confirm()
    }
    @discardableResult func pinFromKeyboard() -> Bool {
        guard !isScrollCaptureBusy, !isCropping else { return false }
        pin(); return true
    }
    func saveFromKeyboard() {
        guard !isScrollCaptureFinalizing else { return }
        if isScrollCapturing { stopScrollCapture(); return }
        if isCropping { confirmCrop(); return }
        save()
    }

    func handleCanvasConfirmDoubleClick(_ event: NSEvent) -> Bool {
        guard let canvasView, let host = hostSelectionView else { return false }
        guard !isScrollCaptureBusy, !isCropping, host.selectionLocked, host.selectionInteractionEnabled, event.window === host.window else {
            canvasView.discardPotentialConfirmDoubleClick(); return false
        }
        let cp = canvasView.convert(event.locationInWindow, from: nil)
        guard canvasView.visibleRect.contains(cp) else { canvasView.discardPotentialConfirmDoubleClick(); return false }
        if event.clickCount >= 2 { return canvasView.handlePotentialConfirmDoubleClick(clickCount: event.clickCount, at: cp) }
        guard event.clickCount == 1 else { canvasView.discardPotentialConfirmDoubleClick(); return false }
        let hit = host.hitTest(host.convert(event.locationInWindow, from: nil))
        guard hit === host || hit === canvasView || hit?.isDescendant(of: canvasView) == true else {
            canvasView.discardPotentialConfirmDoubleClick(); return false
        }
        return canvasView.handlePotentialConfirmDoubleClick(clickCount: 1, at: cp)
    }

    func confirmCropFromKeyboard(for event: NSEvent) -> Bool {
        guard isCropping, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              Int(event.keyCode) == kVK_Return || Int(event.keyCode) == kVK_ANSI_KeypadEnter else { return false }
        confirmCrop(); return true
    }
    func undoFromKeyboard(for event: NSEvent) -> Bool { (!isScrollCaptureBusy && !isCropping) ? (canvasView?.undoFromKeyboard(for: event) ?? false) : false }
    func redoFromKeyboard(for event: NSEvent) -> Bool { (!isScrollCaptureBusy && !isCropping) ? (canvasView?.redoFromKeyboard(for: event) ?? false) : false }
    func handleAnnotationClipboardShortcutFromKeyboard(for event: NSEvent) -> Bool { (!isScrollCaptureBusy && !isCropping) ? (canvasView?.handleAnnotationClipboardShortcutFromKeyboard(for: event) ?? false) : false }
    func nudgeSelectedAnnotationFromKeyboard(for event: NSEvent) -> Bool { (!isScrollCaptureBusy && !isCropping) ? (canvasView?.nudgeSelectedAnnotationFromKeyboard(for: event) ?? false) : false }
    func deleteSelectedAnnotationFromKeyboard(for event: NSEvent) -> Bool { (!isScrollCaptureBusy && !isCropping) ? (canvasView?.deleteSelectedAnnotationFromKeyboard(for: event) ?? false) : false }

    func handleEditorShortcutFromKeyboard(for event: NSEvent) -> Bool {
        guard !isScrollCaptureBusy, !isCropping, let action = EditorShortcutRegistry.action(matching: event) else { return false }
        switch action {
        case .select: selectTool(.none); return true
        case .shapeFill:
            guard activeTool == .rectangle || activeTool == .ellipse else { return false }
            let next: ShapeFillMode = currentShapeFillMode == .none ? .opaque : (currentShapeFillMode == .opaque ? .translucent : .none)
            setShapeFillMode(next); showSubToolbar(for: activeTool); return true
        case .toolbar(let item): return performToolbarItem(item, togglesSelectedTool: false)
        }
    }

    private func confirm() {
        canvasView?.commitActiveTextEditing()
        let img = currentCompositeImage()
        tearDown(); onComplete(img); onRequestFocusReturn?()
    }

    func tearDown() {
        resetInPlaceTranslation(dismissToast: true)
        isScrollCapturing = false; isScrollCaptureFinalizing = false
        stopManualScrollCapture(); removeScrollCaptureKeyMonitor(); scrollCapturer = nil; isCropping = false
        scrollCropView?.removeFromSuperview(); scrollCropView = nil
        scrollCropControlWindow?.dismiss(); scrollCropControlWindow = nil
        scrollCaptureControlWindow?.dismiss(); scrollCaptureControlWindow = nil
        scrollPreviewWindow?.dismiss(); scrollPreviewWindow = nil
        scrollCaptureHintWindow?.dismiss(); scrollCaptureHintWindow = nil
        hostSelectionView?.window?.ignoresMouseEvents = false
        canvasScrollView?.removeFromSuperview(); canvasScrollView = nil
        canvasContainerView = nil
        canvasView?.discardPotentialConfirmDoubleClick()
        canvasView?.preSnapshot = nil; canvasView?.overrideBaseImage = nil; canvasView?.windowBaseImage = nil
        canvasView?.clearTranslationOverlay(); canvasView = nil
        preSnapshot = nil; overrideBaseImage = nil; croppedOverrideBaseImage = nil; windowBaseImage = nil
        selectionChromeOverlay?.removeFromSuperview(); selectionChromeOverlay = nil
        hostSelectionView?.annotationToolActive = false; hostSelectionView?.selectionInteractionEnabled = true; hostSelectionView?.scrollCaptureActive = false
        toolbars.forEach { $0.isHidden = false; $0.removeFromSuperview() }
        toolbarView = nil; dismissEmojiPopover()
        subToolbarView?.removeFromSuperview(); subToolbarView = nil
    }

    private func bringEditorToFront() {
        guard let win = hostSelectionView?.window else { return }
        win.collectionBehavior = keepsHostWindowAcrossSpaces ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
        NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder((activeTool == .none && canvasView?.hasPreviewImage != true) ? hostSelectionView : canvasView)
    }

    private func currentCompositeImage() -> NSImage? {
        let hasPreview = canvasView?.hasPreviewImage == true
        var base: NSImage?
        if hasPreview { base = nil }
        else if let img = effectiveOverrideBaseImage { base = img }
        else if isWindowCapture, let wb = windowBaseImage { base = wb }
        else if let snap = preSnapshot { base = ScreenCapturer.crop(from: snap, captureRect: captureRect, screen: screen) }
        else { base = ScreenCapturer.capture(rect: captureRect, screen: screen) }

        if !hasPreview, isWindowCapture, let b = base { base = windowBaseImage ?? WindowEffects.roundedCorners(b) }
        let clip = (isWindowCapture && !hasPreview) ? base : nil
        guard let composite = canvasView?.compositeImage(fallbackBaseImage: base, annotationClipMask: clip) else { return nil }
        guard isWindowCapture, !hasPreview else { return composite }
        let rounded = windowBaseImage == nil ? WindowEffects.roundedCorners(composite) : composite
        return Defaults.windowShadowEnabled ? WindowEffects.withShadow(rounded, size: CGFloat(Defaults.windowShadowSize)) : rounded
    }

    private func updateCanvasScrollAvailability() {
        guard let sv = canvasScrollView, let dv = sv.documentView else { return }
        sv.hasHorizontalScroller = false; sv.hasVerticalScroller = dv.frame.height > sv.contentView.bounds.height + 0.5
    }
    private func resetCanvasScrollPosition() {
        guard let sv = canvasScrollView else { return }
        updateCanvasScrollAvailability()
        if let dv = sv.documentView, dv.frame.height > sv.contentView.bounds.height + 0.5 { sv.scrollToTop() }
        else { sv.contentView.setBoundsOrigin(.zero); sv.reflectScrolledClipView(sv.contentView) }
    }
    private func updateCanvasFrame() {
        guard let canvasView, let canvasScrollView else { return }
        canvasScrollView.frame = selectionViewRect; resetCanvasScrollPosition()
        canvasContainerView?.needsDisplay = true; canvasView.needsDisplay = true
    }

    private func updateEditorInteractionState() {
        let hasPreview = canvasView?.hasPreviewImage == true, isBlocked = isScrollCaptureBusy || isCropping
        hostSelectionView?.annotationToolActive = !isBlocked
        hostSelectionView?.selectionInteractionEnabled = !(isBlocked || hasPreview)
        canvasScrollView?.isInteractionEnabled = (activeTool != .none) || hasPreview || overrideBaseImage != nil
        let vis = shouldShowSelectionChrome
        selectionChromeOverlay?.isHidden = !vis; selectionChromeOverlay?.update(rect: selectionViewRect, active: vis)
        hostSelectionView?.needsDisplay = true
    }

    private func toolbarRect(in bounds: NSRect, size: NSSize) -> NSRect {
        let r = EditorToolbarPlacement.primaryToolbarRect(referenceRect: selectionViewRect, in: bounds, size: size, topSafeInset: screen.safeAreaInsets.top)
        return NSRect(x: floor(r.origin.x), y: floor(r.origin.y), width: ceil(r.width), height: ceil(r.height))
    }
    private func subToolbarRect(width: CGFloat, height: CGFloat, toolbarFrame: NSRect, in bounds: NSRect) -> NSRect {
        let m: CGFloat = 8
        let x = floor(max(m, min(bounds.maxX - width - m, toolbarFrame.midX - width / 2)))
        var y = toolbarFrame.minY - height - 4
        if y < m { y = min(toolbarFrame.maxY + 4, bounds.maxY - height - m) }
        return NSRect(x: x, y: floor(max(m, min(bounds.maxY - height - m, y))), width: ceil(width), height: ceil(height))
    }
    private func styleFloatingHUD(_ view: NSView) {
        view.wantsLayer = true
        let s = screen.backingScaleFactor
        view.layer?.contentsScale = s; view.subviews.forEach { $0.layer?.contentsScale = s }
        view.layer?.shadowColor = NSColor.black.cgColor; view.layer?.shadowOpacity = 0.22
        view.layer?.shadowRadius = 10; view.layer?.shadowOffset = CGSize(width: 0, height: -2)
    }
}

let accentGreen = NSColor(red: 0, green: 212.0 / 255.0, blue: 106.0 / 255.0, alpha: 1.0)

private final class SharePickerDelegate: NSObject, NSSharingServicePickerDelegate {
    private let onFinish: () -> Void
    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        DispatchQueue.main.async { [onFinish] in onFinish() }
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, keyEquivalent: String = "", handler: @escaping () -> Void) {
        self.handler = handler; super.init(title: title, action: nil, keyEquivalent: keyEquivalent)
        target = self; action = #selector(run)
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

final class EditorScrollView: NSScrollView {
    weak var editorCanvasView: EditCanvasView?
    var isInteractionEnabled = false

    override init(frame: NSRect) {
        super.init(frame: frame); horizontalScrollElasticity = .none; verticalScrollElasticity = .none
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        guard let c = editorCanvasView, c.hasPreviewImage || c.overrideBaseImage != nil,
              let dv = documentView, dv.frame.height > contentView.bounds.height + 0.5 else { return }
        super.scrollWheel(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if isInteractionEnabled { return hit }
        guard let c = editorCanvasView, let hit else { return nil }
        return (hit === c || hit.isDescendant(of: c)) ? hit : nil
    }

    func scrollToTop() {
        guard let dv = documentView else { return }
        contentView.scroll(to: NSPoint(x: 0, y: max(0, dv.frame.height - contentView.bounds.height)))
        reflectScrolledClipView(contentView)
    }
}
