import Cocoa
import Carbon

final class HotkeyManager {
    static let shared = HotkeyManager()
    private(set) var isRecording = false

    private var hotKeyRef: EventHotKeyRef?
    private var quickPinHotKeyRef: EventHotKeyRef?
    private var fullScreenHotKeyRef: EventHotKeyRef?
    private var callback: (() -> Void)?
    private var quickPinCallback: (() -> Void)?
    private var fullScreenCallback: (() -> Void)?
    private var eventHandlerRef: EventHandlerRef?

    private static let sig: OSType = 0x4341_5043
    private static let regularID: UInt32 = 1
    private static let fullScreenID: UInt32 = 11
    private static let quickPinID: UInt32 = 18
    static let defaultHotkey: (keyCode: UInt32, modifiers: UInt32) = (UInt32(kVK_ANSI_A), UInt32(optionKey))

    private init() {}
    deinit {
        unregister(); unregisterQuickPin(); unregisterFullScreenScreenshot()
        if let h = eventHandlerRef { RemoveEventHandler(h); eventHandlerRef = nil }
    }

    private func registerSlot(id: UInt32, combo: (UInt32, UInt32)?, ref: inout EventHotKeyRef?) {
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
        guard let (kc, mods) = combo else { return }
        installEventHandlerIfNeeded()
        var out: EventHotKeyRef?
        if RegisterEventHotKey(kc, mods, EventHotKeyID(signature: Self.sig, id: id), GetApplicationEventTarget(), 0, &out) == noErr {
            ref = out
        }
    }

    func register(callback: @escaping () -> Void) {
        self.callback = callback; registerSlot(id: Self.regularID, combo: currentHotkey(), ref: &hotKeyRef)
    }
    func unregister() { if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil } }

    func registerQuickPin(callback: @escaping () -> Void) {
        quickPinCallback = callback; registerSlot(id: Self.quickPinID, combo: currentQuickPinHotkey(), ref: &quickPinHotKeyRef)
    }
    func unregisterQuickPin() { if let r = quickPinHotKeyRef { UnregisterEventHotKey(r); quickPinHotKeyRef = nil } }

    func registerFullScreenScreenshot(callback: @escaping () -> Void) {
        fullScreenCallback = callback; registerSlot(id: Self.fullScreenID, combo: currentFullScreenScreenshotHotkey(), ref: &fullScreenHotKeyRef)
    }
    func unregisterFullScreenScreenshot() { if let r = fullScreenHotKeyRef { UnregisterEventHotKey(r); fullScreenHotKeyRef = nil } }

    func beginRecording() {
        isRecording = true; unregister(); unregisterQuickPin(); unregisterFullScreenScreenshot()
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }
    func endRecording() {
        isRecording = false; NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }

    func currentHotkey() -> (keyCode: UInt32, modifiers: UInt32)? {
        guard Defaults.hasCustomScreenshotHotkey else { return Self.defaultHotkey }
        let kc = UInt32(Defaults.screenshotHotkeyKeyCode), m = UInt32(Defaults.screenshotHotkeyModifiers)
        return (m != 0 || Self.isFunctionKey(kc)) ? (kc, m) : Self.defaultHotkey
    }
    static func currentDisplayString() -> String? { HotkeyManager.shared.currentHotkey().map { modifierString($0.1) + keyString($0.0) } }

    func currentQuickPinHotkey() -> (keyCode: UInt32, modifiers: UInt32)? {
        guard Defaults.hasCustomQuickPinHotkey else { return nil }
        let kc = UInt32(Defaults.quickPinHotkeyKeyCode), m = UInt32(Defaults.quickPinHotkeyModifiers)
        return (m != 0 || Self.isFunctionKey(kc)) ? (kc, m) : nil
    }
    static func currentQuickPinDisplayString() -> String? { HotkeyManager.shared.currentQuickPinHotkey().map { modifierString($0.1) + keyString($0.0) } }

    func currentFullScreenScreenshotHotkey() -> (keyCode: UInt32, modifiers: UInt32)? {
        guard Defaults.hasCustomFullScreenScreenshotHotkey else { return nil }
        let kc = UInt32(Defaults.fullScreenScreenshotHotkeyKeyCode), m = UInt32(Defaults.fullScreenScreenshotHotkeyModifiers)
        return (m != 0 || Self.isFunctionKey(kc)) ? (kc, m) : nil
    }
    static func currentFullScreenScreenshotDisplayString() -> String? { HotkeyManager.shared.currentFullScreenScreenshotHotkey().map { modifierString($0.1) + keyString($0.0) } }

    func currentClipboardHotkey() -> (keyCode: UInt32, modifiers: UInt32)? {
        Defaults.hasCustomClipboardHotkey ? (UInt32(Defaults.clipboardHotkeyKeyCode), UInt32(Defaults.clipboardHotkeyModifiers)) : nil
    }
    static func currentClipboardDisplayString() -> String? { HotkeyManager.shared.currentClipboardHotkey().map { modifierString($0.1) + keyString($0.0) } }
    static func eventMatchesClipboardHotkey(_ e: NSEvent) -> Bool {
        HotkeyManager.shared.currentClipboardHotkey().map { UInt32(e.keyCode) == $0.0 && carbonModifiers(from: e.modifierFlags) == $0.1 } ?? false
    }

    func currentFileSaveHotkey() -> (keyCode: UInt32, modifiers: UInt32) {
        Defaults.hasCustomFileSaveHotkey
            ? (UInt32(Defaults.fileSaveHotkeyKeyCode), UInt32(Defaults.fileSaveHotkeyModifiers))
            : (UInt32(kVK_ANSI_S), UInt32(cmdKey))
    }
    static func currentFileSaveDisplayString() -> String { let h = HotkeyManager.shared.currentFileSaveHotkey(); return modifierString(h.1) + keyString(h.0) }
    static func eventMatchesFileSaveHotkey(_ e: NSEvent) -> Bool {
        let h = HotkeyManager.shared.currentFileSaveHotkey()
        return UInt32(e.keyCode) == h.0 && carbonModifiers(from: e.modifierFlags) == h.1
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let mods = flags.intersection([.command, .shift, .option, .control])
        var m: UInt32 = 0
        if mods.contains(.command) { m |= UInt32(cmdKey) }
        if mods.contains(.shift)   { m |= UInt32(shiftKey) }
        if mods.contains(.option)  { m |= UInt32(optionKey) }
        if mods.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    enum HotkeySlot { case screenshot, quickPin, fullScreenScreenshot, clipboard, fileSave }

    func hotkeyConflictMessage(forKeyCode keyCode: UInt32, modifiers: UInt32, assigningTo slot: HotkeySlot? = nil) -> String? {
        let checks: [(HotkeySlot, (UInt32, UInt32)?, String)] = [
            (.screenshot, currentHotkey(), L10n.shortcutConflictScreenshot),
            (.quickPin, currentQuickPinHotkey(), L10n.shortcutConflictQuickPin),
            (.fullScreenScreenshot, currentFullScreenScreenshotHotkey(), L10n.shortcutConflictFullScreenScreenshot),
            (.clipboard, currentClipboardHotkey(), L10n.shortcutConflictClipboard),
            (.fileSave, currentFileSaveHotkey(), L10n.shortcutConflictFileSave),
        ]
        return checks.first { $0.0 != slot && $0.1?.0 == keyCode && $0.1?.1 == modifiers }?.2
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, eventRef, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hkID = EventHotKeyID()
            guard GetEventParameter(eventRef, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID) == noErr else { return OSStatus(eventNotHandledErr) }
            if hkID.id == HotkeyManager.regularID {
                if let cb = mgr.callback { MainRunLoopScheduler.perform(cb) }
                return noErr
            }
            let cb = hkID.id == HotkeyManager.quickPinID ? mgr.quickPinCallback : (hkID.id == HotkeyManager.fullScreenID ? mgr.fullScreenCallback : nil)
            if let cb { MainRunLoopScheduler.perform(cb) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandlerRef)
    }

    static func isFunctionKey(_ kc: UInt32) -> Bool { fKeyCodes.contains(kc) }
    static func modifierString(_ m: UInt32) -> String {
        (m & UInt32(controlKey) != 0 ? "\u{2303}" : "") + (m & UInt32(optionKey) != 0 ? "\u{2325}" : "") +
        (m & UInt32(shiftKey) != 0 ? "\u{21E7}" : "") + (m & UInt32(cmdKey) != 0 ? "\u{2318}" : "")
    }
    static func keyString(_ kc: UInt32) -> String { keyMap[kc] ?? "Key \(kc)" }

    static func applyToMenuItem(_ item: NSMenuItem) {
        item.attributedTitle = nil
        guard let (kc, mods) = HotkeyManager.shared.currentHotkey() else {
            item.keyEquivalent = "\u{2318}"; item.keyEquivalentModifierMask = .command; return
        }
        apply(keyCode: kc, modifiers: mods, to: item)
    }

    static func applyFullScreenScreenshotToMenuItem(_ item: NSMenuItem) {
        item.attributedTitle = nil
        guard let (kc, mods) = HotkeyManager.shared.currentFullScreenScreenshotHotkey() else {
            item.keyEquivalent = ""; item.keyEquivalentModifierMask = []; return
        }
        apply(keyCode: kc, modifiers: mods, to: item)
    }

    private static func apply(keyCode kc: UInt32, modifiers mods: UInt32, to item: NSMenuItem) {
        var flags: NSEvent.ModifierFlags = []
        if mods & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if mods & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if mods & UInt32(optionKey) != 0 { flags.insert(.option) }
        if mods & UInt32(controlKey) != 0 { flags.insert(.control) }
        if let idx = fKeyCodes.firstIndex(of: kc) {
            item.keyEquivalent = String(UnicodeScalar(0xF704 + idx)!); item.keyEquivalentModifierMask = flags; return
        }
        let key: String
        if let special = menuKeyCharMap[kc] { key = special }
        else {
            let d = keyString(kc)
            guard !d.hasPrefix("Key ") else { item.keyEquivalent = ""; item.keyEquivalentModifierMask = []; return }
            key = d.lowercased()
        }
        item.keyEquivalent = key; item.keyEquivalentModifierMask = flags
    }

    private static let fKeyCodes: [UInt32] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ].map(UInt32.init)

    private static let menuKeyCharMap: [UInt32: String] = [
        UInt32(kVK_Space): " ", UInt32(kVK_Return): "\r", UInt32(kVK_Tab): "\t", UInt32(kVK_Delete): "\u{7F}",
        UInt32(kVK_ForwardDelete): "\u{F728}", UInt32(kVK_Escape): "\u{1B}",
        UInt32(kVK_LeftArrow): "\u{F702}", UInt32(kVK_RightArrow): "\u{F703}", UInt32(kVK_UpArrow): "\u{F700}", UInt32(kVK_DownArrow): "\u{F701}",
        UInt32(kVK_Home): "\u{F729}", UInt32(kVK_End): "\u{F72B}", UInt32(kVK_PageUp): "\u{F72C}", UInt32(kVK_PageDown): "\u{F72D}",
    ]

    private static let keyMap: [UInt32: String] = {
        var m: [UInt32: String] = [
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E",
            UInt32(kVK_ANSI_F): "F", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_J): "J",
            UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L", UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T",
            UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X", UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4",
            UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8", UInt32(kVK_ANSI_9): "9",
            UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=", UInt32(kVK_ANSI_LeftBracket): "[", UInt32(kVK_ANSI_RightBracket): "]",
            UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";", UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_Comma): ",",
            UInt32(kVK_ANSI_Period): ".", UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Grave): "`",
            UInt32(kVK_Space): "Space", UInt32(kVK_Return): "Return", UInt32(kVK_Tab): "Tab", UInt32(kVK_Delete): "Delete",
            UInt32(kVK_ForwardDelete): "Fwd Del", UInt32(kVK_Escape): "Esc",
            UInt32(kVK_LeftArrow): "\u{2190}", UInt32(kVK_RightArrow): "\u{2192}", UInt32(kVK_UpArrow): "\u{2191}", UInt32(kVK_DownArrow): "\u{2193}",
            UInt32(kVK_Home): "Home", UInt32(kVK_End): "End", UInt32(kVK_PageUp): "PgUp", UInt32(kVK_PageDown): "PgDn",
        ]
        for (i, c) in fKeyCodes.enumerated() { m[c] = "F\(i + 1)" }
        return m
    }()
}
