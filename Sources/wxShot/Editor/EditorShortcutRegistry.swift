import AppKit
import Carbon

struct EditorShortcutBinding: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }
    init(event: NSEvent) { self.init(keyCode: UInt32(event.keyCode), modifiers: HotkeyManager.carbonModifiers(from: event.modifierFlags)) }

    var displayString: String { HotkeyManager.modifierString(modifiers) + HotkeyManager.keyString(keyCode) }

    func matches(_ event: NSEvent) -> Bool {
        guard UInt32(event.keyCode) == keyCode else { return false }
        let m = HotkeyManager.carbonModifiers(from: event.modifierFlags)
        return modifiers == 0 ? (m == 0 || m == UInt32(shiftKey)) : (m == modifiers)
    }

    func conflicts(with other: EditorShortcutBinding) -> Bool {
        guard keyCode == other.keyCode else { return false }
        if modifiers == other.modifiers { return true }
        let bare: Set<UInt32> = [0, UInt32(shiftKey)]
        return bare.contains(modifiers) && bare.contains(other.modifiers)
    }
}

enum EditorShortcutAction: Hashable {
    case select
    case shapeFill
    case toolbar(ToolbarItemID)

    static let allCases: [EditorShortcutAction] = [.select, .shapeFill]
        + ToolbarLayout.canonicalOrder.map(EditorShortcutAction.toolbar)

    var persistenceKey: String {
        switch self {
        case .select: return "select"
        case .shapeFill: return "shapeFill"
        case .toolbar(let item): return "toolbar.\(item.rawValue)"
        }
    }

    var localizedTitle: String {
        switch self {
        case .select: return L10n.editorShortcutSelect
        case .shapeFill: return L10n.editorShortcutShapeFill
        case .toolbar(let item): return item.localizedTitle
        }
    }

    var defaultBinding: EditorShortcutBinding? {
        switch self {
        case .select: return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_V), modifiers: 0)
        case .shapeFill: return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_F), modifiers: 0)
        case .toolbar(.rectangle): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_R), modifiers: 0)
        case .toolbar(.ellipse): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_O), modifiers: 0)
        case .toolbar(.line): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_L), modifiers: 0)
        case .toolbar(.arrow): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_A), modifiers: 0)
        case .toolbar(.pen): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_D), modifiers: 0)
        case .toolbar(.marker): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: 0)
        case .toolbar(.mosaic): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_M), modifiers: 0)
        case .toolbar(.eraser): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_E), modifiers: 0)
        case .toolbar(.numbered): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_N), modifiers: 0)
        case .toolbar(.text): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_T), modifiers: 0)
        case .toolbar(.undo): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_Z), modifiers: UInt32(cmdKey))
        case .toolbar(.redo): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_Z), modifiers: 0)
        case .toolbar(.pin): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_P), modifiers: 0)
        case .toolbar(.close): return EditorShortcutBinding(keyCode: UInt32(kVK_ANSI_X), modifiers: 0)
        case .toolbar: return nil
        }
    }
}

struct EditorShortcutConfiguration: Equatable {
    /// Stored as [keyCode, modifiers], or [] when explicitly disabled.
    fileprivate var overrides: [String: [Int]] = [:]

    func binding(for action: EditorShortcutAction) -> EditorShortcutBinding? {
        if let raw = overrides[action.persistenceKey] {
            return raw.count == 2 ? EditorShortcutBinding(keyCode: UInt32(raw[0]), modifiers: UInt32(raw[1])) : nil
        }
        return action.defaultBinding
    }
    func hasOverride(for action: EditorShortcutAction) -> Bool { overrides[action.persistenceKey] != nil }
    mutating func setBinding(_ b: EditorShortcutBinding, for action: EditorShortcutAction) {
        overrides[action.persistenceKey] = [Int(b.keyCode), Int(b.modifiers)]
    }
    mutating func disable(_ action: EditorShortcutAction) { overrides[action.persistenceKey] = [] }
    mutating func restoreDefault(for action: EditorShortcutAction) { overrides.removeValue(forKey: action.persistenceKey) }
}

enum EditorShortcutRegistry {
    private static let separatelyHandled: Set<ToolbarItemID> = [.undo, .redo, .save, .confirm]

    static func binding(for action: EditorShortcutAction) -> EditorShortcutBinding? {
        switch action {
        case .toolbar(.save):
            let hk = HotkeyManager.shared.currentFileSaveHotkey()
            return EditorShortcutBinding(keyCode: hk.keyCode, modifiers: hk.modifiers)
        case .toolbar(.confirm):
            return HotkeyManager.shared.currentClipboardHotkey().map { EditorShortcutBinding(keyCode: $0.keyCode, modifiers: $0.modifiers) }
        default:
            return Defaults.editorShortcutConfiguration.binding(for: action)
        }
    }

    static func displayString(for action: EditorShortcutAction) -> String? {
        if action == .toolbar(.confirm), binding(for: action) == nil { return L10n.clipboardShortcutDefaultDisplay }
        return binding(for: action)?.displayString
    }

    static func action(matching event: NSEvent) -> EditorShortcutAction? {
        EditorShortcutAction.allCases.first { action in
            if case .toolbar(let item) = action, separatelyHandled.contains(item) { return false }
            return binding(for: action)?.matches(event) == true
        }
    }

    static func eventMatches(_ event: NSEvent, action: EditorShortcutAction) -> Bool {
        binding(for: action)?.matches(event) == true
    }

    static func hasOverride(for action: EditorShortcutAction) -> Bool {
        switch action {
        case .toolbar(.save): return Defaults.hasCustomFileSaveHotkey
        case .toolbar(.confirm): return Defaults.hasCustomClipboardHotkey
        default: return Defaults.editorShortcutConfiguration.hasOverride(for: action)
        }
    }

    static func canDisable(_ action: EditorShortcutAction) -> Bool {
        action != .toolbar(.save) && action != .toolbar(.confirm)
    }

    static func setBinding(_ b: EditorShortcutBinding, for action: EditorShortcutAction) {
        switch action {
        case .toolbar(.save):
            Defaults.fileSaveHotkeyKeyCode = Int(b.keyCode); Defaults.fileSaveHotkeyModifiers = Int(b.modifiers)
            NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
        case .toolbar(.confirm):
            Defaults.clipboardHotkeyKeyCode = Int(b.keyCode); Defaults.clipboardHotkeyModifiers = Int(b.modifiers)
            NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
        default:
            var cfg = Defaults.editorShortcutConfiguration; cfg.setBinding(b, for: action); Defaults.editorShortcutConfiguration = cfg
        }
        NotificationCenter.default.post(name: .editorShortcutsDidChange, object: nil)
    }

    static func disable(_ action: EditorShortcutAction) {
        guard canDisable(action) else { return }
        var cfg = Defaults.editorShortcutConfiguration; cfg.disable(action); Defaults.editorShortcutConfiguration = cfg
        NotificationCenter.default.post(name: .editorShortcutsDidChange, object: nil)
    }

    static func restoreDefault(for action: EditorShortcutAction) {
        switch action {
        case .toolbar(.save): Defaults.clearFileSaveHotkey(); NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
        case .toolbar(.confirm): Defaults.clearClipboardHotkey(); NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
        default:
            var cfg = Defaults.editorShortcutConfiguration; cfg.restoreDefault(for: action); Defaults.editorShortcutConfiguration = cfg
        }
        NotificationCenter.default.post(name: .editorShortcutsDidChange, object: nil)
    }

    static func restoreAllDefaults() {
        Defaults.editorShortcutConfiguration = EditorShortcutConfiguration()
        Defaults.clearFileSaveHotkey(); Defaults.clearClipboardHotkey()
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
        NotificationCenter.default.post(name: .editorShortcutsDidChange, object: nil)
    }

    static func validationMessage(for binding: EditorShortcutBinding, assigningTo action: EditorShortcutAction) -> String? {
        if isReserved(binding) { return L10n.editorShortcutReserved }
        if let c = EditorShortcutAction.allCases.first(where: { $0 != action && Self.binding(for: $0)?.conflicts(with: binding) == true }) {
            return L10n.editorShortcutConflict(c.localizedTitle)
        }
        let slot: HotkeyManager.HotkeySlot? = action == .toolbar(.save) ? .fileSave : (action == .toolbar(.confirm) ? .clipboard : nil)
        let checks = binding.modifiers == 0 ? [binding, EditorShortcutBinding(keyCode: binding.keyCode, modifiers: UInt32(shiftKey))] : [binding]
        for b in checks {
            if let msg = HotkeyManager.shared.hotkeyConflictMessage(forKeyCode: b.keyCode, modifiers: b.modifiers, assigningTo: slot) { return msg }
        }
        return nil
    }

    private static func isReserved(_ b: EditorShortcutBinding) -> Bool {
        let nav: Set<UInt32> = [UInt32(kVK_Escape), UInt32(kVK_LeftArrow), UInt32(kVK_RightArrow), UInt32(kVK_UpArrow), UInt32(kVK_DownArrow), UInt32(kVK_Delete), UInt32(kVK_ForwardDelete)]
        if nav.contains(b.keyCode) { return true }
        let clip: Set<UInt32> = [UInt32(kVK_ANSI_A), UInt32(kVK_ANSI_C), UInt32(kVK_ANSI_V), UInt32(kVK_ANSI_X)]
        return b.modifiers == UInt32(cmdKey) && clip.contains(b.keyCode)
    }
}

extension Defaults {
    private static let editorShortcutKey = "editor.shortcutConfiguration.v2"
    static var editorShortcutConfiguration: EditorShortcutConfiguration {
        get {
            guard let dict = UserDefaults.standard.dictionary(forKey: editorShortcutKey) as? [String: [Int]] else {
                return EditorShortcutConfiguration()
            }
            return EditorShortcutConfiguration(overrides: dict)
        }
        set { UserDefaults.standard.set(newValue.overrides, forKey: editorShortcutKey) }
    }
}

extension ToolbarItemID { var supportsEditorShortcut: Bool { true } }
