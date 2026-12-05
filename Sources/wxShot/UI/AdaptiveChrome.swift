import AppKit

enum AdaptiveChrome {
    static let floatingBackground = NSColor(name: NSColor.Name("wxshot.floatingBackground")) { appearance in
        isDark(appearance) ? NSColor(white: 0.15, alpha: 0.94) : NSColor(white: 0.98, alpha: 0.96)
    }

    static let border = NSColor(name: NSColor.Name("wxshot.border")) { appearance in
        isDark(appearance) ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.14)
    }

    static let selectedFill = NSColor(name: NSColor.Name("wxshot.selectedFill")) { appearance in
        isDark(appearance) ? NSColor.white.withAlphaComponent(0.15) : NSColor.black.withAlphaComponent(0.08)
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
