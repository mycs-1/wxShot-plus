import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?
    private var overlayController: OverlayWindowController?
    private var pendingReopenSettingsWorkItem: DispatchWorkItem?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { OCRService.shutdownWorker() }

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
        overlayController?.screenParametersDidChange()
        ScreenSnapshotProvider.shared.invalidateCache()
        OverlayPanelPool.shared.evictAll()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        pendingReopenSettingsWorkItem?.cancel()
        let w = DispatchWorkItem { [weak self] in
            if let self, self.overlayController == nil, !OnboardingWindowController.shared.isVisible {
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
        guard overlayController == nil else { return }
        guard AppPermissions.screenRecordingGranted else { OnboardingWindowController.shared.show(); return }
        startCapture()
    }

    func handleQuickPinTrigger() {
        guard overlayController == nil, AppPermissions.screenRecordingGranted else { return }
        startCapture(postCaptureAction: .quickPin)
    }

    func handleFullScreenScreenshotTrigger() {
        guard overlayController == nil else { return }
        guard AppPermissions.screenRecordingGranted else { OnboardingWindowController.shared.show(); return }
        let restorer = SourceAppFocusRestorer.captureFrontmostApplication()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen, let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let image = ScreenCapturer.capture(rect: CGDisplayBounds(id), screen: screen),
              let controller = ImageEditLauncher.launch(generatedImage: image, source: .fullScreen,
                                                        onRequestFocusReturn: { restorer.restore() },
                                                        onComplete: { [weak self] in self?.handleEditCompletion($0) })
        else { ToastWindow.show(message: L10n.fullScreenScreenshotFailed); return }
        overlayController = controller; applyHotkeyState()
    }

    @discardableResult
    func handlePinnedImageEditRequest(_ image: NSImage, beforePresent: () -> Void) -> Bool {
        guard overlayController == nil else { return false }
        beforePresent()
        guard let controller = ImageEditLauncher.launch(generatedImage: image, source: .pin, keepsEditorAcrossSpaces: Defaults.pinAcrossSpaces,
                                                        onComplete: { [weak self] in self?.handleEditCompletion($0) }) else { return false }
        overlayController = controller; applyHotkeyState(); return true
    }

    private func startCapture(postCaptureAction: OverlayWindowController.PostCaptureAction = .edit) {
        guard overlayController == nil else { return }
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
