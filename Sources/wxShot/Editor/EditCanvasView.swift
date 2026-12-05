import AppKit

enum EditTool {
    case none, pen, marker, spotlight, mosaic, eraser, magnifier
    case rectangle, ellipse, arrow, line, numbered, text, emoji, scrollCapture
}

final class EditCanvasView: NSView {
    private static let fallbackShapePreviewSeed: UInt64 = 0xC0DEC0DEC0DEC0DE

    var captureRect: CGRect?
    var captureScreen: NSScreen?
    var preSnapshot: CGImage?
    weak var hostSelectionView: SelectionView?
    var overrideBaseImage: NSImage?
    var windowBaseImage: NSImage?
    var activeTool: EditTool = .none {
        didSet {
            if oldValue == .text, activeTool != .text { activeTextField?.commit() }
            if oldValue == .eraser, activeTool != .eraser {
                if eraserSelection?.didDelete != true { discardPendingUndo() }
                eraserSelection = nil
            }
            if activeTool == .eraser { selectedIndex = nil }
            if activeTool != .emoji { emojiPreviewPoint = nil }
            if activeTool != .marker { updateMarkerPreview(at: nil) }
            if activeTool != .rectangle && activeTool != .ellipse { shapeRoughSeed = nil }
            refreshCursorAtCurrentLocation()
        }
    }
    private(set) var previewImage: NSImage?
    private(set) var imageRotation: ImageRotation = .none
    private(set) var presentationScale: CGFloat = 1
    var onImageRotationChanged: (() -> Void)?

    var translationOverlayItems: [TranslatedOverlayItem] = [] {
        didSet { if oldValue != translationOverlayItems { needsDisplay = true } }
    }
    var isTranslationOverlayVisible = false {
        didSet { if oldValue != isTranslationOverlayVisible { needsDisplay = true } }
    }
    var hasVisibleTranslationOverlay: Bool { isTranslationOverlayVisible && !translationOverlayItems.isEmpty }

    func clearTranslationOverlay() {
        translationOverlayItems = []
        isTranslationOverlayVisible = false
    }

    var orientedDisplaySize: NSSize {
        imageRotation.orientedSize(NSSize(width: bounds.width * presentationScale, height: bounds.height * presentationScale))
    }

    func setPresentationScale(_ scale: CGFloat) {
        let logical = bounds.size
        presentationScale = scale
        frameRotation = 0
        setFrameSize(NSSize(width: logical.width * scale, height: logical.height * scale))
        setBoundsSize(logical)
        frameRotation = imageRotation.degrees
    }

    func rotateImage(clockwise: Bool) {
        commitActiveTextEditing()
        cancelInFlightInteraction()
        discardPotentialConfirmDoubleClick()
        clearTranslationOverlay()
        recordUndo()
        imageRotation = imageRotation.turned(clockwise: clockwise)
        onImageRotationChanged?()
        needsDisplay = true
        refreshCursorAtCurrentLocation()
    }

    var externalBaseImage: NSImage?
    var drawsTransparencyBackdrop = true { didSet { if oldValue != drawsTransparencyBackdrop { needsDisplay = true } } }

    var currentColor: NSColor = EditorStyleDefaults.primaryColor { didSet { activeTextField?.annotationColor = currentColor } }
    var currentTextStroke: Bool = Defaults.lastTextStroke { didSet { activeTextField?.hasStroke = currentTextStroke } }
    var currentTextCallout: Bool = Defaults.lastTextCallout { didSet { activeTextField?.hasCallout = currentTextCallout } }
    var currentShapeFillMode: ShapeFillMode = Defaults.lastShapeFillMode
    var currentShapeStrokeStyle: ShapeStrokeStyle = Defaults.lastShapeStrokeStyle
    var currentLineWidth: CGFloat = EditorStyleDefaults.standardLineWidth
    var currentNumberSize: CGFloat = EditorStyleDefaults.numberSize
    var currentArrowStyle: ArrowStyle = Defaults.lastArrowStyle
    var currentMarkerLineWidth: CGFloat = EditorStyleDefaults.markerLineWidth {
        didSet {
            guard currentMarkerLineWidth != oldValue else { return }
            invalidateMarkerPreview(at: markerPreviewPoint, forLineWidth: oldValue)
            invalidateMarkerPreview(at: markerPreviewPoint, forLineWidth: currentMarkerLineWidth)
        }
    }
    var currentMarkerColor: NSColor = EditorStyleDefaults.markerColor
    var currentMosaicBlockSize: CGFloat = CGFloat(Defaults.mosaicBlockSize)
    var currentMosaicStyle: MosaicStyle = Defaults.mosaicStyle
    var currentMosaicBlurRadius: CGFloat = CGFloat(Defaults.mosaicBlurRadius)
    var currentFontSize: CGFloat = CGFloat(Defaults.lastTextFontSize) {
        didSet {
            guard let field = activeTextField else { return }
            field.font = TextAnnotation.font(named: currentFontName, size: currentFontSize)
            field.sizeToFitText()
        }
    }
    var currentFontName: String? = Defaults.textFontName {
        didSet {
            guard currentFontName != oldValue, let field = activeTextField else { return }
            field.annotationFontName = currentFontName
            field.font = TextAnnotation.font(named: currentFontName, size: currentFontSize)
            field.sizeToFitText()
        }
    }
    var currentEmoji: String? { didSet { if activeTool == .emoji { needsDisplay = true } } }

    private(set) var annotations: [Annotation] = []
    private var currentPenPoints: [NSPoint]?
    private var currentMarkerPoints: [NSPoint]?
    private var shapeStart: NSPoint?
    private var shapeCurrent: NSPoint?
    private var shapeRoughSeed: UInt64?
    private var magnifierBaseImage: NSImage?
    private var numberCounter: Int = 1
    private var activeTextField: EditableTextField?
    private var editingOriginalAnnotation: TextAnnotation?
    private var editingOriginalIndex: Int?
    private var dragState: DragState?
    private var pendingNumberCreate: PendingNumberCreate?
    private var pendingTextCreate: PendingTextCreate?
    private var emojiPreviewPoint: NSPoint?
    private var markerPreviewPoint: NSPoint?
    private var hoveredAnnotationIndex: Int?
    private var eraserSelection: EraserSelection?
    private let dragThreshold: CGFloat = 4
    private var selectedIndexes: Set<Int> = []
    private var primarySelectedIndex: Int?
    private var selectedIndex: Int? {
        get { primarySelectedIndex }
        set { setSelectedIndexes(newValue.map { [$0] } ?? [], primary: newValue) }
    }
    private var hasSelection: Bool { !selectedIndexes.isEmpty }
    private var validSelectedIndexes: [Int] { selectedIndexes.filter { annotations.indices.contains($0) }.sorted() }

    var onAnnotationSelected: ((Annotation?) -> Void)?
    var onMultiSelectionChanged: ((Bool) -> Void)?
    var onHistoryStateChanged: ((Bool, Bool) -> Void)?
    var onEmojiStamped: (() -> Void)?

    private func notifySelectionChanged() {
        guard let cb = onAnnotationSelected else { return }
        cb((selectedIndexes.count == 1 ? selectedIndex.flatMap { $0 < annotations.count ? annotations[$0] : nil } : nil))
    }

    private func setSelectedIndexes(_ indexes: Set<Int>, primary: Int? = nil) {
        let wasMulti = selectedIndexes.count > 1
        let valid = Set(indexes.filter { annotations.indices.contains($0) })
        let resolved: Int? = (primary.flatMap { valid.contains($0) ? $0 : nil })
            ?? (primarySelectedIndex.flatMap { valid.contains($0) ? $0 : nil })
            ?? valid.max()
        let changed = valid != selectedIndexes || resolved != primarySelectedIndex
        selectedIndexes = valid
        primarySelectedIndex = resolved
        if changed {
            needsDisplay = true
            let isMulti = valid.count > 1
            if wasMulti != isMulti { onMultiSelectionChanged?(isMulti) }
            notifySelectionChanged()
        }
    }

    private func toggleSelection(of index: Int) {
        var next = selectedIndexes
        if next.remove(index) != nil { setSelectedIndexes(next) }
        else { next.insert(index); setSelectedIndexes(next, primary: index) }
    }

    var selectedAnnotation: Annotation? {
        guard selectedIndexes.count == 1, let idx = selectedIndex, idx < annotations.count else { return nil }
        return annotations[idx]
    }

    @discardableResult
    func clearMultiSelection() -> Bool {
        guard selectedIndexes.count > 1 else { return false }
        selectedIndex = nil
        return true
    }

    private var handleDragState: HandleDragState?
    private struct DragState { let index: Int; let startMouse: NSPoint; let originals: [Int: Annotation]; var didDrag: Bool }
    private struct PendingTextCreate { let start: NSPoint; var current: NSPoint; let wasEditing: Bool }
    private struct PendingNumberCreate { let start: NSPoint; var current: NSPoint }
    private struct EraserSelection { let start: NSPoint; var current: NSPoint; var didDelete: Bool }

    enum ResizeAnchor: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
        var movesMinX: Bool { self == .topLeft || self == .left || self == .bottomLeft }
        var movesMaxX: Bool { self == .topRight || self == .right || self == .bottomRight }
        var movesMinY: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
        var movesMaxY: Bool { self == .topLeft || self == .top || self == .topRight }
        func point(in r: NSRect) -> NSPoint {
            NSPoint(x: movesMinX ? r.minX : (movesMaxX ? r.maxX : r.midX),
                    y: movesMinY ? r.minY : (movesMaxY ? r.maxY : r.midY))
        }
    }

    private enum ResizeConstraint { case none, preserveAspectRatio, square }
    private struct HandleDragState {
        enum Kind: Equatable { case rotate, curve, tip, textCalloutTip, secondTextCalloutTip, magnifierSource, arrowStart, arrowEnd, resize(ResizeAnchor) }
        let kind: Kind; let index: Int; let original: Annotation
        let startMouse: NSPoint; let startAngle: CGFloat; let startRotation: CGFloat
    }

    private static let rotateHandleSize: CGFloat = 22
    private static let rotateHandleOffset: CGFloat = 22
    private static let curveHandleSize: CGFloat = 14
    private static let tipHandleSize: CGFloat = 14
    private static let textCalloutHandleSize: CGFloat = 13
    private static let magnifierSourceHandleSize: CGFloat = 14
    private static let endpointHandleSize: CGFloat = 12
    private static let resizeHandleSize: CGFloat = 10
    private static let actionButtonSize: CGFloat = 22
    private static let numberStepButtonSize: CGFloat = 20
    private static let selectionBoxPad: CGFloat = 6
    private static let hoverBoxPad: CGFloat = 5
    private static let hoverColor = NSColor(calibratedRed: 0.0, green: 0.56, blue: 1.0, alpha: 1.0)
    private static let selectionOutlineColor = NSColor(calibratedWhite: 0.36, alpha: 0.9)

    private var trackingArea: NSTrackingArea?
    var hasPreviewImage: Bool { previewImage != nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if activeTool != .none || hasPreviewImage { return super.hitTest(point) }
        let local = convert(point, from: superview)
        if hitTestAnnotation(at: local) != nil || hitTestSelectionHandle(at: local) != nil || hitTestSelectionAction(at: local) != nil {
            return super.hitTest(point)
        }
        return (hasSelection || activeTextField != nil) && bounds.contains(local) ? super.hitTest(point) : nil
    }

    private func annotationForBodyDrag(_ annotation: Annotation, by delta: NSPoint) -> Annotation {
        if let m = annotation as? MagnifierAnnotation { return m.translatedPreservingSourceFocus(by: delta) }
        if let t = annotation as? TextAnnotation { return t.translatedBodyPreservingCalloutTip(by: delta) }
        if let m = annotation as? MosaicAnnotation { return translatedMosaic(m, by: delta) }
        return annotation.translated(by: delta)
    }

    private func translatedMosaic(_ mosaic: MosaicAnnotation, by delta: NSPoint) -> Annotation {
        let newRect = mosaic.rect.offsetBy(dx: delta.x, dy: delta.y)
        guard let base = resolveBaseImageForEditing(),
              let r = MosaicTool.createMosaicRegion(rect: newRect, imageSize: bounds.size, baseImage: base,
                                                    blockSize: mosaic.blockSize, style: mosaic.style, blurRadius: mosaic.blurRadius)
        else { return mosaic.translated(by: delta) }
        return MosaicAnnotation(rect: r.rect, pixelatedImage: r.pixelatedImage, blockSize: mosaic.blockSize,
                                style: mosaic.style, blurRadius: mosaic.blurRadius)
    }

    private func reEditTextAnnotation(at index: Int, annotation: TextAnnotation) {
        selectedIndex = nil
        DispatchQueue.main.async { [weak self] in
            self?.beginTextEditing(
                bottomLeft: annotation.origin, fontSize: annotation.fontSize, fontName: annotation.fontName,
                color: annotation.color, hasStroke: annotation.hasStroke, hasCallout: annotation.hasCallout,
                calloutTip: annotation.calloutTip, secondCalloutTip: annotation.secondCalloutTip,
                initialText: annotation.text, rotation: annotation.rotation, replacingIndex: index
            )
        }
    }

    // MARK: - Undo / Redo

    struct RestorableState {
        fileprivate let annotations: [Annotation]
        fileprivate let numberCounter: Int
        fileprivate let selectedIndexes: Set<Int>
        fileprivate let primarySelectedIndex: Int?
        fileprivate let undoStack: [EditorSnapshot]
        fileprivate let redoStack: [EditorSnapshot]
        fileprivate let previewImage: NSImage?
        fileprivate let imageRotation: ImageRotation
        fileprivate let canvasSize: NSSize
        fileprivate let presentationScale: CGFloat
        fileprivate let translationOverlayItems: [TranslatedOverlayItem]
        fileprivate let isTranslationOverlayVisible: Bool
    }

    fileprivate struct EditorSnapshot {
        let annotations: [Annotation]
        let numberCounter: Int
        let imageRotation: ImageRotation
    }

    private var undoStack: [EditorSnapshot] = []
    private var redoStack: [EditorSnapshot] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    private var confirmDoubleClickBaseline: RestorableState?
    private var pendingSnapshot: EditorSnapshot?
    private static var annotationPasteboard: [Annotation] = []
    private static let defaultPasteOffset = NSPoint(x: 12, y: -12)

    private func currentSnapshot() -> EditorSnapshot {
        EditorSnapshot(annotations: annotations, numberCounter: numberCounter, imageRotation: imageRotation)
    }

    func restorableState() -> RestorableState {
        activeTextField?.commit()
        return RestorableState(
            annotations: annotations, numberCounter: numberCounter, selectedIndexes: selectedIndexes,
            primarySelectedIndex: primarySelectedIndex, undoStack: undoStack, redoStack: redoStack,
            previewImage: previewImage, imageRotation: imageRotation, canvasSize: bounds.size,
            presentationScale: presentationScale, translationOverlayItems: translationOverlayItems,
            isTranslationOverlayVisible: isTranslationOverlayVisible
        )
    }

    func restoreState(_ state: RestorableState) {
        cancelInFlightInteraction()
        previewImage = state.previewImage
        frameRotation = 0
        presentationScale = 1
        setFrameSize(state.canvasSize)
        setBoundsSize(state.canvasSize)
        imageRotation = state.imageRotation
        setPresentationScale(state.presentationScale)
        annotations = state.annotations
        numberCounter = state.numberCounter
        undoStack = state.undoStack
        redoStack = state.redoStack
        translationOverlayItems = state.translationOverlayItems
        isTranslationOverlayVisible = state.isTranslationOverlayVisible
        setSelectedIndexes(state.selectedIndexes, primary: state.primarySelectedIndex)
        needsDisplay = true
        notifyHistoryStateChanged()
        refreshCursorAtCurrentLocation()
    }

    func handlePotentialConfirmDoubleClick(clickCount: Int, at point: NSPoint) -> Bool {
        if clickCount == 1 {
            confirmDoubleClickBaseline = nil
            guard activeTextField == nil, hitTestSelectionHandle(at: point) == nil, hitTestSelectionAction(at: point) == nil else { return false }
            if let idx = hitTestAnnotation(at: point), annotations[idx] is TextAnnotation { return false }
            confirmDoubleClickBaseline = restorableState()
            return false
        }
        guard clickCount >= 2, let baseline = confirmDoubleClickBaseline else { return false }
        confirmDoubleClickBaseline = nil
        restoreState(baseline)
        return true
    }

    func discardPotentialConfirmDoubleClick() { confirmDoubleClickBaseline = nil }

    private func apply(_ snapshot: EditorSnapshot) {
        let rotChanged = imageRotation != snapshot.imageRotation
        annotations = snapshot.annotations
        numberCounter = snapshot.numberCounter
        imageRotation = snapshot.imageRotation
        setSelectedIndexes(selectedIndexes, primary: primarySelectedIndex)
        if rotChanged { onImageRotationChanged?() }
    }

    private func recordUndo() {
        undoStack.append(currentSnapshot())
        redoStack.removeAll()
        notifyHistoryStateChanged()
    }
    private func captureUndoForPending() { pendingSnapshot = currentSnapshot() }
    private func commitPendingUndo() {
        guard let snap = pendingSnapshot else { return }
        pendingSnapshot = nil
        undoStack.append(snap)
        redoStack.removeAll()
        notifyHistoryStateChanged()
    }
    private func discardPendingUndo() { pendingSnapshot = nil }
    private func notifyHistoryStateChanged() { onHistoryStateChanged?(canUndo, canRedo) }

    @discardableResult
    func undo() -> Bool {
        guard let prev = undoStack.popLast() else { return false }
        redoStack.append(currentSnapshot())
        apply(prev)
        needsDisplay = true
        notifyHistoryStateChanged()
        refreshCursorAtCurrentLocation()
        return true
    }

    @discardableResult
    func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(currentSnapshot())
        apply(next)
        needsDisplay = true
        notifyHistoryStateChanged()
        refreshCursorAtCurrentLocation()
        return true
    }

    @discardableResult
    func deleteSelectedAnnotation() -> Bool {
        let indexes = validSelectedIndexes
        guard activeTextField == nil, !indexes.isEmpty else { return false }
        recordUndo()
        for idx in indexes.reversed() { annotations.remove(at: idx) }
        resetNumberCounterIfNumberAnnotationsAreGone()
        selectedIndex = nil
        needsDisplay = true
        refreshCursorAtCurrentLocation()
        return true
    }

    func deleteSelectedAnnotationFromKeyboard(for event: NSEvent) -> Bool {
        Self.isSelectionDeleteKey(event) ? deleteSelectedAnnotation() : false
    }

    func nudgeSelectedAnnotationFromKeyboard(for event: NSEvent) -> Bool {
        let indexes = validSelectedIndexes
        guard activeTextField == nil, let d = Self.selectionNudgeDelta(for: event), !indexes.isEmpty else { return false }
        let delta = imageRotation.documentDelta(fromDisplay: d)
        recordUndo()
        for idx in indexes {
            annotations[idx] = (annotations[idx] as? MosaicAnnotation).map { translatedMosaic($0, by: delta) }
                ?? annotations[idx].translated(by: delta)
        }
        needsDisplay = true
        refreshCursorAtCurrentLocation()
        return true
    }

    func undoFromKeyboard(for event: NSEvent) -> Bool { Self.isUndoKey(event) ? undo() : false }
    func redoFromKeyboard(for event: NSEvent) -> Bool { Self.isRedoKey(event) ? redo() : false }

    func handleAnnotationClipboardShortcutFromKeyboard(for event: NSEvent) -> Bool {
        switch Self.commandShortcutCharacter(for: event) {
        case "x": return cutSelectedAnnotation()
        case "c": return copySelectedAnnotation()
        case "v": return pasteCopiedAnnotation()
        case "a": return selectAllAnnotations()
        default: return false
        }
    }

    @discardableResult
    func copySelectedAnnotation() -> Bool {
        let indexes = validSelectedIndexes
        guard activeTextField == nil, indexes.count == 1 else { return false }
        Self.annotationPasteboard = indexes.map { annotations[$0] }
        return true
    }

    @discardableResult
    func cutSelectedAnnotation() -> Bool { copySelectedAnnotation() && deleteSelectedAnnotation() }

    @discardableResult
    func pasteCopiedAnnotation() -> Bool {
        let sources = Self.annotationPasteboard
        guard activeTextField == nil, sources.count == 1 else { return false }
        let offset = pasteOffset(forPasting: sources)
        let pasted = sources.map { ($0 as? MosaicAnnotation).map { translatedMosaic($0, by: offset) } ?? $0.translated(by: offset) }
        let firstIdx = annotations.count
        recordUndo()
        annotations.append(contentsOf: pasted)
        pasted.forEach(syncNumberCounterAfterAdding)
        setSelectedIndexes(Set(firstIdx..<annotations.count), primary: annotations.indices.last)
        needsDisplay = true
        refreshCursorAtCurrentLocation()
        return true
    }

    @discardableResult
    func selectAllAnnotations() -> Bool {
        guard activeTextField == nil, !annotations.isEmpty else { return false }
        setSelectedIndexes(Set(annotations.indices), primary: annotations.indices.last)
        refreshCursorAtCurrentLocation()
        return true
    }

    @discardableResult
    func insertEmoji(_ emoji: String) -> Bool {
        activeTextField?.commit()
        recordUndo()
        annotations.append(EmojiAnnotation(emoji: emoji, rect: emojiRect(centeredAt: insertionCenter())))
        selectedIndex = annotations.indices.last
        needsDisplay = true
        refreshCursorAtCurrentLocation()
        return true
    }

    @discardableResult
    private func stampCurrentEmoji(at point: NSPoint) -> Bool {
        guard let currentEmoji else { return false }
        activeTextField?.commit()
        recordUndo()
        annotations.append(EmojiAnnotation(emoji: currentEmoji, rect: emojiRect(centeredAt: point)))
        selectedIndex = annotations.indices.last
        emojiPreviewPoint = point
        needsDisplay = true
        refreshCursorAtCurrentLocation()
        return true
    }

    @discardableResult
    func insertImage(_ image: NSImage) -> Bool {
        activeTextField?.commit()
        let imgSize = image.size
        guard imgSize.width > 0, imgSize.height > 0 else { return false }
        let maxW = min(max(24, bounds.width - 16), 360), maxH = min(max(24, bounds.height - 16), 360)
        let scale = min(1, maxW / imgSize.width, maxH / imgSize.height)
        let size = NSSize(width: imgSize.width * scale, height: imgSize.height * scale)
        let c = insertionCenter()
        let rect = clampedInsertionRect(NSRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height))
        recordUndo()
        annotations.append(ImageAnnotation(image: image, rect: rect))
        selectedIndex = annotations.indices.last
        needsDisplay = true
        refreshCursorAtCurrentLocation()
        return true
    }

    static let defaultEmojiSide: CGFloat = 32

    private func emojiRect(centeredAt p: NSPoint) -> NSRect {
        let s = Self.defaultEmojiSide
        return clampedInsertionRect(NSRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s))
    }

    private func insertionCenter() -> NSPoint {
        if let p = currentMousePointInCanvas(), bounds.contains(p) { return p }
        return NSPoint(x: bounds.midX, y: bounds.midY)
    }

    private func clampedInsertionRect(_ rect: NSRect) -> NSRect {
        var r = rect
        let avail = bounds.insetBy(dx: 8, dy: 8)
        r.origin.x = r.width <= avail.width ? min(max(r.minX, avail.minX), avail.maxX - r.width) : bounds.midX - r.width / 2
        r.origin.y = r.height <= avail.height ? min(max(r.minY, avail.minY), avail.maxY - r.height) : bounds.midY - r.height / 2
        return r
    }

    // MARK: - Live Selection Adjustment

    private var selectionAdjustmentDirty = false

    private var targetMosaicIndexForLiveAdjustment: Int? {
        if selectedIndexes.count == 1, let idx = selectedIndex, annotations.indices.contains(idx), annotations[idx] is MosaicAnnotation {
            return idx
        }
        if selectedIndexes.isEmpty, let last = annotations.indices.last, annotations[last] is MosaicAnnotation {
            return last
        }
        return nil
    }

    func beginSelectionAdjustment(forMosaic: Bool = false) {
        guard selectedIndexes.count == 1 || (forMosaic && targetMosaicIndexForLiveAdjustment != nil) else { return }
        captureUndoForPending()
        selectionAdjustmentDirty = false
    }

    func commitSelectionAdjustment() {
        if selectionAdjustmentDirty { commitPendingUndo() } else { discardPendingUndo() }
        selectionAdjustmentDirty = false
    }

    func mutateSelectedAnnotationAtomic(_ transform: (Annotation) -> Annotation) {
        guard selectedIndexes.count == 1, let idx = selectedIndex, idx < annotations.count else { return }
        let original = annotations[idx], updated = transform(original)
        guard !annotationsEqualEnough(updated, original) else { return }
        recordUndo()
        annotations[idx] = updated
        syncNumberCounterAfterMutation(from: original, to: updated)
        needsDisplay = true
    }

    func mutateSelectedAnnotationLive(_ transform: (Annotation) -> Annotation) {
        guard selectedIndexes.count == 1, let idx = selectedIndex, idx < annotations.count else { return }
        let original = annotations[idx], updated = transform(original)
        guard !annotationsEqualEnough(updated, original) else { return }
        annotations[idx] = updated
        syncNumberCounterAfterMutation(from: original, to: updated)
        selectionAdjustmentDirty = true
        needsDisplay = true
    }

    func commitMosaicAnnotation(_ mosaic: MosaicAnnotation) {
        recordUndo()
        annotations.append(mosaic)
        needsDisplay = true
    }

    func mutateSelectedMosaicLive(style: MosaicStyle, blockSize: CGFloat, blurRadius: CGFloat) {
        guard let idx = targetMosaicIndexForLiveAdjustment,
              let mosaic = annotations[idx] as? MosaicAnnotation,
              let baseImage = resolveBaseImageForEditing(),
              mosaic.style != style || mosaic.blockSize != blockSize || mosaic.blurRadius != blurRadius,
              let region = MosaicTool.createMosaicRegion(rect: mosaic.rect, imageSize: bounds.size, baseImage: baseImage,
                                                         blockSize: blockSize, style: style, blurRadius: blurRadius)
        else { return }
        annotations[idx] = MosaicAnnotation(rect: region.rect, pixelatedImage: region.pixelatedImage,
                                            blockSize: blockSize, style: style, blurRadius: blurRadius)
        selectionAdjustmentDirty = true
        needsDisplay = true
    }

    private func syncNumberCounterAfterMutation(from old: Annotation, to new: Annotation) {
        if let o = old as? NumberAnnotation, let n = new as? NumberAnnotation, o.number != n.number {
            numberCounter = max(1, n.number + 1)
        }
    }
    private func syncNumberCounterAfterAdding(_ a: Annotation) {
        if let n = a as? NumberAnnotation { numberCounter = max(numberCounter, n.number + 1) }
    }
    private func resetNumberCounterIfNumberAnnotationsAreGone() {
        if !annotations.contains(where: { $0 is NumberAnnotation }) { numberCounter = 1 }
    }

    private func currentMousePointInCanvas() -> NSPoint? {
        guard let window else { return nil }
        return convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
    }

    private func pasteOffset(forPasting list: [Annotation]) -> NSPoint {
        let box = list.dropFirst().reduce(list.first?.boundingRect ?? .zero) { $0.union($1.boundingRect) }
        if let c = currentMousePointInCanvas(), bounds.contains(c) { return NSPoint(x: c.x - box.midX, y: c.y - box.midY) }
        var off = Self.defaultPasteOffset
        let r = box.offsetBy(dx: off.x, dy: off.y)
        if r.maxX > bounds.maxX - 4 { off.x -= r.maxX - (bounds.maxX - 4) }
        if r.minX < bounds.minX + 4 { off.x += (bounds.minX + 4) - r.minX }
        if r.maxY > bounds.maxY - 4 { off.y -= r.maxY - (bounds.maxY - 4) }
        if r.minY < bounds.minY + 4 { off.y += (bounds.minY + 4) - r.minY }
        return off
    }

    private func annotationsEqualEnough(_ a: Annotation, _ b: Annotation) -> Bool {
        switch (a, b) {
        case (let a as TextAnnotation, let b as TextAnnotation):
            return a.text == b.text && a.origin == b.origin && a.fontSize == b.fontSize && a.fontName == b.fontName
                && a.rotation == b.rotation && a.color == b.color && a.hasStroke == b.hasStroke
                && a.hasCallout == b.hasCallout && a.calloutTip == b.calloutTip && a.secondCalloutTip == b.secondCalloutTip
        case (let a as PenAnnotation, let b as PenAnnotation):
            return a.path === b.path && a.lineWidth == b.lineWidth && a.rotation == b.rotation && a.color == b.color
        case (let a as MarkerAnnotation, let b as MarkerAnnotation):
            return a.path === b.path && a.lineWidth == b.lineWidth && a.rotation == b.rotation && a.color == b.color
        case (let a as RectAnnotation, let b as RectAnnotation):
            return a.rect == b.rect && a.lineWidth == b.lineWidth && a.fillMode == b.fillMode && a.strokeStyle == b.strokeStyle
                && a.roughStyle == b.roughStyle && a.rotation == b.rotation && a.color == b.color
        case (let a as EllipseAnnotation, let b as EllipseAnnotation):
            return a.rect == b.rect && a.lineWidth == b.lineWidth && a.fillMode == b.fillMode && a.strokeStyle == b.strokeStyle
                && a.roughStyle == b.roughStyle && a.rotation == b.rotation && a.color == b.color
        case (let a as ArrowAnnotation, let b as ArrowAnnotation):
            return a.startPoint == b.startPoint && a.endPoint == b.endPoint && a.controlPoint == b.controlPoint
                && a.style == b.style && a.lineWidth == b.lineWidth && a.color == b.color
        case (let a as LineAnnotation, let b as LineAnnotation):
            return a.startPoint == b.startPoint && a.endPoint == b.endPoint && a.lineWidth == b.lineWidth && a.color == b.color
        case (let a as NumberAnnotation, let b as NumberAnnotation):
            return a.center == b.center && a.tip == b.tip && a.controlPoint == b.controlPoint
                && a.number == b.number && a.color == b.color && a.size == b.size
        case (let a as MosaicAnnotation, let b as MosaicAnnotation):
            return a.rect == b.rect && a.blockSize == b.blockSize && a.style == b.style && a.blurRadius == b.blurRadius
        case (let a as SpotlightAnnotation, let b as SpotlightAnnotation):
            return a.rect == b.rect
        case (let a as MagnifierAnnotation, let b as MagnifierAnnotation):
            return a.center == b.center && a.radius == b.radius && a.color == b.color && a.lineWidth == b.lineWidth
                && a.zoom == b.zoom && a.sourceImage === b.sourceImage && a.sourceCenter == b.sourceCenter
        case (let a as ImageAnnotation, let b as ImageAnnotation):
            return a.image === b.image && a.rect == b.rect && a.rotation == b.rotation
        case (let a as EmojiAnnotation, let b as EmojiAnnotation):
            return a.emoji == b.emoji && a.rect == b.rect && a.rotation == b.rotation
        default: return false
        }
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        defer { updateMarkerPreview(at: point) }
        setHoveredAnnotationIndex(nil)
        let isShift = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift)

        if !isShift, let action = hitTestSelectionAction(at: point), let idx = selectedIndex {
            activeTextField?.commit()
            switch action {
            case .delete: _ = deleteSelectedAnnotation()
            case .edit: if let t = annotations[idx] as? TextAnnotation { reEditTextAnnotation(at: idx, annotation: t) }
            case .incrementNumber: mutateSelectedAnnotationAtomic { ($0 as? NumberAnnotation).map { $0.withNumber($0.number + 1) } ?? $0 }
            case .decrementNumber: mutateSelectedAnnotationAtomic { ($0 as? NumberAnnotation).map { $0.withNumber(max(1, $0.number - 1)) } ?? $0 }
            case .zoomInMagnifier: mutateSelectedAnnotationAtomic { ($0 as? MagnifierAnnotation).map { $0.withZoom($0.zoom + MagnifierAnnotation.zoomStep) } ?? $0 }
            case .zoomOutMagnifier: mutateSelectedAnnotationAtomic { ($0 as? MagnifierAnnotation).map { $0.withZoom($0.zoom - MagnifierAnnotation.zoomStep) } ?? $0 }
            }
            return
        }

        if activeTool == .eraser {
            activeTextField?.commit()
            selectedIndex = nil
            eraserSelection = EraserSelection(start: point, current: point, didDelete: false)
            captureUndoForPending()
            NSCursor.crosshair.set()
            needsDisplay = true
            return
        }

        if let kind = hitTestSelectionHandle(at: point), let idx = selectedIndex {
            activeTextField?.commit()
            let orig = annotations[idx]
            let center = NSPoint(x: orig.boundingRect.midX, y: orig.boundingRect.midY)
            handleDragState = HandleDragState(kind: kind, index: idx, original: orig, startMouse: point,
                                              startAngle: atan2(point.y - center.y, point.x - center.x), startRotation: orig.rotation)
            captureUndoForPending()
            NSCursor.closedHand.set()
            return
        }

        if let idx = hitTestAnnotation(at: point) {
            activeTextField?.commit()
            if isShift { toggleSelection(of: idx); refreshCursorAtCurrentLocation(); return }
            if event.clickCount >= 2, selectedIndexes.count == 1, selectedIndex == idx, let t = annotations[idx] as? TextAnnotation {
                reEditTextAnnotation(at: idx, annotation: t); return
            }
            if selectedIndexes.contains(idx), selectedIndexes.count > 1 { setSelectedIndexes(selectedIndexes, primary: idx) }
            else { selectedIndex = idx }
            let originals = Dictionary(uniqueKeysWithValues: validSelectedIndexes.map { ($0, annotations[$0]) })
            dragState = DragState(index: idx, startMouse: point, originals: originals, didDrag: false)
            captureUndoForPending()
            NSCursor.closedHand.set()
            return
        }

        let wasEditingText = activeTextField != nil
        activeTextField?.commit()
        selectedIndex = nil

        switch activeTool {
        case .none, .scrollCapture, .eraser: return
        case .emoji: if stampCurrentEmoji(at: point) { onEmojiStamped?() }
        case .pen: currentPenPoints = [point]
        case .marker: currentMarkerPoints = [point]; updateMarkerPreview(at: point)
        case .rectangle, .ellipse: shapeStart = point; shapeCurrent = point; shapeRoughSeed = RoughShapeStyle.randomSeed()
        case .arrow, .line, .spotlight, .mosaic: shapeStart = point; shapeCurrent = point; shapeRoughSeed = nil
        case .magnifier: shapeStart = point; shapeCurrent = point; shapeRoughSeed = nil; magnifierBaseImage = resolveBaseImageForEditing()
        case .numbered: pendingNumberCreate = PendingNumberCreate(start: point, current: point)
        case .text: pendingTextCreate = PendingTextCreate(start: point, current: point, wasEditing: wasEditingText)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setHoveredAnnotationIndex(nil)
        updateMarkerPreview(at: point)

        if let state = handleDragState { commitPendingUndo(); applyHandleDrag(state: state, currentMouse: point); return }
        if var state = dragState {
            if !state.didDrag {
                guard hypot(point.x - state.startMouse.x, point.y - state.startMouse.y) >= dragThreshold else { return }
                state.didDrag = true; dragState = state; commitPendingUndo()
            }
            let delta = NSPoint(x: point.x - state.startMouse.x, y: point.y - state.startMouse.y)
            var moved = false
            for (idx, orig) in state.originals where idx < annotations.count {
                annotations[idx] = annotationForBodyDrag(orig, by: delta); moved = true
            }
            if moved { needsDisplay = true }
            return
        }
        if eraserSelection != nil { updateEraserSelection(to: point); return }
        if var p = pendingNumberCreate { p.current = point; pendingNumberCreate = p; needsDisplay = true; return }
        if var p = pendingTextCreate {
            if currentTextCallout { p.current = point; pendingTextCreate = p; needsDisplay = true }
            else if hypot(point.x - p.start.x, point.y - p.start.y) >= dragThreshold { pendingTextCreate = nil }
            return
        }
        switch activeTool {
        case .pen: appendStrokePoint(point, to: &currentPenPoints); needsDisplay = true
        case .marker: appendStrokePoint(point, to: &currentMarkerPoints); needsDisplay = true
        case .rectangle, .ellipse, .arrow, .line, .spotlight, .mosaic, .magnifier: shapeCurrent = point; needsDisplay = true
        default: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if handleDragState != nil {
            handleDragState = nil; discardPendingUndo(); needsDisplay = true; refreshCursorAtCurrentLocation(); return
        }
        if let state = dragState {
            dragState = nil; discardPendingUndo()
            if state.didDrag { setSelectedIndexes(Set(state.originals.keys), primary: state.index) } else { selectedIndex = state.index }
            refreshCursorAtCurrentLocation(); return
        }
        if let sel = eraserSelection {
            eraserSelection = nil; if !sel.didDelete { discardPendingUndo() }; needsDisplay = true; refreshCursorAtCurrentLocation(); return
        }
        if let p = pendingNumberCreate {
            pendingNumberCreate = nil
            let dist = hypot(p.current.x - p.start.x, p.current.y - p.start.y)
            let tip: NSPoint? = dist >= NumberAnnotation.arrowMinDistance(for: currentNumberSize) ? p.current : nil
            recordUndo()
            annotations.append(NumberAnnotation(center: p.start, tip: tip, number: numberCounter, color: currentColor, size: currentNumberSize))
            numberCounter += 1; needsDisplay = true; refreshCursorAtCurrentLocation(); return
        }
        if let p = pendingTextCreate {
            pendingTextCreate = nil
            if !p.wasEditing {
                let tip: NSPoint? = (currentTextCallout && hypot(p.current.x - p.start.x, p.current.y - p.start.y) >= TextAnnotation.calloutArrowMinDistance) ? p.current : nil
                beginTextEditing(bottomLeft: newTextOrigin(forClickAt: p.start, fontSize: currentFontSize, fontName: currentFontName),
                                 fontSize: currentFontSize, fontName: currentFontName, color: currentColor,
                                 hasStroke: currentTextStroke, hasCallout: currentTextCallout, calloutTip: tip)
            }
            return
        }

        switch activeTool {
        case .pen:
            if let pts = currentPenPoints, !pts.isEmpty {
                recordUndo()
                annotations.append(PenAnnotation(path: NSBezierPath.smoothed(through: pts), color: currentColor, lineWidth: currentLineWidth))
                currentPenPoints = nil
            }
        case .marker:
            if let pts = currentMarkerPoints, !pts.isEmpty {
                recordUndo()
                annotations.append(MarkerAnnotation(path: NSBezierPath.smoothed(through: pts), color: currentMarkerColor, lineWidth: currentMarkerLineWidth))
                currentMarkerPoints = nil
            }
        case .spotlight:
            if let s = shapeStart, let e = shapeCurrent {
                let r = rectFromTwoPoints(s, e)
                if r.width > 2, r.height > 2 { recordUndo(); annotations.append(SpotlightAnnotation(rect: r)) }
            }
        case .mosaic:
            if let s = shapeStart, let e = shapeCurrent {
                let r = rectFromTwoPoints(s, e)
                if r.width > 2, r.height > 2, let base = resolveBaseImageForEditing(),
                   let reg = MosaicTool.createMosaicRegion(rect: r, imageSize: bounds.size, baseImage: base,
                                                           blockSize: currentMosaicBlockSize, style: currentMosaicStyle, blurRadius: currentMosaicBlurRadius) {
                    commitMosaicAnnotation(MosaicAnnotation(rect: reg.rect, pixelatedImage: reg.pixelatedImage,
                                                            blockSize: currentMosaicBlockSize, style: currentMosaicStyle, blurRadius: currentMosaicBlurRadius))
                }
            }
        case .magnifier:
            if let s = shapeStart, let e = shapeCurrent, let base = magnifierBaseImage {
                let r = hypot(e.x - s.x, e.y - s.y)
                if r >= MagnifierAnnotation.minRadius {
                    recordUndo()
                    annotations.append(MagnifierAnnotation(center: s, radius: r, color: currentColor, lineWidth: currentLineWidth,
                                                           zoom: MagnifierAnnotation.defaultZoom, sourceImage: base))
                }
            }
            magnifierBaseImage = nil
        case .rectangle, .ellipse:
            if let s = shapeStart, let c = shapeCurrent {
                let end = constrainedShapeEnd(from: s, to: c, tool: activeTool, modifiers: event.modifierFlags)
                let r = rectFromTwoPoints(s, end)
                if r.width > 2, r.height > 2 {
                    let rough = RoughShapeStyle.make(seed: shapeRoughSeed ?? RoughShapeStyle.randomSeed(), rect: r, lineWidth: currentLineWidth)
                    recordUndo()
                    if activeTool == .rectangle {
                        annotations.append(RectAnnotation(rect: r, color: currentColor, lineWidth: currentLineWidth,
                                                          fillMode: currentShapeFillMode, strokeStyle: currentShapeStrokeStyle, roughStyle: rough))
                    } else {
                        annotations.append(EllipseAnnotation(rect: r, color: currentColor, lineWidth: currentLineWidth,
                                                             fillMode: currentShapeFillMode, strokeStyle: currentShapeStrokeStyle, roughStyle: rough))
                    }
                }
            }
        case .arrow, .line:
            if let s = shapeStart, let c = shapeCurrent {
                let end = constrainedShapeEnd(from: s, to: c, tool: activeTool, modifiers: event.modifierFlags)
                if hypot(end.x - s.x, end.y - s.y) > 5 {
                    recordUndo()
                    if activeTool == .arrow {
                        annotations.append(ArrowAnnotation(startPoint: s, endPoint: end, color: currentColor, lineWidth: currentLineWidth, style: currentArrowStyle))
                    } else {
                        annotations.append(LineAnnotation(startPoint: s, endPoint: end, color: currentColor, lineWidth: currentLineWidth))
                    }
                }
            }
        default: return
        }
        shapeStart = nil; shapeCurrent = nil; shapeRoughSeed = nil
        needsDisplay = true
        refreshCursorAtCurrentLocation()
    }

    override func flagsChanged(with event: NSEvent) {
        if shapeStart != nil && (activeTool == .line || activeTool == .arrow || activeTool == .rectangle || activeTool == .ellipse) {
            needsDisplay = true
        }
        super.flagsChanged(with: event)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let image = previewImage ?? externalBaseImage ?? overrideBaseImage ?? windowBaseImage {
            if drawsTransparencyBackdrop, Self.hasAlphaChannel(image) { Checkerboard.draw(in: bounds) }
            NSGraphicsContext.current?.imageInterpolation = (presentationScale == 1 && imageRotation == .none) ? .none : .high
            image.draw(in: NSRect(origin: .zero, size: bounds.size))
        }
        if hasVisibleTranslationOverlay {
            OverlayTranslationRenderer.draw(items: translationOverlayItems, in: ctx, bounds: bounds)
        }
        let liveSpot: NSRect? = (activeTool == .spotlight ? shapeStart.flatMap { s in shapeCurrent.map { rectFromTwoPoints(s, $0) } } : nil)
            .flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
        drawCommittedAnnotations(in: ctx, bounds: bounds, additionalSpotlightRect: liveSpot)

        if let field = activeTextField {
            if field.hasCallout {
                TextAnnotation(text: field.stringValue, origin: field.annotationOrigin, color: field.annotationColor,
                               fontSize: field.font?.pointSize ?? currentFontSize, fontName: field.annotationFontName,
                               rotation: field.rotation, hasStroke: field.hasStroke, hasCallout: true,
                               calloutTip: field.calloutTip, secondCalloutTip: field.secondCalloutTip)
                    .drawCalloutBackgroundOnly(in: ctx, bodyRect: field.frame)
            } else {
                let font = field.font ?? TextAnnotation.font(named: field.annotationFontName, size: currentFontSize)
                drawActiveTextEditFrame(for: field.frame, text: field.liveText, font: font, color: field.annotationColor, in: ctx)
            }
        }

        let selected = validSelectedIndexes
        if let idx = hoveredAnnotationIndex, annotations.indices.contains(idx), !selected.contains(idx) {
            drawHoverHighlight(for: annotations[idx], in: ctx)
        }
        if selected.count == 1, let idx = selected.first { drawSelectionHandles(for: annotations[idx], in: ctx) }
        else { selected.forEach { drawSelectionOutline(for: annotations[$0], in: ctx) } }

        if let pts = currentPenPoints, !pts.isEmpty {
            let p = NSBezierPath.smoothed(through: pts); currentColor.setStroke(); p.lineWidth = currentLineWidth; p.stroke()
        }
        if let pts = currentMarkerPoints, !pts.isEmpty {
            let p = NSBezierPath.smoothed(through: pts)
            NSGraphicsContext.saveGraphicsState()
            currentMarkerColor.withAlphaComponent(1).setStroke()
            p.lineWidth = currentMarkerLineWidth * MarkerAnnotation.brushScale; p.lineCapStyle = .round; p.lineJoinStyle = .round
            ctx.setAlpha(MarkerAnnotation.markerAlpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil); p.stroke(); ctx.endTransparencyLayer(); ctx.setAlpha(1)
            NSGraphicsContext.restoreGraphicsState()
        }
        if let s = shapeStart, let raw = shapeCurrent {
            let c = constrainedShapeEnd(from: s, to: raw, tool: activeTool, modifiers: NSEvent.modifierFlags)
            ctx.setStrokeColor(currentColor.cgColor); ctx.setLineWidth(currentLineWidth)
            switch activeTool {
            case .rectangle:
                let r = rectFromTwoPoints(s, c)
                RectAnnotation(rect: r, color: currentColor, lineWidth: currentLineWidth, fillMode: currentShapeFillMode,
                               strokeStyle: currentShapeStrokeStyle, roughStyle: previewRoughStyle(for: r)).draw(in: ctx, bounds: bounds)
            case .ellipse:
                let r = rectFromTwoPoints(s, c)
                EllipseAnnotation(rect: r, color: currentColor, lineWidth: currentLineWidth, fillMode: currentShapeFillMode,
                                  strokeStyle: currentShapeStrokeStyle, roughStyle: previewRoughStyle(for: r)).draw(in: ctx, bounds: bounds)
            case .mosaic:
                let r = rectFromTwoPoints(s, c)
                ctx.saveGState()
                ctx.setFillColor(NSColor.white.withAlphaComponent(currentMosaicStyle == .blur ? 0.28 : 0.42).cgColor); ctx.fill(r)
                ctx.setStrokeColor(NSColor(srgbRed: 0.24, green: 0.72, blue: 0.42, alpha: 0.95).cgColor)
                ctx.setLineWidth(1.5); ctx.setLineDash(phase: 0, lengths: [4, 3]); ctx.stroke(r.insetBy(dx: 0.75, dy: 0.75))
                ctx.restoreGState()
            case .line:
                ctx.setLineCap(.round); ctx.move(to: s); ctx.addLine(to: c); ctx.strokePath()
            case .arrow:
                ArrowAnnotation(startPoint: s, endPoint: c, color: currentColor, lineWidth: currentLineWidth, style: currentArrowStyle).draw(in: ctx, bounds: bounds)
            case .magnifier:
                let rad = hypot(c.x - s.x, c.y - s.y)
                if rad > 6, let base = magnifierBaseImage {
                    MagnifierAnnotation(center: s, radius: rad, color: currentColor, lineWidth: currentLineWidth, zoom: MagnifierAnnotation.defaultZoom, sourceImage: base).draw(in: ctx, bounds: bounds)
                }
            default: break
            }
        }
        if let e = eraserSelection { drawEraserSelection(rectFromTwoPoints(e.start, e.current), in: ctx) }
        if let p = pendingNumberCreate {
            NumberAnnotation(center: p.start, tip: p.current == p.start ? nil : p.current, number: numberCounter, color: currentColor, size: currentNumberSize).draw(in: ctx, bounds: bounds)
        }
        if let p = pendingTextCreate, currentTextCallout {
            TextAnnotation(text: "", origin: newTextOrigin(forClickAt: p.start, fontSize: currentFontSize, fontName: currentFontName),
                           color: currentColor, fontSize: currentFontSize, fontName: currentFontName, hasStroke: currentTextStroke,
                           hasCallout: true, calloutTip: p.current == p.start ? nil : p.current).draw(in: ctx, bounds: bounds)
        }
        if activeTool == .emoji, let emoji = currentEmoji, let pt = emojiPreviewPoint {
            ctx.saveGState(); ctx.setAlpha(0.45)
            EmojiAnnotation(emoji: emoji, rect: emojiRect(centeredAt: pt)).draw(in: ctx, bounds: bounds)
            ctx.restoreGState()
        }
        drawMarkerPreview()
    }

    static func hasAlphaChannel(_ image: NSImage) -> Bool {
        guard let cg = image.cgImagePreservingBacking() else { return false }
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// Tight, symmetric iShot-style editing plate rect around actual text + spaced caret (avoids hidden NSTextField scroll tail).
    static func activeTextEditRect(fieldFrame: NSRect, text: String, font: NSFont) -> NSRect {
        let padX = TextAnnotation.labelPadX
        let padY = TextAnnotation.labelPadY
        let textOriginX = fieldFrame.minX + EditableTextField.lineFragmentPadding
        let lines = text.isEmpty ? [""] : text.components(separatedBy: "\n")
        let maxW = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let contentW: CGFloat = text.isEmpty
            ? max(14, ceil(font.pointSize * 0.75))
            : ceil(maxW) + EditableTextField.caretTrailingGap + 2.5
        return NSRect(
            x: floor(textOriginX - padX),
            y: floor(fieldFrame.minY - padY),
            width: ceil(contentW + padX * 2),
            height: ceil(fieldFrame.height + padY * 2)
        )
    }

    /// iShot-style editing plate: white rounded rect with a border in the current text color.
    private func drawActiveTextEditFrame(for fieldFrame: NSRect, text: String, font: NSFont, color: NSColor, in ctx: CGContext) {
        let box = Self.activeTextEditRect(fieldFrame: fieldFrame, text: text, font: font)
        let r = TextAnnotation.labelCornerRadius
        let path = CGPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawEraserSelection(_ rect: NSRect, in ctx: CGContext) {
        guard rect.width > 0 || rect.height > 0 else { return }
        ctx.saveGState()
        ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.13).cgColor); ctx.fill(rect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor); ctx.setLineWidth(3); ctx.setLineDash(phase: 0, lengths: [6, 4]); ctx.stroke(rect.insetBy(dx: 1.5, dy: 1.5))
        ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.9).cgColor); ctx.setLineWidth(1.5); ctx.stroke(rect.insetBy(dx: 0.75, dy: 0.75))
        ctx.restoreGState()
    }

    override func scrollWheel(with event: NSEvent) {
        guard hasPreviewImage || overrideBaseImage != nil else { super.scrollWheel(with: event); return }
        enclosingScrollView?.scrollWheel(with: event)
    }

    private func drawCommittedAnnotations(in ctx: CGContext, bounds: NSRect, additionalSpotlightRect: NSRect? = nil) {
        var spots: [NSRect] = []
        for a in annotations {
            if let s = a as? SpotlightAnnotation { spots.append(s.rect) }
            else { a.drawApplyingTransforms(in: ctx, bounds: bounds) }
        }
        if let extra = additionalSpotlightRect { spots.append(extra) }
        SpotlightAnnotation.drawDimmingOverlay(highlightRects: spots, in: ctx, bounds: bounds)
    }

    // MARK: - Composite

    func compositeImage(fallbackBaseImage: NSImage?, annotationClipMask: NSImage? = nil) -> NSImage? {
        guard let base = previewImage ?? fallbackBaseImage else { return nil }
        let inner: NSImage
        if annotations.isEmpty && !hasVisibleTranslationOverlay {
            inner = base
        } else if let cg = base.cgImagePreservingBacking(),
                  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: cg.width, pixelsHigh: cg.height,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            // Must set logical point size BEFORE creating NSGraphicsContext so Retina backing scale CTM is 2x!
            rep.size = base.size
            if let gc = NSGraphicsContext(bitmapImageRep: rep) {
                let imgBounds = NSRect(origin: .zero, size: base.size)
                let annBounds = NSRect(origin: .zero, size: bounds.size)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = gc
                let ctx = gc.cgContext
                ctx.interpolationQuality = .none
                ctx.draw(cg, in: imgBounds)
                gc.imageInterpolation = .high
                if let mask = annotationClipMask { _ = WindowEffects.clip(ctx, toAlphaOf: mask, in: imgBounds) }
                ctx.saveGState()
                if annBounds.width > 0, annBounds.height > 0 {
                    ctx.scaleBy(x: imgBounds.width / annBounds.width, y: imgBounds.height / annBounds.height)
                }
                if hasVisibleTranslationOverlay { OverlayTranslationRenderer.draw(items: translationOverlayItems, in: ctx, bounds: annBounds) }
                drawCommittedAnnotations(in: ctx, bounds: annBounds)
                ctx.restoreGState(); gc.flushGraphics(); NSGraphicsContext.restoreGraphicsState()
                let merged = NSImage(size: base.size); merged.addRepresentation(rep); inner = merged
            } else {
                inner = base
            }
        } else {
            inner = base
        }
        return imageRotation.render(inner)
    }

    func loadPreviewImage(_ image: NSImage) {
        cancelInFlightInteraction(); clearTranslationOverlay(); previewImage = image; setFrameSize(image.size); needsDisplay = true
    }

    func updateViewportSize(_ size: NSSize) {
        guard !hasPreviewImage else { return }
        frameRotation = 0
        setFrameSize(NSSize(width: size.width * presentationScale, height: size.height * presentationScale))
        setBoundsSize(size)
        frameRotation = imageRotation.degrees
        needsDisplay = true
    }

    func preserveAnnotationScreenPositions(from oldViewport: NSRect, to newViewport: NSRect) {
        let local = imageRotation.documentDelta(fromDisplay: NSPoint(x: oldViewport.minX - newViewport.minX, y: oldViewport.minY - newViewport.minY))
        translateAnnotationCoordinates(by: NSPoint(x: local.x / presentationScale, y: local.y / presentationScale))
    }

    func preserveAnnotationImagePositions(from oldCrop: NSRect, to newCrop: NSRect) {
        guard oldCrop.width > 0, oldCrop.height > 0 else { return }
        translateAnnotationCoordinates(by: NSPoint(x: (oldCrop.minX - newCrop.minX) * bounds.width / oldCrop.width,
                                                   y: (oldCrop.minY - newCrop.minY) * bounds.height / oldCrop.height))
    }

    private func translateAnnotationCoordinates(by delta: NSPoint) {
        guard delta != .zero else { return }
        activeTextField?.commit()
        func shift(_ list: [Annotation]) -> [Annotation] { list.map { $0.translated(by: delta) } }
        func shiftSnap(_ s: EditorSnapshot) -> EditorSnapshot { EditorSnapshot(annotations: shift(s.annotations), numberCounter: s.numberCounter, imageRotation: s.imageRotation) }
        annotations = shift(annotations)
        undoStack = undoStack.map(shiftSnap)
        redoStack = redoStack.map(shiftSnap)
        pendingSnapshot = pendingSnapshot.map(shiftSnap)
        confirmDoubleClickBaseline = confirmDoubleClickBaseline.map { st in
            RestorableState(annotations: shift(st.annotations), numberCounter: st.numberCounter, selectedIndexes: st.selectedIndexes,
                            primarySelectedIndex: st.primarySelectedIndex, undoStack: st.undoStack.map(shiftSnap),
                            redoStack: st.redoStack.map(shiftSnap), previewImage: st.previewImage, imageRotation: st.imageRotation,
                            canvasSize: st.canvasSize, presentationScale: st.presentationScale,
                            translationOverlayItems: st.translationOverlayItems, isTranslationOverlayVisible: st.isTranslationOverlayVisible)
        }
        needsDisplay = true; refreshCursorAtCurrentLocation()
    }

    // MARK: - Helpers

    func resolveBaseImageForEditing() -> NSImage? {
        if let img = previewImage ?? overrideBaseImage ?? windowBaseImage { return img }
        if let snap = preSnapshot, let r = captureRect, let s = captureScreen, let c = ScreenCapturer.crop(from: snap, captureRect: r, screen: s) { return c }
        guard let r = captureRect, let s = captureScreen else { return nil }
        return ScreenCapturer.capture(rect: r, screen: s)
    }

    private func cancelInFlightInteraction() {
        currentPenPoints = nil; currentMarkerPoints = nil; shapeStart = nil; shapeCurrent = nil; shapeRoughSeed = nil
        magnifierBaseImage = nil; dragState = nil; handleDragState = nil; pendingNumberCreate = nil; pendingTextCreate = nil
        emojiPreviewPoint = nil; markerPreviewPoint = nil; hoveredAnnotationIndex = nil
        if eraserSelection?.didDelete != true { discardPendingUndo() }
        eraserSelection = nil; selectedIndex = nil; activeTextField?.cancel()
    }

    private func appendStrokePoint(_ point: NSPoint, to buffer: inout [NSPoint]?) {
        guard buffer != nil else { return }
        if let last = buffer?.last, hypot(point.x - last.x, point.y - last.y) < 1 { return }
        buffer?.append(point)
    }

    private func hitTestAnnotation(at point: NSPoint) -> Int? {
        annotations.indices.reversed().first { annotations[$0].containsPoint(point) }
    }

    private var canShowHoverHighlight: Bool {
        activeTextField == nil && activeTool != .eraser && dragState == nil && handleDragState == nil
            && eraserSelection == nil && currentPenPoints == nil && currentMarkerPoints == nil
            && shapeStart == nil && pendingNumberCreate == nil && pendingTextCreate == nil
    }

    private func setHoveredAnnotationIndex(_ index: Int?) {
        let resolved = index.flatMap { annotations.indices.contains($0) ? $0 : nil }
        guard hoveredAnnotationIndex != resolved else { return }
        hoveredAnnotationIndex = resolved; needsDisplay = true
    }

    private func updateHoverHighlight(at point: NSPoint) {
        setHoveredAnnotationIndex(canShowHoverHighlight && bounds.contains(point) ? hitTestAnnotation(at: point) : nil)
    }

    private func updateEraserSelection(to point: NSPoint) {
        guard var sel = eraserSelection else { return }
        sel.current = point
        let r = rectFromTwoPoints(sel.start, point)
        if r.width >= 1 || r.height >= 1 {
            let kept = annotations.filter { !annotationSelectionBounds($0).intersects(r) }
            if kept.count != annotations.count {
                if !sel.didDelete { commitPendingUndo(); sel.didDelete = true }
                annotations = kept; selectedIndex = nil; resetNumberCounterIfNumberAnnotationsAreGone(); refreshCursorAtCurrentLocation()
            }
        }
        eraserSelection = sel; needsDisplay = true
    }

    private func annotationSelectionBounds(_ a: Annotation) -> NSRect {
        let r = a.boundingRect
        guard a.supportsRotation, a.rotation != 0 else { return r }
        let pts = [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.minX, y: r.maxY),
                   NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.maxX, y: r.maxY)].map { rotated($0, for: a) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return NSRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    func commitActiveTextEditing() { activeTextField?.commit() }
    var isTextEditing: Bool { activeTextField != nil }

    private func newTextOrigin(forClickAt pt: NSPoint, fontSize: CGFloat, fontName: String?) -> NSPoint {
        NSPoint(x: pt.x, y: pt.y - TextAnnotation.lineHeight(for: TextAnnotation.font(named: fontName, size: fontSize)))
    }

    private func beginTextEditing(
        bottomLeft: NSPoint, fontSize: CGFloat, fontName: String?, color: NSColor, hasStroke: Bool,
        hasCallout: Bool, calloutTip: NSPoint? = nil, secondCalloutTip: NSPoint? = nil,
        initialText: String = "", rotation: CGFloat = 0, replacingIndex: Int? = nil
    ) {
        let font = TextAnnotation.font(named: fontName, size: fontSize)
        captureUndoForPending()
        if let idx = replacingIndex, idx < annotations.count, let orig = annotations[idx] as? TextAnnotation {
            annotations.remove(at: idx); editingOriginalAnnotation = orig; editingOriginalIndex = idx; needsDisplay = true
        } else { editingOriginalAnnotation = nil; editingOriginalIndex = nil }

        let sz = TextAnnotation.editorSize(for: initialText, font: font)
        let h = max(sz.height, TextAnnotation.lineHeight(for: font))
        let px: CGFloat = hasCallout ? TextAnnotation.calloutHorizontalPadding : EditableTextField.lineFragmentPadding
        let py: CGFloat = hasCallout ? TextAnnotation.calloutVerticalPadding : 0
        let fieldW = hasCallout ? sz.width + px * 2 : sz.width
        let field = EditableTextField(frame: NSRect(x: bottomLeft.x - px, y: bottomLeft.y - py, width: fieldW, height: h + py * 2))
        field.font = font; field.annotationFontName = fontName; field.annotationColor = color
        field.hasStroke = hasStroke; field.hasCallout = hasCallout; field.calloutTip = calloutTip
        field.secondCalloutTip = secondCalloutTip; field.rotation = rotation; field.stringValue = initialText
        field.onCommit = { [weak self, weak field] in self?.handleTextCommit(text: $0, field: field) }
        field.onCancel = { [weak self, weak field] in self?.handleTextCancel(field: field) }
        field.onChange = { [weak self] in self?.needsDisplay = true }
        addSubview(field); activeTextField = field; field.sizeToFitText(); needsDisplay = true; window?.makeFirstResponder(field)
        if !initialText.isEmpty, let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: 0, length: (initialText as NSString).length)
        }
    }

    private func handleTextCommit(text: String, field: EditableTextField?) {
        guard let field else { return }
        field.removeFromSuperview()
        if activeTextField === field { activeTextField = nil }
        if activeTool == .text { window?.makeFirstResponder(self) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let wasReEdit = editingOriginalIndex != nil
        if !trimmed.isEmpty {
            let font = field.font ?? TextAnnotation.font(named: field.annotationFontName, size: currentFontSize)
            let ann = TextAnnotation(text: text, origin: field.annotationOrigin, color: field.annotationColor,
                                     fontSize: font.pointSize, fontName: field.annotationFontName, rotation: field.rotation,
                                     hasStroke: field.hasStroke, hasCallout: field.hasCallout,
                                     calloutTip: field.calloutTip, secondCalloutTip: field.secondCalloutTip)
            if let idx = editingOriginalIndex { annotations.insert(ann, at: min(idx, annotations.count)) }
            else { annotations.append(ann) }
        }
        editingOriginalAnnotation = nil; editingOriginalIndex = nil
        if !trimmed.isEmpty || wasReEdit { commitPendingUndo() } else { discardPendingUndo() }
        needsDisplay = true; refreshCursorAtCurrentLocation()
    }

    private func handleTextCancel(field: EditableTextField?) {
        guard let field else { return }
        field.removeFromSuperview()
        if activeTextField === field { activeTextField = nil }
        if activeTool == .text { window?.makeFirstResponder(self) }
        if let orig = editingOriginalAnnotation, let idx = editingOriginalIndex {
            annotations.insert(orig, at: min(idx, annotations.count))
        }
        editingOriginalAnnotation = nil; editingOriginalIndex = nil
        discardPendingUndo(); needsDisplay = true; refreshCursorAtCurrentLocation()
    }

    private func rectFromTwoPoints(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
    private func previewRoughStyle(for rect: NSRect) -> RoughShapeStyle {
        RoughShapeStyle.make(seed: shapeRoughSeed ?? Self.fallbackShapePreviewSeed, rect: rect, lineWidth: currentLineWidth)
    }
    private func constrainedShapeEnd(from s: NSPoint, to e: NSPoint, tool: EditTool, modifiers: NSEvent.ModifierFlags) -> NSPoint {
        guard modifiers.intersection(.deviceIndependentFlagsMask).contains(.shift) else { return e }
        switch tool {
        case .line, .arrow: return axisLockedEnd(from: s, to: e)
        case .rectangle, .ellipse:
            let dx = e.x - s.x, dy = e.y - s.y, side = max(abs(dx), abs(dy))
            return side > 0 ? NSPoint(x: s.x + side * (dx < 0 ? -1 : 1), y: s.y + side * (dy < 0 ? -1 : 1)) : e
        default: return e
        }
    }
    private func axisLockedEnd(from s: NSPoint, to e: NSPoint) -> NSPoint {
        abs(e.x - s.x) >= abs(e.y - s.y) ? NSPoint(x: e.x, y: s.y) : NSPoint(x: s.x, y: e.y)
    }

    // MARK: - Selection Handles

    private func selectionBox(for a: Annotation) -> NSRect { a.boundingRect.insetBy(dx: -Self.selectionBoxPad, dy: -Self.selectionBoxPad) }
    private func rotated(_ p: NSPoint, for a: Annotation) -> NSPoint {
        let r = a.boundingRect, rot = a.supportsRotation ? a.rotation : 0
        guard rot != 0 else { return p }
        let dx = p.x - r.midX, dy = p.y - r.midY, c = cos(rot), s = sin(rot)
        return NSPoint(x: r.midX + dx * c - dy * s, y: r.midY + dx * s + dy * c)
    }
    private func rotationHandleCenter(for a: Annotation) -> NSPoint { let b = selectionBox(for: a); return rotated(NSPoint(x: b.midX, y: b.maxY + Self.rotateHandleOffset), for: a) }
    private func topRightCorner(for a: Annotation) -> NSPoint { let b = selectionBox(for: a); return rotated(NSPoint(x: b.maxX, y: b.maxY), for: a) }
    private func curveHandleCenter(for a: Annotation) -> NSPoint? { (a as? ArrowAnnotation)?.curveHandlePoint ?? (a as? NumberAnnotation)?.curveHandlePoint }
    private func tipHandleCenter(for a: Annotation) -> NSPoint? {
        guard let n = a as? NumberAnnotation else { return nil }
        return n.tip ?? NSPoint(x: n.center.x, y: n.center.y + n.arrowMinDistance + 4)
    }
    private func textCalloutHandleCenter(for a: Annotation) -> NSPoint? {
        guard let t = a as? TextAnnotation, t.hasCallout else { return nil }
        return rotated(t.calloutHandlePoint, for: a)
    }
    private func secondTextCalloutHandleCenter(for a: Annotation) -> NSPoint? {
        guard let t = a as? TextAnnotation, t.hasCallout else { return nil }
        return rotated(t.secondCalloutHandlePoint, for: a)
    }
    private func magnifierSourceHandleCenter(for a: Annotation) -> NSPoint? { (a as? MagnifierAnnotation).map { $0.sourceCenter ?? $0.center } }
    private func arrowStartHandleCenter(for a: Annotation) -> NSPoint? { (a as? ArrowAnnotation)?.startPoint ?? (a as? LineAnnotation)?.startPoint }
    private func arrowEndHandleCenter(for a: Annotation) -> NSPoint? { (a as? ArrowAnnotation)?.endPoint ?? (a as? LineAnnotation)?.endPoint }
    private func deleteButtonRect(for a: Annotation) -> NSRect {
        let s = Self.actionButtonSize, tr = topRightCorner(for: a)
        return NSRect(x: tr.x + 4, y: tr.y - s, width: s, height: s)
    }
    private func editButtonRect(for a: Annotation) -> NSRect? {
        guard a is TextAnnotation else { return nil }
        let s = Self.actionButtonSize, tr = topRightCorner(for: a)
        return NSRect(x: tr.x + 4, y: tr.y - s * 2 - 4, width: s, height: s)
    }
    private func stepperButtonRect(center: NSPoint, radius: CGFloat, drop: CGFloat, increment: Bool) -> NSRect {
        let s = Self.numberStepButtonSize
        let cx = center.x + (increment ? 1 : -1) * (2 + s / 2)
        let cy = center.y - radius - drop - s / 2
        return NSRect(x: cx - s / 2, y: cy - s / 2, width: s, height: s)
    }
    private func numberStepButtonRect(for a: Annotation, increment: Bool) -> NSRect? {
        (a as? NumberAnnotation).map { stepperButtonRect(center: $0.center, radius: $0.radius, drop: 7, increment: increment) }
    }
    private func magnifierZoomButtonRect(for a: Annotation, increment: Bool) -> NSRect? {
        (a as? MagnifierAnnotation).map { stepperButtonRect(center: $0.center, radius: $0.radius, drop: 9, increment: increment) }
    }

    private func drawHoverHighlight(for a: Annotation, in ctx: CGContext) {
        let body: Bool = {
            if let r = a as? RectAnnotation { return !r.filled }
            if let e = a as? EllipseAnnotation { return !e.filled }
            return a is PenAnnotation || a is MarkerAnnotation || a is ArrowAnnotation || a is LineAnnotation || a is NumberAnnotation || a is MagnifierAnnotation
        }()
        if body {
            ctx.saveGState(); ctx.setAlpha(0.96)
            ctx.setShadow(offset: .zero, blur: 5, color: Self.hoverColor.withAlphaComponent(0.45).cgColor)
            a.withColor(Self.hoverColor).drawApplyingTransforms(in: ctx, bounds: bounds)
            ctx.restoreGState()
            return
        }
        let box = a.boundingRect.insetBy(dx: -Self.hoverBoxPad, dy: -Self.hoverBoxPad)
        guard box.width > 0, box.height > 0 else { return }
        ctx.saveGState()
        if a.supportsRotation, a.rotation != 0 {
            let r = a.boundingRect
            ctx.translateBy(x: r.midX, y: r.midY); ctx.rotate(by: a.rotation); ctx.translateBy(x: -r.midX, y: -r.midY)
        }
        let cr = min(7, max(3, min(box.width, box.height) * 0.18))
        let path = CGPath(roundedRect: box, cornerWidth: cr, cornerHeight: cr, transform: nil)
        ctx.setFillColor(Self.hoverColor.withAlphaComponent(0.10).cgColor); ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(Self.hoverColor.cgColor); ctx.setLineWidth(3); ctx.setLineJoin(.round)
        ctx.setShadow(offset: .zero, blur: 4, color: Self.hoverColor.withAlphaComponent(0.35).cgColor)
        ctx.addPath(path); ctx.strokePath(); ctx.restoreGState()
    }

    private func drawSelectionOutline(for a: Annotation, in ctx: CGContext) {
        let box = selectionBox(for: a)
        ctx.saveGState()
        if a.supportsRotation, a.rotation != 0 {
            let r = a.boundingRect
            ctx.translateBy(x: r.midX, y: r.midY); ctx.rotate(by: a.rotation); ctx.translateBy(x: -r.midX, y: -r.midY)
        }
        ctx.setStrokeColor(Self.selectionOutlineColor.cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [4, 3]); ctx.stroke(box)
        ctx.restoreGState()
    }

    private func drawSelectionHandles(for a: Annotation, in ctx: CGContext) {
        drawSelectionOutline(for: a, in: ctx)
        let white = NSColor.white.withAlphaComponent(0.95)
        if isResizable(a) {
            for anchor in ResizeAnchor.allCases {
                drawHandleDot(at: rotated(anchor.point(in: a.boundingRect), for: a), size: Self.resizeHandleSize, fill: white, stroke: accentGreen, in: ctx)
            }
        }
        if a.supportsRotation {
            let hc = rotationHandleCenter(for: a), b = selectionBox(for: a)
            let tether = rotated(NSPoint(x: b.midX, y: b.maxY + 2), for: a)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor); ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: tether); ctx.addLine(to: hc); ctx.strokePath(); ctx.restoreGState()
            drawHandleDot(at: hc, size: Self.rotateHandleSize, fill: NSColor(white: 0.12, alpha: 0.94), stroke: accentGreen, in: ctx)
            drawSymbolGlyph("arrow.triangle.2.circlepath", at: hc, pointSize: 10)
        }
        if let p = curveHandleCenter(for: a) { drawHandleDot(at: p, size: Self.curveHandleSize, fill: white, stroke: accentGreen, in: ctx) }
        if let p = tipHandleCenter(for: a) { drawHandleDot(at: p, size: Self.tipHandleSize, fill: white, stroke: accentGreen, in: ctx) }
        if let p = textCalloutHandleCenter(for: a) {
            drawHandleDot(at: p, size: Self.textCalloutHandleSize, fill: (a as? TextAnnotation)?.color ?? .white, stroke: white, in: ctx)
        }
        if let p = secondTextCalloutHandleCenter(for: a), let t = a as? TextAnnotation {
            let isAdd = !t.hasSecondCalloutArrow
            drawHandleDot(at: p, size: Self.textCalloutHandleSize, fill: isAdd ? accentGreen : t.color, stroke: white, in: ctx)
            if isAdd { drawSymbolGlyph("plus", at: p, pointSize: 8) }
        }
        if let p = magnifierSourceHandleCenter(for: a) { drawHandleDot(at: p, size: Self.magnifierSourceHandleSize, fill: white, stroke: accentGreen, in: ctx) }
        if let p = arrowStartHandleCenter(for: a) { drawHandleDot(at: p, size: Self.endpointHandleSize, fill: white, stroke: accentGreen, in: ctx) }
        if let p = arrowEndHandleCenter(for: a) { drawHandleDot(at: p, size: Self.endpointHandleSize, fill: white, stroke: accentGreen, in: ctx) }

        drawActionButton(in: deleteButtonRect(for: a), symbol: "xmark", size: 9, in: ctx)
        if let r = editButtonRect(for: a) { drawActionButton(in: r, symbol: "pencil", size: 10, in: ctx) }
        if let n = a as? NumberAnnotation, let dec = numberStepButtonRect(for: a, increment: false), let inc = numberStepButtonRect(for: a, increment: true) {
            drawActionButton(in: dec, symbol: "minus", size: 9, enabled: n.number > 1, in: ctx)
            drawActionButton(in: inc, symbol: "plus", size: 9, in: ctx)
        }
        if let m = a as? MagnifierAnnotation, let dec = magnifierZoomButtonRect(for: a, increment: false), let inc = magnifierZoomButtonRect(for: a, increment: true) {
            drawActionButton(in: dec, symbol: "minus", size: 9, enabled: m.zoom > MagnifierAnnotation.minZoom, in: ctx)
            drawActionButton(in: inc, symbol: "plus", size: 9, enabled: m.zoom < MagnifierAnnotation.maxZoom, in: ctx)
        }
    }

    private func drawHandleDot(at c: NSPoint, size: CGFloat, fill: NSColor, stroke: NSColor, in ctx: CGContext) {
        let r = NSRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
        ctx.setFillColor(fill.cgColor); ctx.fillEllipse(in: r)
        ctx.setStrokeColor(stroke.cgColor); ctx.setLineWidth(1.5); ctx.strokeEllipse(in: r.insetBy(dx: 0.75, dy: 0.75))
    }

    private func drawSymbolGlyph(_ name: String, at c: NSPoint, pointSize: CGFloat, alpha: CGFloat = 1) {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let tinted = NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.white.set(); r.fill(using: .sourceAtop); return true
        }
        let dr = NSRect(x: c.x - tinted.size.width / 2, y: c.y - tinted.size.height / 2, width: tinted.size.width, height: tinted.size.height)
        tinted.draw(in: dr, from: .zero, operation: .sourceOver, fraction: alpha)
    }

    private func drawActionButton(in rect: NSRect, symbol: String, size: CGFloat, enabled: Bool = true, in ctx: CGContext) {
        let a: CGFloat = enabled ? 1 : 0.4, c = NSPoint(x: rect.midX, y: rect.midY)
        drawHandleDot(at: c, size: rect.width, fill: NSColor(white: 0.12, alpha: 0.94 * a), stroke: accentGreen.withAlphaComponent(a), in: ctx)
        drawSymbolGlyph(symbol, at: c, pointSize: size, alpha: a)
    }

    enum SelectionAction { case delete, edit, incrementNumber, decrementNumber, zoomInMagnifier, zoomOutMagnifier }

    private func hitTestSelectionAction(at pt: NSPoint) -> SelectionAction? {
        guard selectedIndexes.count == 1, let idx = selectedIndex, idx < annotations.count else { return nil }
        let a = annotations[idx]
        if deleteButtonRect(for: a).contains(pt) { return .delete }
        if editButtonRect(for: a)?.contains(pt) == true { return .edit }
        if numberStepButtonRect(for: a, increment: false)?.contains(pt) == true { return .decrementNumber }
        if numberStepButtonRect(for: a, increment: true)?.contains(pt) == true { return .incrementNumber }
        if magnifierZoomButtonRect(for: a, increment: false)?.contains(pt) == true { return .zoomOutMagnifier }
        if magnifierZoomButtonRect(for: a, increment: true)?.contains(pt) == true { return .zoomInMagnifier }
        return nil
    }

    private func isResizable(_ a: Annotation) -> Bool {
        a is RectAnnotation || a is EllipseAnnotation || a is SpotlightAnnotation || a is MosaicAnnotation
            || a is MagnifierAnnotation || a is ImageAnnotation || a is EmojiAnnotation
    }

    private func hitTestSelectionHandle(at pt: NSPoint) -> HandleDragState.Kind? {
        guard selectedIndexes.count == 1, let idx = selectedIndex, idx < annotations.count else { return nil }
        let a = annotations[idx]
        func hit(_ c: NSPoint?, _ r: CGFloat) -> Bool { c.map { hypot(pt.x - $0.x, pt.y - $0.y) <= r } ?? false }
        if hit(magnifierSourceHandleCenter(for: a), Self.magnifierSourceHandleSize / 2 + 5) { return .magnifierSource }
        if isResizable(a) {
            for anchor in ResizeAnchor.allCases where hit(rotated(anchor.point(in: a.boundingRect), for: a), Self.resizeHandleSize / 2 + 4) {
                return .resize(anchor)
            }
        }
        if a.supportsRotation, hit(rotationHandleCenter(for: a), Self.rotateHandleSize / 2 + 2) { return .rotate }
        if hit(tipHandleCenter(for: a), Self.tipHandleSize / 2 + 4) { return .tip }
        if hit(textCalloutHandleCenter(for: a), Self.textCalloutHandleSize / 2 + 4) { return .textCalloutTip }
        if hit(secondTextCalloutHandleCenter(for: a), Self.textCalloutHandleSize / 2 + 4) { return .secondTextCalloutTip }
        if hit(arrowEndHandleCenter(for: a), Self.endpointHandleSize / 2 + 4) { return .arrowEnd }
        if hit(arrowStartHandleCenter(for: a), Self.endpointHandleSize / 2 + 4) { return .arrowStart }
        if hit(curveHandleCenter(for: a), Self.curveHandleSize / 2 + 4) { return .curve }
        return nil
    }

    private func applyHandleDrag(state: HandleDragState, currentMouse m: NSPoint) {
        guard state.index < annotations.count else { return }
        let shift = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift)
        switch state.kind {
        case .rotate:
            let r = state.original.boundingRect
            var rot = state.startRotation + (atan2(m.y - r.midY, m.x - r.midX) - state.startAngle)
            if shift { let step = CGFloat.pi / 12; rot = (rot / step).rounded() * step }
            annotations[state.index] = state.original.withRotation(rot)
        case .curve:
            if let a = state.original as? ArrowAnnotation {
                annotations[state.index] = a.withControlPoint(hypot(m.x - a.defaultCurveMid.x, m.y - a.defaultCurveMid.y) < 4 ? nil : m)
            } else if let n = state.original as? NumberAnnotation, let mid = n.defaultCurveMid {
                annotations[state.index] = n.withControlPoint(hypot(m.x - mid.x, m.y - mid.y) < 4 ? nil : m)
            }
        case .tip:
            guard let n = state.original as? NumberAnnotation else { return }
            annotations[state.index] = n.withTip(hypot(m.x - n.center.x, m.y - n.center.y) < n.arrowMinDistance ? nil : m)
        case .textCalloutTip, .secondTextCalloutTip:
            guard let t = state.original as? TextAnnotation, t.hasCallout else { return }
            let p = t.unrotate(m)
            let anchor = t.calloutAnchorPoint(for: p)
            let tip: NSPoint? = (t.calloutBodyRect.insetBy(dx: -2, dy: -2).contains(p) || hypot(p.x - anchor.x, p.y - anchor.y) <= TextAnnotation.calloutArrowMinDistance) ? nil : p
            annotations[state.index] = state.kind == .textCalloutTip ? t.withCalloutTip(tip) : t.withSecondCalloutTip(tip)
        case .magnifierSource:
            guard let mag = state.original as? MagnifierAnnotation else { return }
            let p = NSPoint(x: min(max(m.x, bounds.minX), bounds.maxX), y: min(max(m.y, bounds.minY), bounds.maxY))
            annotations[state.index] = mag.withSourceCenter(hypot(p.x - mag.center.x, p.y - mag.center.y) < MagnifierAnnotation.sourceResetDistance ? nil : p)
        case .arrowStart:
            if let a = state.original as? ArrowAnnotation { annotations[state.index] = a.withStartPoint(shift ? axisLockedEnd(from: a.endPoint, to: m) : m) }
            else if let l = state.original as? LineAnnotation { annotations[state.index] = l.withStartPoint(shift ? axisLockedEnd(from: l.endPoint, to: m) : m) }
        case .arrowEnd:
            if let a = state.original as? ArrowAnnotation { annotations[state.index] = a.withEndPoint(shift ? axisLockedEnd(from: a.startPoint, to: m) : m) }
            else if let l = state.original as? LineAnnotation { annotations[state.index] = l.withEndPoint(shift ? axisLockedEnd(from: l.startPoint, to: m) : m) }
        case .resize(let anchor):
            if let mag = state.original as? MagnifierAnnotation {
                let r = hypot(m.x - mag.center.x, m.y - mag.center.y)
                if r >= MagnifierAnnotation.minRadius { annotations[state.index] = mag.withRadius(r) }
            } else if let s = state.original as? SpotlightAnnotation {
                let nr = resizedRotatedRect(from: s.rect, rotation: 0, anchor: anchor, currentMouse: m, minimumSize: 4)
                if nr.width >= 4, nr.height >= 4 { annotations[state.index] = s.withRect(nr) }
            } else if let mos = state.original as? MosaicAnnotation {
                let nr = resizedRotatedRect(from: mos.rect, rotation: 0, anchor: anchor, currentMouse: m, minimumSize: 4, constraint: shift ? .preserveAspectRatio : .none)
                if nr.width >= 4, nr.height >= 4, let base = resolveBaseImageForEditing(),
                   let reg = MosaicTool.createMosaicRegion(rect: nr, imageSize: bounds.size, baseImage: base, blockSize: mos.blockSize, style: mos.style, blurRadius: mos.blurRadius) {
                    annotations[state.index] = MosaicAnnotation(rect: reg.rect, pixelatedImage: reg.pixelatedImage, blockSize: mos.blockSize, style: mos.style, blurRadius: mos.blurRadius)
                }
            } else if let r = state.original as? RectAnnotation {
                let nr = resizedRotatedRect(from: r.rect, rotation: r.rotation, anchor: anchor, currentMouse: m, minimumSize: 4, constraint: shift ? .square : .none)
                if nr.width >= 4, nr.height >= 4 {
                    annotations[state.index] = RectAnnotation(rect: nr, color: r.color, lineWidth: r.lineWidth, fillMode: r.fillMode,
                                                              strokeStyle: r.strokeStyle, roughStyle: r.roughStyle.tuned(for: nr, lineWidth: r.lineWidth), rotation: r.rotation)
                }
            } else if let e = state.original as? EllipseAnnotation {
                let nr = resizedRotatedRect(from: e.rect, rotation: e.rotation, anchor: anchor, currentMouse: m, minimumSize: 4, constraint: shift ? .square : .none)
                if nr.width >= 4, nr.height >= 4 {
                    annotations[state.index] = EllipseAnnotation(rect: nr, color: e.color, lineWidth: e.lineWidth, fillMode: e.fillMode,
                                                                 strokeStyle: e.strokeStyle, roughStyle: e.roughStyle.tuned(for: nr, lineWidth: e.lineWidth), rotation: e.rotation)
                }
            } else if let img = state.original as? ImageAnnotation {
                let nr = resizedRotatedRect(from: img.rect, rotation: img.rotation, anchor: anchor, currentMouse: m, minimumSize: 12, constraint: shift ? .preserveAspectRatio : .none)
                if nr.width >= 12, nr.height >= 12 { annotations[state.index] = img.withRect(nr) }
            } else if let em = state.original as? EmojiAnnotation {
                let nr = resizedRotatedRect(from: em.rect, rotation: em.rotation, anchor: anchor, currentMouse: m, minimumSize: 12, constraint: shift ? .square : .none)
                if nr.width >= 12, nr.height >= 12 { annotations[state.index] = em.withRect(nr) }
            }
        }
        needsDisplay = true
    }

    private func resizedRotatedRect(
        from original: NSRect, rotation: CGFloat, anchor: ResizeAnchor, currentMouse: NSPoint,
        minimumSize: CGFloat, constraint: ResizeConstraint = .none
    ) -> NSRect {
        guard original.width > 0, original.height > 0 else { return original }
        func rotVec(_ v: NSPoint, _ a: CGFloat) -> NSPoint { let c = cos(a), s = sin(a); return NSPoint(x: v.x * c - v.y * s, y: v.x * s + v.y * c) }
        let xSign: CGFloat? = anchor.movesMinX ? -1 : (anchor.movesMaxX ? 1 : nil)
        let ySign: CGFloat? = anchor.movesMinY ? -1 : (anchor.movesMaxY ? 1 : nil)
        let fixedLocal = NSPoint(x: xSign.map { -$0 * original.width / 2 } ?? 0, y: ySign.map { -$0 * original.height / 2 } ?? 0)
        let fixedRot = rotVec(fixedLocal, rotation)
        let fixedWorld = NSPoint(x: original.midX + fixedRot.x, y: original.midY + fixedRot.y)
        let deltaLocal = rotVec(NSPoint(x: currentMouse.x - fixedWorld.x, y: currentMouse.y - fixedWorld.y), -rotation)
        let pw = xSign.map { $0 * deltaLocal.x } ?? original.width
        let ph = ySign.map { $0 * deltaLocal.y } ?? original.height
        var sw = pw, sh = ph
        if constraint == .preserveAspectRatio, xSign != nil || ySign != nil {
            let scale: CGFloat
            if xSign != nil && ySign != nil {
                let denom = original.width * original.width + original.height * original.height
                scale = denom > 0 ? (original.width * abs(pw) + original.height * abs(ph)) / denom : 1
            } else { scale = xSign != nil ? abs(pw) / original.width : abs(ph) / original.height }
            guard scale.isFinite else { return original }
            sw = (xSign == nil ? 1 : (pw < 0 ? -1 : 1)) * original.width * scale
            sh = (ySign == nil ? 1 : (ph < 0 ? -1 : 1)) * original.height * scale
        } else if constraint == .square, xSign != nil || ySign != nil {
            let side = (xSign != nil && ySign != nil) ? max(abs(pw), abs(ph)) : (xSign != nil ? abs(pw) : abs(ph))
            guard side.isFinite else { return original }
            sw = (xSign == nil ? 1 : (pw < 0 ? -1 : 1)) * side
            sh = (ySign == nil ? 1 : (ph < 0 ? -1 : 1)) * side
        }
        let hw = abs(sw) / 2, hh = abs(sh) / 2
        guard hw * 2 >= minimumSize, hh * 2 >= minimumSize else { return original }
        let cLocal = rotVec(NSPoint(x: xSign.map { $0 * sw / 2 } ?? 0, y: ySign.map { $0 * sh / 2 } ?? 0), rotation)
        return NSRect(x: fixedWorld.x + cLocal.x - hw, y: fixedWorld.y + cLocal.y - hh, width: hw * 2, height: hh * 2)
    }

    // MARK: - Cursor & Marker Preview

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) { handleHoverMove(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { handleHoverMove(convert(event.locationInWindow, from: nil)) }
    private func handleHoverMove(_ pt: NSPoint) {
        updateHoverHighlight(at: pt); updateEmojiPreview(at: pt); updateMarkerPreview(at: pt); updateCursor(at: pt)
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredAnnotationIndex(nil)
        if emojiPreviewPoint != nil { emojiPreviewPoint = nil; needsDisplay = true }
        updateMarkerPreview(at: nil)
        if hostSelectionView?.setResizeCursorIfNeeded(at: convert(event.locationInWindow, from: nil), from: self) != true {
            NSCursor.arrow.set()
        }
    }

    private func updateEmojiPreview(at pt: NSPoint) {
        guard activeTool == .emoji, currentEmoji != nil else {
            if emojiPreviewPoint != nil { emojiPreviewPoint = nil; needsDisplay = true }
            return
        }
        if bounds.contains(pt), emojiPreviewPoint != pt { emojiPreviewPoint = pt; needsDisplay = true }
    }

    private func markerIndicatorRect(centeredAt p: NSPoint, lineWidth: CGFloat) -> NSRect {
        let h = lineWidth * MarkerAnnotation.brushScale, w = min(8, h)
        return NSRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
    }

    private func invalidateMarkerPreview(at p: NSPoint?, forLineWidth lw: CGFloat) {
        guard let p else { return }
        setNeedsDisplay(markerIndicatorRect(centeredAt: p, lineWidth: lw).insetBy(dx: -2, dy: -2))
    }

    private func updateMarkerPreview(at pt: NSPoint?) {
        var next = (activeTool == .marker && dragState == nil && handleDragState == nil && activeTextField == nil) ? pt : nil
        if let p = next, !bounds.contains(p) { next = nil }
        if let p = next, currentMarkerPoints == nil,
           hitTestSelectionAction(at: p) != nil || hitTestSelectionHandle(at: p) != nil || hitTestAnnotation(at: p) != nil { next = nil }
        guard next != markerPreviewPoint else { return }
        let prev = markerPreviewPoint; markerPreviewPoint = next
        invalidateMarkerPreview(at: prev, forLineWidth: currentMarkerLineWidth)
        invalidateMarkerPreview(at: next, forLineWidth: currentMarkerLineWidth)
    }

    private func drawMarkerPreview() {
        guard activeTool == .marker, let pt = markerPreviewPoint else { return }
        let r = markerIndicatorRect(centeredAt: pt, lineWidth: currentMarkerLineWidth).insetBy(dx: 0.5, dy: 0.5)
        guard r.width > 0, r.height > 0 else { return }
        let cap = NSBezierPath(roundedRect: r, xRadius: min(r.width, r.height) / 2, yRadius: min(r.width, r.height) / 2)
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSColor.white.withAlphaComponent(0.55).setStroke(); cap.lineWidth = 2; cap.stroke()
        NSColor(white: 0.30, alpha: 0.6).setStroke(); cap.lineWidth = 1; cap.stroke()
    }

    private func updateCursor(at pt: NSPoint) {
        if hostSelectionView?.setResizeCursorIfNeeded(at: pt, from: self) == true {
            if currentMarkerPoints == nil { updateMarkerPreview(at: nil) }
            return
        }
        if activeTextField != nil { return }
        if activeTool == .eraser { NSCursor.crosshair.set(); return }
        if hitTestSelectionAction(at: pt) != nil { NSCursor.pointingHand.set(); return }
        if let kind = hitTestSelectionHandle(at: pt) {
            if case .resize(let a) = kind {
                let d: ResizeHandleCursor.FramePosition
                switch a {
                case .topLeft: d = .topLeft; case .top: d = .top; case .topRight: d = .topRight; case .right: d = .right
                case .bottomRight: d = .bottomRight; case .bottom: d = .bottom; case .bottomLeft: d = .bottomLeft; case .left: d = .left
                }
                ResizeHandleCursor.setFrameResizeCursor(for: d)
            } else { NSCursor.openHand.set() }
            return
        }
        if hitTestAnnotation(at: pt) != nil { NSCursor.openHand.set(); return }
        if (activeTool == .emoji && currentEmoji != nil) || activeTool == .magnifier { NSCursor.crosshair.set(); return }
        NSCursor.arrow.set()
    }

    private func refreshCursorAtCurrentLocation() {
        guard let pt = currentMousePointInCanvas() else { updateMarkerPreview(at: nil); return }
        updateMarkerPreview(at: pt)
        guard bounds.contains(pt) else { setHoveredAnnotationIndex(nil); return }
        updateHoverHighlight(at: pt); updateCursor(at: pt)
    }

    override func keyDown(with event: NSEvent) {
        if undoFromKeyboard(for: event) || redoFromKeyboard(for: event)
            || handleAnnotationClipboardShortcutFromKeyboard(for: event)
            || nudgeSelectedAnnotationFromKeyboard(for: event)
            || deleteSelectedAnnotationFromKeyboard(for: event) { return }
        super.keyDown(with: event)
    }

    private static func isUndoKey(_ e: NSEvent) -> Bool { EditorShortcutRegistry.eventMatches(e, action: .toolbar(.undo)) }
    private static func isRedoKey(_ e: NSEvent) -> Bool { EditorShortcutRegistry.eventMatches(e, action: .toolbar(.redo)) }
    private static func commandShortcutCharacter(for e: NSEvent) -> String? {
        e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command ? e.charactersIgnoringModifiers?.lowercased() : nil
    }
    private static func isSelectionDeleteKey(_ e: NSEvent) -> Bool {
        e.modifierFlags.intersection([.command, .control, .option]).isEmpty && (e.keyCode == 51 || e.keyCode == 117)
    }
    private static func selectionNudgeDelta(for e: NSEvent) -> NSPoint? {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch e.keyCode {
        case 123: return NSPoint(x: -1, y: 0); case 124: return NSPoint(x: 1, y: 0)
        case 125: return NSPoint(x: 0, y: -1); case 126: return NSPoint(x: 0, y: 1)
        default: return nil
        }
    }
}

final class CaretSpacedFieldEditor: NSTextView {
    static func caretXShift(text: String, selectedRange: NSRange, hasMarkedText: Bool) -> CGFloat {
        guard !text.isEmpty, !hasMarkedText, selectedRange.length == 0,
              selectedRange.location == (text as NSString).length else { return 0 }
        return EditableTextField.caretTrailingGap
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var r = rect
        r.origin.x += Self.caretXShift(text: string, selectedRange: selectedRange(), hasMarkedText: hasMarkedText())
        super.drawInsertionPoint(in: r, color: color, turnedOn: flag)
    }

    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        // Expand dirty rect past the shifted caret so blink-off always erases cleanly.
        var expanded = rect
        expanded.size.width += EditableTextField.caretTrailingGap + 2
        super.setNeedsDisplay(expanded, avoidAdditionalLayout: flag)
    }
}

private final class EditableTextFieldCell: NSTextFieldCell {
    private lazy var customEditor: CaretSpacedFieldEditor = {
        let tv = CaretSpacedFieldEditor(frame: .zero)
        tv.isFieldEditor = true
        tv.isEditable = true; tv.isSelectable = true; tv.isRichText = false
        tv.allowsUndo = true; tv.importsGraphics = false; tv.usesFontPanel = false
        tv.drawsBackground = false; tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = EditableTextField.lineFragmentPadding
        return tv
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        customEditor.textContainer?.lineFragmentPadding = EditableTextField.lineFragmentPadding
        return customEditor
    }
}

final class EditableTextField: NSTextField, NSTextFieldDelegate {
    static let lineFragmentPadding: CGFloat = 2
    static let caretTrailingGap: CGFloat = 2.5

    override class var cellClass: AnyClass? {
        get { EditableTextFieldCell.self }
        set {}
    }

    var onCommit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onChange: (() -> Void)?
    var hasStroke = false
    var annotationFontName: String?
    var annotationColor: NSColor = EditorStyleDefaults.primaryColor { didSet { updateAppearance(); onChange?() } }
    var hasCallout = false { didSet { updateAppearance(); onChange?() } }
    var calloutTip: NSPoint? { didSet { onChange?() } }
    var secondCalloutTip: NSPoint? { didSet { onChange?() } }
    var rotation: CGFloat = 0

    var annotationOrigin: NSPoint {
        hasCallout
            ? NSPoint(x: frame.minX + TextAnnotation.calloutHorizontalPadding, y: frame.minY + TextAnnotation.calloutVerticalPadding)
            : NSPoint(x: frame.minX + Self.lineFragmentPadding, y: frame.minY)
    }

    private var didFinish = false, wasCanceled = false
    private var textStorageObserver: NSObjectProtocol?
    private var sizeUpdateGen: UInt = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false; isBezeled = false; drawsBackground = false; backgroundColor = .clear; focusRingType = .none
        delegate = self; cell?.usesSingleLineMode = false; cell?.wraps = false; cell?.isScrollable = false; maximumNumberOfLines = 0
        target = self; action = #selector(commitFromAction); stringValue = ""; placeholderString = ""
        wantsLayer = true
        layer?.borderWidth = 0; layer?.cornerRadius = 0; layer?.backgroundColor = NSColor.clear.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { stopObserving() }

    private func updateAppearance() {
        textColor = hasCallout ? TextAnnotation.contrastingTextColor(for: annotationColor) : annotationColor
        layer?.backgroundColor = (hasCallout ? annotationColor : NSColor.clear).cgColor
        layer?.cornerRadius = hasCallout ? TextAnnotation.calloutCornerRadius : 0
        if let tv = currentEditor() as? NSTextView {
            tv.insertionPointColor = textColor ?? annotationColor
        }
    }

    @objc private func commitFromAction() { commit() }
    func commit() {
        guard !didFinish else { return }
        didFinish = true; let t = liveText; stopObserving(); onCommit?(t)
    }
    func cancel() {
        guard !didFinish else { return }
        didFinish = true; stopObserving(); onCancel?()
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let tv = currentEditor() as? NSTextView, let ts = tv.textStorage else { return }
        tv.insertionPointColor = textColor ?? annotationColor
        stopObserving()
        textStorageObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: ts, queue: .main) { [weak self, weak tv] _ in
            guard let self, let tv else { return }
            self.sizeUpdateGen &+= 1; let gen = self.sizeUpdateGen; let txt = tv.string
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.didFinish, gen == self.sizeUpdateGen else { return }
                self.sizeToFitText(using: txt)
            }
        }
    }
    func controlTextDidChange(_ obj: Notification) { sizeToFitText() }
    func controlTextDidEndEditing(_ obj: Notification) {
        stopObserving(); guard !didFinish else { return }
        wasCanceled ? cancel() : commit()
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { wasCanceled = true; window?.makeFirstResponder(nil); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift) == true {
                textView.insertText("\n", replacementRange: textView.selectedRange()); stringValue = textView.string; sizeToFitText()
            } else { window?.makeFirstResponder(nil) }
            return true
        }
        if sel == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) || sel == #selector(NSResponder.insertLineBreak(_:)) {
            textView.insertText("\n", replacementRange: textView.selectedRange()); stringValue = textView.string; sizeToFitText(); return true
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === currentEditor(), let chars = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command {
            switch chars {
            case "a": currentEditor()?.selectAll(nil); return true
            case "c": currentEditor()?.copy(nil); return true
            case "v": currentEditor()?.paste(nil); return true
            case "x": currentEditor()?.cut(nil); return true
            case "z": if let u = currentEditor()?.undoManager, u.canUndo { u.undo(); return true }
            default: break
            }
        } else if mods == [.command, .shift], chars == "z", let u = currentEditor()?.undoManager, u.canRedo {
            u.redo(); return true
        }
        return super.performKeyEquivalent(with: event)
    }

    var liveText: String { (currentEditor() as? NSTextView)?.string ?? stringValue }
    func sizeToFitText() { sizeToFitText(using: liveText) }
    private func sizeToFitText(using text: String) {
        guard let font else { return }
        let cs = TextAnnotation.editorSize(for: text, font: font)
        let sz = hasCallout ? NSSize(width: cs.width + TextAnnotation.calloutHorizontalPadding * 2, height: cs.height + TextAnnotation.calloutVerticalPadding * 2) : cs
        let next = NSRect(x: frame.minX, y: frame.maxY - sz.height, width: sz.width, height: sz.height)
        if next != frame { frame = next }
        onChange?()
    }
    private func stopObserving() {
        sizeUpdateGen &+= 1
        if let o = textStorageObserver { NotificationCenter.default.removeObserver(o); textStorageObserver = nil }
    }
}
