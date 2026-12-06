import AppKit
import QuartzCore

final class OverlayWindowController {
    enum PresetSource { case pin, fullScreen }
    enum PostCaptureAction {
        case edit, quickPin
        var cursorChipText: String { self == .edit ? L10n.dragToScreenshot : L10n.dragToQuickPin }
    }

    private struct PendingSelection {
        let rect: NSRect; let screenRect: NSRect; let captureRect: CGRect; let screen: NSScreen
        let selectionView: SelectionView; let displayID: CGDirectDisplayID; let isWindowSelection: Bool
    }

    private var windows: [NSWindow] = []
    private var chipWindow: CursorChipWindow?
    private var magnifierLensPanel: MagnifierLensPanelWindow?
    private var magnifierLensPanelFormat: MagnifierLensPanelWindow.Format = .hex
    private var eventMonitors: [Any] = []
    private var screenFramesByDisplayID: [CGDirectDisplayID: NSRect] = [:]
    private var editController: EditWindowController?
    private var activeScreen: NSScreen?
    private let windowDetector = WindowDetector()
    private var screenSnapshots: [CGDirectDisplayID: CGImage] = [:]
    private var selectionViewsByDisplayID: [CGDirectDisplayID: SelectionView] = [:]
    private var expectedSnapshotDisplayIDs = Set<CGDirectDisplayID>()
    private var failedSnapshotDisplayIDs = Set<CGDirectDisplayID>()
    private var snapshotCancellation: ScreenSnapshotCancellation?
    private var snapshotDeadline: DispatchWorkItem?
    private var snapshotCaptureFinished = false
    private var pendingSelection: PendingSelection?
    private let onComplete: (NSImage?) -> Void
    private let onRequestFocusReturn: (() -> Void)?
    private let postCaptureAction: PostCaptureAction
    private let presetImage: NSImage?
    private let presetSource: PresetSource?
    private let keepsEditorAcrossSpaces: Bool
    private var presentationScheduled = false
    private var presentationGeneration = 0
    private var sessionEnded = false
    private var discardArmedUntil: Date?
    private var cursorPopped = false
    private var cursorWasPushed = false

    func confirmFromKeyboard() { editController?.confirmFromKeyboard() }
    @discardableResult func pinFromKeyboard() -> Bool { editController?.pinFromKeyboard() ?? false }
    static func prewarmPresentationSurfaces() {}
    static func invalidateAndPrewarmPresentationSurfaces() { OverlayPanelPool.shared.evictAll() }
    func screenParametersDidChange() { if presentationScheduled, !sessionEnded, editController == nil { cancel() } }

    init(postCaptureAction: PostCaptureAction = .edit, onRequestFocusReturn: (() -> Void)? = nil, onComplete: @escaping (NSImage?) -> Void) {
        self.presetImage = nil; self.presetSource = nil; self.keepsEditorAcrossSpaces = false
        self.postCaptureAction = postCaptureAction; self.onRequestFocusReturn = onRequestFocusReturn; self.onComplete = onComplete
    }

    init(presetImage: NSImage, presetSource: PresetSource, keepsEditorAcrossSpaces: Bool = false,
         onRequestFocusReturn: (() -> Void)? = nil, onComplete: @escaping (NSImage?) -> Void) {
        self.presetImage = presetImage; self.presetSource = presetSource; self.keepsEditorAcrossSpaces = keepsEditorAcrossSpaces
        self.postCaptureAction = .edit; self.onRequestFocusReturn = onRequestFocusReturn; self.onComplete = onComplete
    }

    func activate() {
        guard !presentationScheduled else { return }
        presentationScheduled = true
        ToastWindow.dismiss()
        presentationGeneration += 1; let gen = presentationGeneration
        sessionEnded = false; screenSnapshots.removeAll(); selectionViewsByDisplayID.removeAll()
        failedSnapshotDisplayIDs.removeAll(); snapshotCaptureFinished = false; pendingSelection = nil

        let targets = NSScreen.screens.compactMap { s -> ScreenSnapshotTarget? in
            guard let id = Self.displayID(of: s) else { return nil }
            return ScreenSnapshotTarget(displayID: id, bounds: CGDisplayBounds(id), scale: s.backingScaleFactor)
        }
        expectedSnapshotDisplayIDs = Set(targets.map(\.displayID))
        if presetImage == nil {
            startWindowEnumeration(generation: gen)
            startSnapshotCapture(targets: targets, generation: gen)
            OCRService.prewarm()
            OverlayTranslationService.prewarmConnection()
        }
        presentOverlay()
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private func startSnapshotCapture(targets: [ScreenSnapshotTarget], generation gen: Int) {
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.presentationGeneration == gen, !self.sessionEnded, !self.snapshotCaptureFinished else { return }
            self.snapshotCancellation?(); self.snapshotCancellation = nil
            self.handleSnapshotEvent(.finished, generation: gen)
        }
        snapshotDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: deadline)
        snapshotCancellation = ScreenSnapshotProvider.shared.capture(targets: targets) { [weak self] ev in
            MainRunLoopScheduler.perform { self?.handleSnapshotEvent(ev, generation: gen) }
        }
    }

    private func startWindowEnumeration(generation gen: Int) {
        guard let pf = NSScreen.screens.first?.frame else { return }
        let area = pf.width * pf.height
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = WindowDetector.snapshot(primaryScreenArea: area)
            MainRunLoopScheduler.perform {
                guard let self, gen == self.presentationGeneration, !self.sessionEnded else { return }
                if case .success(let wins) = res {
                    self.windowDetector.apply(wins)
                    self.selectionViewsByDisplayID.values.forEach { $0.refreshHoverAtCurrentMouseLocation() }
                }
            }
        }
    }

    private func handleSnapshotEvent(_ event: ScreenSnapshotEvent, generation gen: Int) {
        guard gen == presentationGeneration, !sessionEnded, !snapshotCaptureFinished else { return }
        switch event {
        case .image(let id, let img):
            if let activeScreen, id != Self.displayID(of: activeScreen) { return }
            screenSnapshots[id] = img
            if magnifierLensPanel != nil { refreshMagnifierLensPanelContent() }
            if let sv = selectionViewsByDisplayID[id] { sv.setBackgroundSnapshot(cgImage: img, pointSize: sv.bounds.size) }
            if let req = pendingSelection, req.displayID == id {
                pendingSelection = nil; req.selectionView.selectionInteractionEnabled = true
                presentInitialSelection(req, preSnapshot: img)
            }
        case .failure(let id, _):
            failedSnapshotDisplayIDs.insert(id)
            if pendingSelection?.displayID == id { finishSelectionCaptureFailure() }
        case .finished:
            snapshotDeadline?.cancel(); snapshotDeadline = nil; snapshotCaptureFinished = true
            if let req = pendingSelection, screenSnapshots[req.displayID] == nil { finishSelectionCaptureFailure() }
        }
    }

    private func presentOverlay() {
        guard windows.isEmpty else { return }
        screenFramesByDisplayID.removeAll(keepingCapacity: true)
        for screen in NSScreen.screens {
            let id = Self.displayID(of: screen)
            if let id { screenFramesByDisplayID[id] = screen.frame }
            let w = OverlayPanelPool.shared.lease(for: screen)
            w.level = .screenSaver; w.isOpaque = false; w.backgroundColor = .clear
            w.ignoresMouseEvents = false; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.sharingType = OverlayPanelPool.overlaySharingType; w.acceptsMouseMovedEvents = true; w.animationBehavior = .none

            let sv = SelectionView(frame: screen.frame)
            sv.delegate = self; sv.windowDetector = windowDetector
            if let id, let snap = screenSnapshots[id] { sv.setBackgroundSnapshot(cgImage: snap, pointSize: screen.frame.size) }
            w.contentView = sv; w.initialFirstResponder = sv
            if let id { selectionViewsByDisplayID[id] = sv }
            windows.append(w)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        windows.forEach { $0.orderFrontRegardless() }
        CATransaction.commit()

        if presetImage == nil { setupMagnifierLensPanel() }
        installEventMonitors()

        if presetImage == nil {
            NSCursor.crosshair.push(); cursorWasPushed = true
            let ptr = NSEvent.mouseLocation
            let id = (NSScreen.screens.first { $0.frame.contains(ptr) } ?? NSScreen.main ?? NSScreen.screens.first).flatMap(Self.displayID(of:))
            let tv = id.flatMap { selectionViewsByDisplayID[$0] } ?? windows.compactMap { $0.contentView as? SelectionView }.first
            if let tv, let tw = tv.window { tw.makeKeyAndOrderFront(nil); tw.makeFirstResponder(tv) }
            windows.compactMap { $0.contentView as? SelectionView }.forEach { $0.refreshCursorRects() }
            NSCursor.crosshair.set(); NSApp.activate(ignoringOtherApps: true)
        } else {
            cursorPopped = true; enterPresetSelection()
        }
    }

    private func installEventMonitors() {
        let add: (Any?) -> Void = { if let m = $0 { self.eventMonitors.append(m) } }
        add(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.editController?.isTextEditing == true { return event }
            if self.toggleMagnifierFormatKey(event) || self.handleMagnifierCopyKey(event, allowsPlainC: true) { return nil }
            if let ec = self.editController,
               ec.confirmCropFromKeyboard(for: event) || ec.undoFromKeyboard(for: event) || ec.redoFromKeyboard(for: event)
                || ec.handleAnnotationClipboardShortcutFromKeyboard(for: event) || ec.nudgeSelectedAnnotationFromKeyboard(for: event)
                || ec.deleteSelectedAnnotationFromKeyboard(for: event) { return nil }
            if event.keyCode == 53 { self.cancelUnlessEditsAtRisk(); return nil }
            if HotkeyManager.eventMatchesClipboardHotkey(event) { self.editController?.confirmFromKeyboard(); return nil }
            if (event.keyCode == 36 || event.keyCode == 76),
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
               let ec = self.editController, !(event.window?.firstResponder is NSText) { ec.confirmFromKeyboard(); return nil }
            if HotkeyManager.eventMatchesFileSaveHotkey(event) { self.editController?.saveFromKeyboard(); return nil }
            if self.editController?.handleEditorShortcutFromKeyboard(for: event) == true { return nil }
            return event
        })
        add(NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.editController?.handleCanvasConfirmDoubleClick(event) == true else { return event }
            self.editController?.confirmFromKeyboard(); return nil
        })
        add(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return }
            if self.editController?.isTextEditing != true, event.keyCode == 53 { self.cancelUnlessEditsAtRisk() }
            _ = self.handleMagnifierCopyKey(event, allowsPlainC: false)
        })
        add(NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in self?.refreshMagnifierLensPanelContent(); return e })
        add(NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in self?.refreshMagnifierLensPanelContent() })
        add(NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] e in
            if self?.editController?.isTextEditing == true { return e }
            self?.cancelUnlessEditsAtRisk(); return nil
        })
        add(NSEvent.addGlobalMonitorForEvents(matching: .rightMouseDown) { [weak self] _ in
            if self?.editController?.isTextEditing != true { self?.cancelUnlessEditsAtRisk() }
        })
    }

    private func enterPresetSelection() {
        guard let presetImage,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.screens.first,
              let window = windows.first(where: { $0.screen == screen }),
              let sv = window.contentView as? SelectionView else { return }
        let vis = NSRect(x: screen.visibleFrame.minX - screen.frame.minX, y: screen.visibleFrame.minY - screen.frame.minY,
                         width: screen.visibleFrame.width, height: screen.visibleFrame.height)
        let imgSz = presetImage.size
        let ratio = (imgSz.width > 0 && imgSz.height > 0) ? min(1, max(1, floor(vis.width * 0.70)) / imgSz.width) : 1
        let canvasSz = NSSize(width: max(1, floor(imgSz.width * ratio)), height: max(1, floor(imgSz.height * ratio)))
        let viewSz = NSSize(width: canvasSz.width, height: min(canvasSz.height, max(1, floor(vis.height - 120))))
        let viewRect = NSRect(x: vis.midX - viewSz.width / 2, y: vis.midY - viewSz.height / 2, width: viewSz.width, height: viewSz.height)
        sv.updateSelectionRect(viewRect)
        if imgSz.width > 0, imgSz.height > 0 {
            let pct = min(canvasSz.width / imgSz.width, canvasSz.height / imgSz.height)
            let w = Int(round(imgSz.width)), h = Int(round(imgSz.height))
            sv.selectionSizeLabelOverride = pct < 0.999 ? "\(w) x \(h) (\(max(1, Int(round(pct * 100))))%)" : "\(w) x \(h)"
        }
        sv.selectionLocked = true; sv.selectionInteractionEnabled = true; sv.selectionAdjustmentBounds = viewRect
        selectionDidComplete(rect: viewRect, inView: sv, isWindowSelection: false, windowID: nil)
        let anchor = convertToScreenRect(viewRect, view: sv)
        let hint = presetSource == .pin ? L10n.pinEditExitHint : L10n.fullScreenEditExitHint
        ToastWindow.show(message: hint, centerAnchor: NSPoint(x: anchor.midX, y: anchor.midY), duration: 3.0)
    }

    private func cancelUnlessEditsAtRisk() {
        guard editController?.hasEditsAtRisk == true else { cancel(); return }
        if let until = discardArmedUntil, until > Date() { cancel(); return }
        discardArmedUntil = Date().addingTimeInterval(2.5)
        ToastWindow.show(message: L10n.wxConfirmDiscard, on: activeScreen, duration: 2.0)
    }

    func cancel() {
        guard !sessionEnded else { return }
        editController?.tearDown(); editController = nil
        tearDown(); onComplete(nil); onRequestFocusReturn?()
    }

    private func tearDown() {
        guard !sessionEnded else { return }
        sessionEnded = true; presentationGeneration += 1
        snapshotCancellation?(); snapshotCancellation = nil
        snapshotDeadline?.cancel(); snapshotDeadline = nil
        pendingSelection = nil; ToastWindow.dismiss()
        if cursorWasPushed, !cursorPopped { NSCursor.pop(); cursorPopped = true }
        cursorWasPushed = false
        chipWindow?.dismiss(); chipWindow = nil
        magnifierLensPanel?.dismiss(); magnifierLensPanel = nil; magnifierLensPanelFormat = .hex
        eventMonitors.forEach(NSEvent.removeMonitor); eventMonitors.removeAll()
        selectionViewsByDisplayID.values.forEach { $0.backgroundSnapshot = nil }
        windows.forEach { OverlayPanelPool.shared.recycle($0) }
        windows.removeAll(); screenSnapshots.removeAll(); selectionViewsByDisplayID.removeAll()
        expectedSnapshotDisplayIDs.removeAll(); failedSnapshotDisplayIDs.removeAll()
        snapshotCaptureFinished = false; activeScreen = nil; editController = nil
    }

    private func convertToScreenRect(_ viewRect: NSRect, view: NSView) -> NSRect {
        view.window?.convertToScreen(view.convert(viewRect, to: nil)) ?? viewRect
    }
    private func convertToCGRect(_ r: NSRect) -> CGRect {
        CGRect(x: r.origin.x, y: NSScreen.screens[0].frame.height - r.origin.y - r.height, width: r.width, height: r.height)
    }

    // MARK: - Magnifier Lens Panel

    private func setupMagnifierLensPanel() {
        guard magnifierLensPanel == nil else { return }
        let lens = MagnifierLensPanelWindow(); magnifierLensPanel = lens; magnifierLensPanelFormat = .hex
        lens.show(); refreshMagnifierLensPanelContent()
    }
    private func refreshMagnifierLensPanelContent() {
        guard let lens = magnifierLensPanel else { return }
        let loc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.minX <= loc.x && loc.x <= $0.frame.maxX && $0.frame.minY <= loc.y && loc.y <= $0.frame.maxY }),
              let id = Self.displayID(of: screen), let snap = screenSnapshots[id], let sf = screenFramesByDisplayID[id] else {
            lens.update(snapshot: nil, screenFrame: .zero, mouseLocation: loc, format: magnifierLensPanelFormat); return
        }
        lens.update(snapshot: snap, screenFrame: sf, mouseLocation: loc, format: magnifierLensPanelFormat)
    }
    private func toggleMagnifierFormatKey(_ event: NSEvent) -> Bool {
        guard magnifierLensPanel != nil, event.keyCode == 3,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        if !event.isARepeat {
            magnifierLensPanelFormat = (magnifierLensPanelFormat == .hex) ? .rgb : .hex
            magnifierLensPanel?.setFormat(magnifierLensPanelFormat)
        }
        return true
    }
    private func handleMagnifierCopyKey(_ event: NSEvent, allowsPlainC: Bool) -> Bool {
        guard let lens = magnifierLensPanel, event.keyCode == 8 else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard mods == .command || (allowsPlainC && mods.isEmpty && !event.modifierFlags.contains(.shift)),
              let sample = lens.currentSample else { return false }
        let hex = String(format: "#%02X%02X%02X", sample.r, sample.g, sample.b)
        let rgb = L10n.magnifierLensPanelRgbString(r: sample.r, g: sample.g, b: sample.b)
        let value = magnifierLensPanelFormat == .hex ? hex : rgb
        if magnifierLensPanelFormat == .hex { ClipboardManager.copyColorToClipboard(hex: hex) }
        else { ClipboardManager.copyToClipboard(text: rgb) }
        ToastWindow.show(message: L10n.colorCopied(value), on: NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)
        return true
    }
}

extension OverlayWindowController: SelectionViewDelegate {
    func selectionDidStart(reason: SelectionStartReason) {
        chipWindow?.dismiss(); chipWindow = nil
        windows.forEach { ($0.contentView as? SelectionView)?.dismissHoverHighlight() }
        if reason == .newSelection, magnifierLensPanel == nil, presetImage == nil { setupMagnifierLensPanel() }
    }
    func selectionDidDoubleClickInsideSelection(inView view: NSView) { confirmFromKeyboard() }

    func selectionDidComplete(rect: NSRect, inView view: NSView, isWindowSelection: Bool, windowID: CGWindowID?) {
        magnifierLensPanel?.dismiss(); magnifierLensPanel = nil
        guard let window = view.window, let screen = window.screen, let sv = view as? SelectionView else { cancel(); return }
        activeScreen = screen
        let screenRect = convertToScreenRect(rect, view: view), cgRect = convertToCGRect(screenRect)
        if editController != nil {
            editController?.isWindowCapture = false
            editController?.updateLayout(selectionRect: screenRect, selectionViewRect: rect, captureRect: cgRect); return
        }
        guard !sessionEnded else { return }
        for case let s as SelectionView in windows.compactMap(\.contentView) { s.selectionLocked = true }
        windows.filter { $0 != window }.forEach { $0.orderOut(nil) }
        if cursorWasPushed, !cursorPopped { NSCursor.pop(); cursorPopped = true }
        guard let id = Self.displayID(of: screen) else { finishSelectionCaptureFailure(); return }
        screenSnapshots = screenSnapshots.filter { $0.key == id }
        for (otherID, otherView) in selectionViewsByDisplayID where otherID != id {
            otherView.backgroundSnapshot = nil
        }
        let req = PendingSelection(rect: rect, screenRect: screenRect, captureRect: cgRect, screen: screen,
                                   selectionView: sv, displayID: id, isWindowSelection: isWindowSelection)
        guard presetImage == nil else { presentInitialSelection(req, preSnapshot: nil); return }
        if let snap = screenSnapshots[id] { presentInitialSelection(req, preSnapshot: snap); return }
        guard expectedSnapshotDisplayIDs.contains(id), !failedSnapshotDisplayIDs.contains(id), !snapshotCaptureFinished else {
            finishSelectionCaptureFailure(); return
        }
        sv.selectionInteractionEnabled = false; pendingSelection = req
    }

    private func presentInitialSelection(_ req: PendingSelection, preSnapshot: CGImage?) {
        guard !sessionEnded else { return }
        let wb: NSImage? = req.isWindowSelection
            ? preSnapshot.flatMap { ScreenCapturer.crop(from: $0, captureRect: req.captureRect, screen: req.screen) }
                .map { WindowEffects.roundedCorners($0) }
            : nil
        if postCaptureAction == .quickPin {
            let img = wb ?? preSnapshot.flatMap { ScreenCapturer.crop(from: $0, captureRect: req.captureRect, screen: req.screen) }
            tearDown(); onComplete(nil)
            if let img { PinLauncher.pin(image: img, at: req.screenRect.origin) }
            else { ToastWindow.show(message: L10n.fullScreenScreenshotFailed) }
            return
        }
        editController = EditWindowController(
            captureRect: req.captureRect, screen: req.screen, selectionRect: req.screenRect, selectionViewRect: req.rect,
            hostSelectionView: req.selectionView, preSnapshot: preSnapshot, overrideBaseImage: presetImage,
            windowBaseImage: wb, isWindowCapture: req.isWindowSelection && wb != nil,
            onRequestFocusReturn: onRequestFocusReturn, isLiveScreenCapture: presetImage == nil,
            keepsHostWindowAcrossSpaces: keepsEditorAcrossSpaces
        ) { [weak self] finalImage in self?.tearDown(); self?.onComplete(finalImage) }
        editController?.show()
    }

    private func finishSelectionCaptureFailure() {
        guard !sessionEnded else { return }
        tearDown(); onComplete(nil); onRequestFocusReturn?()
        ToastWindow.show(message: L10n.fullScreenScreenshotFailed)
    }

    func selectionDidChange(rect: NSRect, inView view: NSView) {
        guard view.window != nil else { return }
        editController?.isWindowCapture = false
        let sr = convertToScreenRect(rect, view: view)
        editController?.updateLayout(selectionRect: sr, selectionViewRect: rect, captureRect: convertToCGRect(sr))
    }
}
