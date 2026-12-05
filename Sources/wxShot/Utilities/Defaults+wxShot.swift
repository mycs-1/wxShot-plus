import Foundation

extension Defaults {
    static var weChatPolicy: WeChatPolicy {
        get { WeChatPolicy(rawValue: defaults.string(forKey: "weChatPolicy") ?? "") ?? .alwaysUs }
        set { defaults.set(newValue.rawValue, forKey: "weChatPolicy") }
    }

    /// Anonymous survival statistics disabled by default for local builds.
    static var telemetryEnabled: Bool {
        get { defaults.object(forKey: "telemetryEnabled") == nil ? false : defaults.bool(forKey: "telemetryEnabled") }
        set { defaults.set(newValue, forKey: "telemetryEnabled") }
    }

    static var overlayTranslationSource: OverlayTranslationSource {
        get {
            OverlayTranslationSource(rawValue: defaults.string(forKey: "overlayTranslationSource") ?? "")
                ?? .domesticFirst
        }
        set {
            defaults.set(newValue.rawValue, forKey: "overlayTranslationSource")
            OverlayTranslationService.resetRuntimeCaches()
            OverlayTranslationService.prewarmConnection(preference: newValue)
        }
    }

    static var onboardingCompleted: Bool {
        get { defaults.bool(forKey: "onboardingCompleted") }
        set { defaults.set(newValue, forKey: "onboardingCompleted") }
    }

    /// Random id created on first launch; not derived from hardware, account or any file.
    static var installID: String {
        if let id = defaults.string(forKey: "installID") { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: "installID")
        return id
    }

    static var installDate: Date {
        if let date = defaults.object(forKey: "installDate") as? Date { return date }
        let date = Date()
        defaults.set(date, forKey: "installDate")
        return date
    }
}
