import AppKit

enum ImageEditLauncher {
    static func launch(
        generatedImage image: NSImage,
        source: OverlayWindowController.PresetSource = .fullScreen,
        keepsEditorAcrossSpaces: Bool = false,
        onRequestFocusReturn: (() -> Void)? = nil,
        onComplete: @escaping (NSImage?) -> Void
    ) -> OverlayWindowController? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let controller = OverlayWindowController(
            presetImage: image, presetSource: source, keepsEditorAcrossSpaces: keepsEditorAcrossSpaces,
            onRequestFocusReturn: onRequestFocusReturn, onComplete: onComplete
        )
        controller.activate()
        return controller
    }
}
