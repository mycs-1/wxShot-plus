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
                ?? .autoGoogleFirst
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

    /// Build signature stamp recording that macOS's persistent Vision Rev 3 CPU cache has been warmed once.
    static var rev3CacheWarmedBuild: String {
        get { defaults.string(forKey: "rev3CacheWarmedBuild") ?? "" }
        set { defaults.set(newValue, forKey: "rev3CacheWarmedBuild") }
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
