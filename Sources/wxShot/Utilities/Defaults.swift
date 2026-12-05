import Foundation

enum AppLanguage: String, CaseIterable {
    case zh, en
    var lprojName: String { self == .zh ? "zh-Hans" : "en" }
    var displayName: String { self == .zh ? "简体中文" : "English" }
    static var systemDefault: AppLanguage {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? .zh : .en
    }
}

extension Notification.Name {
    static let languageDidChange = Notification.Name("wxshot.languageDidChange")
    static let hotkeyDidChange = Notification.Name("wxshot.hotkeyDidChange")
    static let editorShortcutsDidChange = Notification.Name("wxshot.editorShortcutsDidChange")
}

enum L10n {
    static var lang: AppLanguage { Defaults.language }
    private static func s(_ key: String) -> String { Localizer.string(key) }

    static var showMenuBarIcon: String { s("showMenuBarIcon") }
    static var permissionsHeader: String { s("permissionsHeader") }
    static var launchAtLogin: String { s("launchAtLogin") }
    static var screenshotQualityOriginal: String { s("screenshotQualityOriginal") }
    static var screenshotQualityOriginalHint: String { s("screenshotQualityOriginalHint") }
    static var screenshotQualityCompressed: String { s("screenshotQualityCompressed") }
    static var screenshotQualityCompressedHint: String { s("screenshotQualityCompressedHint") }
    static var screenshotQualityCompressingSave: String { s("screenshotQualityCompressingSave") }
    static var screenshotQualityCompressingClipboard: String { s("screenshotQualityCompressingClipboard") }
    static var screenshotCompressionFailed: String { s("screenshotCompressionFailed") }

    static var shortcutSet: String { s("shortcutSet") }
    static var shortcutCancel: String { s("shortcutCancel") }
    static var shortcutWaiting: String { s("shortcutWaiting") }
    static var shortcutNeedsModifierTitle: String { s("shortcutNeedsModifierTitle") }
    static var shortcutNeedsModifier: String { s("shortcutNeedsModifier") }
    static var shortcutRestore: String { s("shortcutRestore") }
    static func magnifierLensPanelRgbString(r: Int, g: Int, b: Int) -> String {
        String(format: s("magnifierLensPanelRgbString"), r, g, b)
    }
    static var clipboardShortcutHint: String { s("clipboardShortcutHint") }
    static var clipboardShortcutDefaultDisplay: String { s("clipboardShortcutDefaultDisplay") }

    static var shortcutConflictTitle: String { s("shortcutConflictTitle") }
    static var shortcutConflictScreenshot: String { s("shortcutConflictScreenshot") }
    static var shortcutConflictQuickPin: String { s("shortcutConflictQuickPin") }
    static var shortcutConflictClipboard: String { s("shortcutConflictClipboard") }
    static var shortcutConflictFileSave: String { s("shortcutConflictFileSave") }
    static var shortcutConflictFullScreenScreenshot: String { s("shortcutConflictFullScreenScreenshot") }

    static var takeScreenshot: String { s("takeScreenshot") }
    static var takeFullScreenScreenshot: String { s("takeFullScreenScreenshot") }
    static var settings: String { s("settings") }
    static var quitApp: String { s("quitApp") }

    static var dragToScreenshot: String { s("dragToScreenshot") }
    static var dragToQuickPin: String { s("dragToQuickPin") }
    static var dragToScreenshotAspectFree: String { s("dragToScreenshotAspectFree") }
    static func dragToScreenshotAspect(_ ratio: String) -> String { String(format: s("dragToScreenshotAspect"), ratio) }
    static var dragToTextRecognition: String { s("dragToTextRecognition") }
    static var dragToCopyImageText: String { s("dragToCopyImageText") }

    static var copiedToClipboard: String { s("copiedToClipboard") }
    static var cropLongScreenshotHint: String { s("cropLongScreenshotHint") }
    static var scrollCaptureManualHint: String { s("scrollCaptureManualHint") }
    static var finderEditExitHint: String { s("finderEditExitHint") }
    static var clipboardEditExitHint: String { s("clipboardEditExitHint") }
    static var pinEditExitHint: String { s("pinEditExitHint") }
    static var fullScreenEditExitHint: String { s("fullScreenEditExitHint") }
    static var editSuspendedToast: String { s("editSuspendedToast") }
    static var editSuspendedResumeToast: String { s("editSuspendedResumeToast") }
    static var fullScreenScreenshotFailed: String { s("fullScreenScreenshotFailed") }
    static var mergeEditExitHint: String { s("mergeEditExitHint") }
    static func screenshotSaved(to path: String) -> String { String(format: s("screenshotSaved"), path) }
    static func screenshotSaveFailed(_ message: String) -> String { String(format: s("screenshotSaveFailed"), message) }
    static func colorCopied(_ hex: String) -> String { String(format: s("colorCopied"), hex) }

    static var tipRectangle: String { s("tipRectangle") }
    static var tipEllipse: String { s("tipEllipse") }
    static var tipArrow: String { s("tipArrow") }
    static var tipLine: String { s("tipLine") }
    static var tipPen: String { s("tipPen") }
    static var tipMarker: String { s("tipMarker") }
    static var tipSpotlight: String { s("tipSpotlight") }
    static var tipMosaic: String { s("tipMosaic") }
    static var mosaicGranularity: String { s("mosaicGranularity") }
    static var mosaicBlur: String { s("mosaicBlur") }
    static var mosaicBlurAmount: String { s("mosaicBlurAmount") }
    static var tipEraser: String { s("tipEraser") }
    static var tipMagnifier: String { s("tipMagnifier") }
    static var tipNumbered: String { s("tipNumbered") }
    static var tipText: String { s("tipText") }
    static var tipEmoji: String { s("tipEmoji") }
    static var tipInsertImage: String { s("tipInsertImage") }
    static var tipUndo: String { s("tipUndo") }
    static var tipRedo: String { s("tipRedo") }
    static var tipScrollCapture: String { s("tipScrollCapture") }
    static var tipRotate: String { s("tipRotate") }
    static var tipOCR: String { s("tipOCR") }
    static var tipScreenshotTranslate: String { s("tipScreenshotTranslate") }
    static var tipSave: String { s("tipSave") }
    static var tipPin: String { s("tipPin") }
    static var windowCapturePreparing: String { s("windowCapturePreparing") }
    static var tipCancel: String { s("tipCancel") }
    static var tipConfirm: String { s("tipConfirm") }

    static var textFontSystemDefault: String { s("textFontSystemDefault") }
    static var insertImageFromClipboard: String { s("insertImageFromClipboard") }
    static var insertImageFromFile: String { s("insertImageFromFile") }
    static var insertImageChooseFile: String { s("insertImageChooseFile") }
    static var insertImageNoClipboardImage: String { s("insertImageNoClipboardImage") }
    static var settingsTabShortcuts: String { s("settingsTabShortcuts") }
    static var toolbarSettingsShortcutHint: String { s("toolbarSettingsShortcutHint") }
    static var editorShortcutSelect: String { s("editorShortcutSelect") }
    static var editorShortcutShapeFill: String { s("editorShortcutShapeFill") }
    static func editorShortcutConflict(_ action: String) -> String { String(format: s("editorShortcutConflict"), action) }
    static var editorShortcutReserved: String { s("editorShortcutReserved") }

    static var ocrTextHeader: String { s("ocrTextHeader") }
    static var ocrRecognizing: String { s("ocrRecognizing") }
    static var ocrNoText: String { s("ocrNoText") }
    static var ocrCopy: String { s("ocrCopy") }
    static var ocrCopied: String { s("ocrCopied") }
    static var ocrTranslateFailedPrefix: String { s("ocrTranslateFailedPrefix") }
    static var copyImageTextCopying: String { s("copyImageTextCopying") }
    static var copyImageTextCopied: String { s("copyImageTextCopied") }
    static var copyImageTextNoText: String { s("copyImageTextNoText") }
}

struct Defaults {
    static var defaults: UserDefaults { UserDefaults.standard }

    private static func bool(_ key: String, default fallback: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }
    private static func clamped(_ value: Double, _ lo: Double, _ hi: Double, default fallback: Double) -> Double {
        value.isFinite ? min(max(value, lo), hi) : fallback
    }

    static var screenshotHotkeyKeyCode: Int {
        get { defaults.integer(forKey: "screenshotHotkeyKeyCode") }
        set { defaults.set(newValue, forKey: "screenshotHotkeyKeyCode") }
    }
    static var screenshotHotkeyModifiers: Int {
        get { defaults.integer(forKey: "screenshotHotkeyModifiers") }
        set { defaults.set(newValue, forKey: "screenshotHotkeyModifiers") }
    }
    static var hasCustomScreenshotHotkey: Bool { defaults.object(forKey: "screenshotHotkeyKeyCode") != nil }
    static func clearScreenshotHotkey() {
        defaults.removeObject(forKey: "screenshotHotkeyKeyCode")
        defaults.removeObject(forKey: "screenshotHotkeyModifiers")
    }

    static let selectionAspectRatioPresets: [CGFloat] = [1.0, 2.35, 3.0, 1.5, 4.0 / 3.0, 9.0 / 16.0, 16.0 / 9.0]
    static var selectionAspectRatio: Double {
        get { let r = defaults.double(forKey: "selectionAspectRatio"); return r > 0 && r.isFinite ? r : 0 }
        set {
            guard newValue > 0, newValue.isFinite else { clearSelectionAspectRatio(); return }
            defaults.set(newValue, forKey: "selectionAspectRatio")
        }
    }
    static var hasSelectionAspectRatio: Bool { defaults.object(forKey: "selectionAspectRatio") != nil && selectionAspectRatio > 0 }
    static func clearSelectionAspectRatio() { defaults.removeObject(forKey: "selectionAspectRatio") }

    static var quickPinHotkeyKeyCode: Int {
        get { defaults.integer(forKey: "quickPinHotkeyKeyCode") }
        set { defaults.set(newValue, forKey: "quickPinHotkeyKeyCode") }
    }
    static var quickPinHotkeyModifiers: Int {
        get { defaults.integer(forKey: "quickPinHotkeyModifiers") }
        set { defaults.set(newValue, forKey: "quickPinHotkeyModifiers") }
    }
    static var hasCustomQuickPinHotkey: Bool { defaults.object(forKey: "quickPinHotkeyKeyCode") != nil }

    static var fullScreenScreenshotHotkeyKeyCode: Int {
        get { defaults.integer(forKey: "fullScreenScreenshotHotkeyKeyCode") }
        set { defaults.set(newValue, forKey: "fullScreenScreenshotHotkeyKeyCode") }
    }
    static var fullScreenScreenshotHotkeyModifiers: Int {
        get { defaults.integer(forKey: "fullScreenScreenshotHotkeyModifiers") }
        set { defaults.set(newValue, forKey: "fullScreenScreenshotHotkeyModifiers") }
    }
    static var hasCustomFullScreenScreenshotHotkey: Bool { defaults.object(forKey: "fullScreenScreenshotHotkeyKeyCode") != nil }

    static var askSaveLocation: Bool {
        get { bool("askSaveLocation", default: true) }
        set { defaults.set(newValue, forKey: "askSaveLocation") }
    }
    static var autoRevealSavedFiles: Bool {
        get { bool("autoRevealSavedFiles", default: true) }
        set { defaults.set(newValue, forKey: "autoRevealSavedFiles") }
    }
    static var screenshotSaveDirectory: URL {
        get {
            let trimmed = (defaults.string(forKey: "screenshotSaveDirectory") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
            return docs.appendingPathComponent("screenshots", isDirectory: true).standardizedFileURL
        }
        set { defaults.set(newValue.standardizedFileURL.path, forKey: "screenshotSaveDirectory") }
    }

    private static func quality(_ key: String) -> ScreenshotImageQuality {
        guard let raw = defaults.string(forKey: key) else { return .defaultValue }
        return (raw == "balanced" || raw == "compact") ? .compressed : (ScreenshotImageQuality(rawValue: raw) ?? .defaultValue)
    }
    static var screenshotSaveQuality: ScreenshotImageQuality {
        get { quality("screenshotSaveQuality") }
        set { defaults.set(newValue.rawValue, forKey: "screenshotSaveQuality") }
    }
    static var screenshotClipboardQuality: ScreenshotImageQuality {
        get { quality("screenshotClipboardQuality") }
        set { defaults.set(newValue.rawValue, forKey: "screenshotClipboardQuality") }
    }

    private static func migrateClipboardHotkeyIfNeeded() {
        guard !defaults.bool(forKey: "clipboardHotkeyMigrated") else { return }
        defaults.set(true, forKey: "clipboardHotkeyMigrated")
        guard defaults.object(forKey: "saveHotkeyKeyCode") != nil,
              defaults.object(forKey: "clipboardHotkeyKeyCode") == nil else { return }
        defaults.set(defaults.integer(forKey: "saveHotkeyKeyCode"), forKey: "clipboardHotkeyKeyCode")
        defaults.set(defaults.integer(forKey: "saveHotkeyModifiers"), forKey: "clipboardHotkeyModifiers")
        defaults.removeObject(forKey: "saveHotkeyKeyCode")
        defaults.removeObject(forKey: "saveHotkeyModifiers")
    }
    static var clipboardHotkeyKeyCode: Int {
        get { migrateClipboardHotkeyIfNeeded(); return defaults.integer(forKey: "clipboardHotkeyKeyCode") }
        set { defaults.set(newValue, forKey: "clipboardHotkeyKeyCode") }
    }
    static var clipboardHotkeyModifiers: Int {
        get { migrateClipboardHotkeyIfNeeded(); return defaults.integer(forKey: "clipboardHotkeyModifiers") }
        set { defaults.set(newValue, forKey: "clipboardHotkeyModifiers") }
    }
    static var hasCustomClipboardHotkey: Bool {
        migrateClipboardHotkeyIfNeeded()
        return defaults.object(forKey: "clipboardHotkeyKeyCode") != nil
    }
    static func clearClipboardHotkey() {
        defaults.removeObject(forKey: "clipboardHotkeyKeyCode")
        defaults.removeObject(forKey: "clipboardHotkeyModifiers")
    }

    static var fileSaveHotkeyKeyCode: Int {
        get { defaults.integer(forKey: "fileSaveHotkeyKeyCode") }
        set { defaults.set(newValue, forKey: "fileSaveHotkeyKeyCode") }
    }
    static var fileSaveHotkeyModifiers: Int {
        get { defaults.integer(forKey: "fileSaveHotkeyModifiers") }
        set { defaults.set(newValue, forKey: "fileSaveHotkeyModifiers") }
    }
    static var hasCustomFileSaveHotkey: Bool { defaults.object(forKey: "fileSaveHotkeyKeyCode") != nil }
    static func clearFileSaveHotkey() {
        defaults.removeObject(forKey: "fileSaveHotkeyKeyCode")
        defaults.removeObject(forKey: "fileSaveHotkeyModifiers")
    }

    static let editorLineWidthMin: Double = 1
    static let editorLineWidthMax: Double = 16
    static let markerLineWidthMax: Double = 10
    static let numberSizeMin: Double = 1
    static let numberSizeDefault: Double = 5
    static let numberSizeMax: Double = 25
    static let mosaicBlockSizeMin: Double = 4
    static let mosaicBlockSizeMax: Double = 48
    static let mosaicBlurRadiusMin: Double = 1
    static let mosaicBlurRadiusMax: Double = 48
    static let textFontSizeMin: Double = 10
    static let textFontSizeMax: Double = 100

    private static func normalizedHex(_ hex: String?) -> String? {
        guard var t = hex?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else { return nil }
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6, UInt32(t, radix: 16) != nil else { return nil }
        return "#\(t)"
    }

    static var lastEditorColorHex: String? {
        get { normalizedHex(defaults.string(forKey: "lastEditorColorHex")) }
        set {
            if let v = normalizedHex(newValue) { defaults.set(v, forKey: "lastEditorColorHex") }
            else { defaults.removeObject(forKey: "lastEditorColorHex") }
        }
    }
    static var lastEditorLineWidth: Double {
        get { defaults.object(forKey: "lastEditorLineWidth") == nil ? 4 : clamped(defaults.double(forKey: "lastEditorLineWidth"), editorLineWidthMin, editorLineWidthMax, default: 4) }
        set { defaults.set(clamped(newValue, editorLineWidthMin, editorLineWidthMax, default: 4), forKey: "lastEditorLineWidth") }
    }
    static var lastNumberSize: Double {
        get { defaults.object(forKey: "lastNumberSize") == nil ? numberSizeDefault : clamped(defaults.double(forKey: "lastNumberSize"), numberSizeMin, numberSizeMax, default: numberSizeDefault) }
        set { defaults.set(clamped(newValue, numberSizeMin, numberSizeMax, default: numberSizeDefault), forKey: "lastNumberSize") }
    }
    static var lastMarkerColorHex: String? {
        get { normalizedHex(defaults.string(forKey: "lastMarkerColorHex")) }
        set {
            if let v = normalizedHex(newValue) { defaults.set(v, forKey: "lastMarkerColorHex") }
            else { defaults.removeObject(forKey: "lastMarkerColorHex") }
        }
    }
    static var lastMarkerLineWidth: Double {
        get { defaults.object(forKey: "lastMarkerLineWidth") == nil ? 5 : clamped(defaults.double(forKey: "lastMarkerLineWidth"), editorLineWidthMin, markerLineWidthMax, default: 5) }
        set { defaults.set(clamped(newValue, editorLineWidthMin, markerLineWidthMax, default: 5), forKey: "lastMarkerLineWidth") }
    }
    static var mosaicBlockSize: Double {
        get { let v = defaults.double(forKey: "mosaicBlockSize"); return v > 0 ? clamped(v, mosaicBlockSizeMin, mosaicBlockSizeMax, default: 12) : 12 }
        set { defaults.set(clamped(newValue, mosaicBlockSizeMin, mosaicBlockSizeMax, default: 12), forKey: "mosaicBlockSize") }
    }
    static var mosaicStyle: MosaicStyle {
        get { MosaicStyle(rawValue: defaults.string(forKey: "mosaicStyle") ?? "") ?? .blur }
        set { defaults.set(newValue.rawValue, forKey: "mosaicStyle") }
    }
    static var mosaicBlurRadius: Double {
        get { defaults.object(forKey: "mosaicBlurRadius") == nil ? 12 : normalizedMosaicBlurRadius(defaults.double(forKey: "mosaicBlurRadius")) }
        set { defaults.set(normalizedMosaicBlurRadius(newValue), forKey: "mosaicBlurRadius") }
    }
    static func normalizedMosaicBlurRadius(_ value: Double) -> Double {
        clamped(value, mosaicBlurRadiusMin, mosaicBlurRadiusMax, default: 12)
    }
    static var lastTextFontSize: Double {
        get { defaults.object(forKey: "lastTextFontSize") == nil ? 20 : clamped(defaults.double(forKey: "lastTextFontSize"), textFontSizeMin, textFontSizeMax, default: 20) }
        set { defaults.set(clamped(newValue, textFontSizeMin, textFontSizeMax, default: 20), forKey: "lastTextFontSize") }
    }
    static var textFontName: String? {
        get {
            guard let name = defaults.string(forKey: "textFontName"), !name.isEmpty else { return nil }
            return FontCatalog.isInstalled(name) ? name : nil
        }
        set {
            if let v = newValue, !v.isEmpty { defaults.set(v, forKey: "textFontName") }
            else { defaults.removeObject(forKey: "textFontName") }
        }
    }
    static var lastTextStroke: Bool {
        get { defaults.bool(forKey: "lastTextStroke") }
        set { defaults.set(newValue, forKey: "lastTextStroke") }
    }
    static var lastTextCallout: Bool {
        get { defaults.bool(forKey: "lastTextCallout") }
        set { defaults.set(newValue, forKey: "lastTextCallout") }
    }
    static var lastShapeFillMode: ShapeFillMode {
        get {
            if let raw = defaults.string(forKey: "lastShapeFillMode"), let m = ShapeFillMode(rawValue: raw) { return m }
            return defaults.bool(forKey: "lastShapeFill") ? .opaque : .none
        }
        set {
            defaults.set(newValue.rawValue, forKey: "lastShapeFillMode")
            defaults.set(newValue.isFilled, forKey: "lastShapeFill")
        }
    }
    static var lastShapeStrokeStyle: ShapeStrokeStyle {
        get { ShapeStrokeStyle(rawValue: defaults.string(forKey: "lastShapeStrokeStyle") ?? "") ?? .standard }
        set { defaults.set(newValue.rawValue, forKey: "lastShapeStrokeStyle") }
    }
    static var lastArrowStyle: ArrowStyle {
        get { ArrowStyle(rawValue: defaults.string(forKey: "lastArrowStyle") ?? "") ?? .tapered }
        set { defaults.set(newValue.rawValue, forKey: "lastArrowStyle") }
    }
    static var recentEmojis: [String] {
        get { normalizedEmojis(defaults.stringArray(forKey: "recentEmojis") ?? []) }
        set {
            let list = normalizedEmojis(newValue)
            if list.isEmpty { defaults.removeObject(forKey: "recentEmojis") }
            else { defaults.set(list, forKey: "recentEmojis") }
        }
    }
    private static func normalizedEmojis(_ values: [String]) -> [String] {
        var out: [String] = []
        for v in values {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, !out.contains(t) { out.append(t); if out.count == 10 { break } }
        }
        return out
    }

    static var showMenuBar: Bool {
        get { bool("showMenuBar", default: true) }
        set { defaults.set(newValue, forKey: "showMenuBar") }
    }
    static var pinAcrossSpaces: Bool {
        get { defaults.bool(forKey: "pinAcrossSpaces") }
        set { defaults.set(newValue, forKey: "pinAcrossSpaces") }
    }
    static var windowShadowEnabled: Bool {
        get { bool("windowShadowEnabled", default: false) }
        set { defaults.set(newValue, forKey: "windowShadowEnabled") }
    }
    static var windowShadowSize: Double {
        get { defaults.object(forKey: "windowShadowSize") == nil ? 22 : clamped(defaults.double(forKey: "windowShadowSize"), 6, 60, default: 22) }
        set { defaults.set(clamped(newValue, 6, 60, default: 22), forKey: "windowShadowSize") }
    }
    static var language: AppLanguage {
        get { AppLanguage(rawValue: defaults.string(forKey: "appLanguage") ?? "") ?? .systemDefault }
        set {
            let old = language
            defaults.set(newValue.rawValue, forKey: "appLanguage")
            if newValue != old { NotificationCenter.default.post(name: .languageDidChange, object: nil) }
        }
    }
}
