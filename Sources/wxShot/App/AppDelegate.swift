import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?
    private var overlayController: OverlayWindowController?
    private var pendingReopenSettingsWorkItem: DispatchWorkItem?
    private var fullScreenCaptureID: UUID?
    private var fullScreenCancellation: ScreenSnapshotCancellation?
    private var fullScreenDeadline: DispatchWorkItem?
    private var captureInProgress: Bool { overlayController != nil || fullScreenCaptureID != nil }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        cancelFullScreenCapture()
        OCRService.shutdownWorker()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).contains(where: { $0 != .current }) {
            NSApp.terminate(nil); return
        }
        // Keep idle launch footprint minimal: panels, OCR worker, and network connections spin up lazily on capture.
        SettingsWindowController.shared.onMenuBarToggle = { [weak self] in self?.statusBarController?.setMenuBarVisible($0) }
        statusBarController = StatusBarController(
            onTakeScreenshot: { [weak self] in self?.handleTrigger() },
            onTakeFullScreenScreenshot: { [weak self] in self?.handleFullScreenScreenshotTrigger() },
            onOpenSettings: { SettingsWindowController.shared.showAsSettings() }
        )
        statusBarController?.setMenuBarVisible(Defaults.showMenuBar)

        for name in [Notification.Name.hotkeyDidChange, .weChatStateDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.applyHotkeyState() }
        }
        WeChatMonitor.shared.start()
        applyHotkeyState()
        // One-time silent background warmup per app build so Vision Rev 3 CPU multilingual OCR is cached (~0.3s) before first use.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { OCRService.warmRev3CacheInBackgroundIfNeeded() }

        if !Defaults.onboardingCompleted || !AppPermissions.screenRecordingGranted { OnboardingWindowController.shared.show() }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        cancelFullScreenCapture()
        overlayController?.screenParametersDidChange()
        ScreenSnapshotProvider.shared.invalidateCache()
        OverlayPanelPool.shared.evictAll()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        pendingReopenSettingsWorkItem?.cancel()
        let w = DispatchWorkItem { [weak self] in
            if let self, !self.captureInProgress, !OnboardingWindowController.shared.isVisible {
                SettingsWindowController.shared.showAsSettings()
            }
        }
        pendingReopenSettingsWorkItem = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
        return false
    }

    private func applyHotkeyState() {
        let hk = HotkeyManager.shared
        if hk.isRecording { hk.unregister(); hk.unregisterQuickPin(); hk.unregisterFullScreenScreenshot(); return }
        if WeChatMonitor.shared.shouldOwnShortcut() { hk.register { [weak self] in self?.handleTrigger() } } else { hk.unregister() }
        if Defaults.hasCustomQuickPinHotkey { hk.registerQuickPin { [weak self] in self?.handleQuickPinTrigger() } } else { hk.unregisterQuickPin() }
        if Defaults.hasCustomFullScreenScreenshotHotkey { hk.registerFullScreenScreenshot { [weak self] in self?.handleFullScreenScreenshotTrigger() } }
        else { hk.unregisterFullScreenScreenshot() }
    }

    func handleTrigger() {
        guard !captureInProgress else { return }
        guard AppPermissions.screenRecordingGranted else { OnboardingWindowController.shared.show(); return }
        startCapture()
    }

    func handleQuickPinTrigger() {
        guard !captureInProgress, AppPermissions.screenRecordingGranted else { return }
        startCapture(postCaptureAction: .quickPin)
    }

    func handleFullScreenScreenshotTrigger() {
        guard !captureInProgress else { return }
        guard AppPermissions.screenRecordingGranted else { OnboardingWindowController.shared.show(); return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen, let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            ToastWindow.show(message: L10n.fullScreenScreenshotFailed); return
        }
        let captureID = UUID()
        let restorer = SourceAppFocusRestorer.captureFrontmostApplication()
        let target = ScreenSnapshotTarget(displayID: id, bounds: CGDisplayBounds(id), scale: screen.backingScaleFactor)
        fullScreenCaptureID = captureID
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.fullScreenCaptureID == captureID else { return }
            self.cancelFullScreenCapture()
            ToastWindow.show(message: L10n.fullScreenScreenshotFailed)
        }
        fullScreenDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: deadline)
        fullScreenCancellation = ScreenSnapshotProvider.shared.capture(
            targets: [target], excludingWindowNumbers: ToastWindow.captureExcludedWindowNumbers
        ) { [weak self] event in
            MainRunLoopScheduler.perform {
                guard let self, self.fullScreenCaptureID == captureID else { return }
                self.cancelFullScreenCapture()
                guard case .image(_, let snapshot) = event,
                      let controller = ImageEditLauncher.launch(
                        generatedImage: ScreenCapturer.retinaImage(from: snapshot, pointSize: screen.frame.size),
                        source: .fullScreen, onRequestFocusReturn: { restorer.restore() },
                        onComplete: { [weak self] in self?.handleEditCompletion($0) }
                      ) else { ToastWindow.show(message: L10n.fullScreenScreenshotFailed); return }
                self.overlayController = controller
                self.applyHotkeyState()
            }
        }
    }

    private func cancelFullScreenCapture() {
        fullScreenCaptureID = nil
        fullScreenDeadline?.cancel(); fullScreenDeadline = nil
        fullScreenCancellation?(); fullScreenCancellation = nil
    }

    @discardableResult
    func handlePinnedImageEditRequest(_ image: NSImage, beforePresent: () -> Void) -> Bool {
        guard !captureInProgress else { return false }
        beforePresent()
        guard let controller = ImageEditLauncher.launch(generatedImage: image, source: .pin, keepsEditorAcrossSpaces: Defaults.pinAcrossSpaces,
                                                        onComplete: { [weak self] in self?.handleEditCompletion($0) }) else { return false }
        overlayController = controller; applyHotkeyState(); return true
    }

    private func startCapture(postCaptureAction: OverlayWindowController.PostCaptureAction = .edit) {
        guard !captureInProgress else { return }
        let restorer = SourceAppFocusRestorer.captureFrontmostApplication()
        overlayController = OverlayWindowController(
            postCaptureAction: postCaptureAction,
            onRequestFocusReturn: { restorer.restore() },
            onComplete: { [weak self] in self?.handleEditCompletion($0) }
        )
        overlayController?.activate(); applyHotkeyState()
    }

    private func handleEditCompletion(_ finalImage: NSImage?) {
        if let finalImage {
            let quality = Defaults.screenshotClipboardQuality
            if quality.usesLossyCompression { ToastWindow.show(message: L10n.screenshotQualityCompressingClipboard, duration: 600) }
            ImageOutputEncoder.encodeClipboardAsync(image: finalImage, quality: quality) { result in
                if quality.usesLossyCompression { ToastWindow.dismiss() }
                switch result {
                case .failure: ToastWindow.show(message: L10n.screenshotCompressionFailed, duration: 3.0)
                case .success(let output): ClipboardManager.copyToClipboard(imageOutput: output); ToastWindow.show()
                }
            }
        }
        overlayController = nil; applyHotkeyState()
    }
}
