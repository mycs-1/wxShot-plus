import AppKit

enum ToolbarItemID: String, CaseIterable {
    case rectangle, ellipse, arrow, line, pen, marker, spotlight, mosaic
    case eraser, magnifier, numbered, text, emoji, insertImage
    case undo, redo, scrollCapture, rotate, ocr, screenshotTranslate
    case save, pin, close, confirm, settings, share, more
}

extension ToolbarItemID {
    enum Kind { case toggleTool, toggleAction, momentary }

    var kind: Kind {
        switch self {
        case .rectangle, .ellipse, .arrow, .line, .pen, .marker, .spotlight, .mosaic, .eraser, .magnifier, .numbered, .text, .emoji:
            return .toggleTool
        case .scrollCapture, .rotate, .screenshotTranslate:
            return .toggleAction
        case .insertImage, .undo, .redo, .ocr, .save, .pin, .close, .confirm, .settings, .share, .more:
            return .momentary
        }
    }

    var editTool: EditTool? {
        switch self {
        case .rectangle: return .rectangle; case .ellipse: return .ellipse; case .arrow: return .arrow
        case .line: return .line; case .pen: return .pen; case .marker: return .marker
        case .spotlight: return .spotlight; case .mosaic: return .mosaic; case .eraser: return .eraser
        case .magnifier: return .magnifier; case .numbered: return .numbered; case .text: return .text
        case .emoji: return .emoji; default: return nil
        }
    }

    var symbolName: String {
        switch self {
        case .rectangle: return "rectangle"; case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"; case .line: return "line.diagonal"
        case .pen: return "pencil"; case .marker: return "highlighter"
        case .spotlight: return "rectangle.inset.filled"; case .mosaic: return "square.grid.3x3"
        case .eraser: return "eraser"; case .magnifier: return "plus.magnifyingglass"
        case .numbered: return "1.circle"; case .text: return "textformat"
        case .emoji: return "face.smiling"; case .insertImage: return "photo"
        case .undo: return "arrow.uturn.backward"; case .redo: return "arrow.uturn.forward"
        case .scrollCapture: return "arrow.up.and.down.text.horizontal"; case .rotate: return "rotate.left"
        case .ocr: return "text.viewfinder"; case .screenshotTranslate: return "translate"
        case .save: return "square.and.arrow.down"; case .pin: return "pin"
        case .close: return "xmark"; case .confirm: return "checkmark"
        case .settings: return "gearshape"; case .share: return "arrowshape.turn.up.right"
        case .more: return "ellipsis"
        }
    }

    func iconImage(pointSize: CGFloat) -> NSImage? {
        if let drawn = ToolbarIcons.image(for: self) { return drawn }
        guard let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) else { return nil }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize + 1, weight: self == .settings ? .light : .medium)
        let loc: Locale? = self == .ocr ? Locale(identifier: "zh-Hans") : (self == .text ? Locale(identifier: "en") : nil)
        return (loc.map { base.withLocale($0) } ?? base).withSymbolConfiguration(cfg)
    }

    var localizedTitle: String {
        switch self {
        case .rectangle: return L10n.tipRectangle; case .ellipse: return L10n.tipEllipse
        case .arrow: return L10n.tipArrow; case .line: return L10n.tipLine
        case .pen: return L10n.tipPen; case .marker: return L10n.tipMarker
        case .spotlight: return L10n.tipSpotlight; case .mosaic: return L10n.tipMosaic
        case .eraser: return L10n.tipEraser; case .magnifier: return L10n.tipMagnifier
        case .numbered: return L10n.tipNumbered; case .text: return L10n.tipText
        case .emoji: return L10n.tipEmoji; case .insertImage: return L10n.tipInsertImage
        case .undo: return L10n.tipUndo; case .redo: return L10n.tipRedo
        case .scrollCapture: return L10n.tipScrollCapture; case .rotate: return L10n.tipRotate
        case .ocr: return L10n.tipOCR; case .screenshotTranslate: return L10n.tipScreenshotTranslate
        case .save: return L10n.tipSave; case .pin: return L10n.tipPin
        case .close: return L10n.tipCancel; case .confirm: return L10n.tipConfirm
        case .settings: return L10n.wxTipSettings; case .share: return L10n.wxTipShare
        case .more: return L10n.wxTipMore
        }
    }

    var tooltip: String {
        guard let s = EditorShortcutRegistry.displayString(for: .toolbar(self)) else { return localizedTitle }
        return "\(localizedTitle) (\(s))"
    }

    var normalColor: NSColor {
        switch self {
        case .close: return toolbarDangerRed
        case .confirm: return toolbarConfirmGreen
        default: return toolbarIconGray
        }
    }

    var selectedColor: NSColor {
        switch kind {
        case .toggleTool, .toggleAction: return toolbarConfirmGreen
        case .momentary: return normalColor
        }
    }
}

let toolbarDangerRed = NSColor(srgbRed: 0.87, green: 0.29, blue: 0.27, alpha: 1)
let toolbarConfirmGreen = NSColor(srgbRed: 0.18, green: 0.70, blue: 0.42, alpha: 1)
let toolbarIconGray = NSColor(srgbRed: 0.095, green: 0.10, blue: 0.108, alpha: 1)

struct ToolbarLayout: Equatable {
    var primary: [ToolbarItemID]
    var side: [ToolbarItemID]
    var hidden: [ToolbarItemID]

    static let canonicalOrder: [ToolbarItemID] = [
        .rectangle, .ellipse, .line, .arrow, .pen, .marker, .spotlight, .mosaic, .eraser, .numbered, .text, .emoji,
        .insertImage, .magnifier, .undo, .redo, .scrollCapture, .rotate, .ocr, .screenshotTranslate,
        .save, .pin, .close, .confirm, .settings, .share, .more,
    ]

    static var `default`: ToolbarLayout {
        ToolbarLayout(
            primary: [
                .more,
                .rectangle, .ellipse, .emoji, .arrow, .pen, .mosaic, .text, .numbered, .spotlight,
                .screenshotTranslate, .ocr, .scrollCapture,
                .undo, .save, .pin, .share, .close, .confirm,
            ],
            side: [],
            hidden: [.line, .marker, .eraser, .insertImage, .magnifier, .redo, .rotate, .settings]
        )
    }

    static let moreMenuItems: [ToolbarItemID] = [.redo, .line, .marker, .eraser, .magnifier, .rotate, .insertImage, .settings]
}

extension Defaults { static var toolbarLayout: ToolbarLayout { .default } }
