import AppKit

final class OverlayPanelPool {
    static let shared = OverlayPanelPool()
    static let overlaySharingType: NSWindow.SharingType = .readOnly

    private var pool: [CGDirectDisplayID: OverlayPanel] = [:]
    private var idleEvictWorkItem: DispatchWorkItem?
    static var idleEvictionDelay: TimeInterval = 20
    var pooledCount: Int { pool.count }
    private init() {}

    func prewarm(screens: [NSScreen]) {
        for screen in screens {
            guard let id = Self.displayID(for: screen), pool[id] == nil else { continue }
            pool[id] = makePanel(for: screen)
        }
        scheduleIdleEviction()
    }

    func evictAll() {
        idleEvictWorkItem?.cancel(); idleEvictWorkItem = nil
        pool.values.forEach {
            $0.orderOut(nil)
            $0.contentView = nil
            $0.close()
        }
        pool.removeAll(keepingCapacity: false)
    }

    func invalidateAndPrewarm(screens: [NSScreen]) {
        evictAll()
        prewarm(screens: screens)
    }

    func lease(for screen: NSScreen) -> OverlayPanel {
        idleEvictWorkItem?.cancel(); idleEvictWorkItem = nil
        let id = Self.displayID(for: screen)
        let panel = id.flatMap { pool.removeValue(forKey: $0) } ?? makePanel(for: screen)
        panel.setFrame(screen.frame, display: false)
        panel.surfacePresentationToken &+= 1
        return panel
    }

    @discardableResult
    func markSurfacePresented(_ panel: OverlayPanel, for screen: NSScreen, presentationToken: UInt64) -> Bool {
        panel.surfacePresentationToken == presentationToken
    }

    func recycle(_ window: NSWindow) {
        _ = window.makeFirstResponder(nil)
        window.orderOut(nil)
        window.contentView = nil
        window.ignoresMouseEvents = true
        window.acceptsMouseMovedEvents = false
        window.collectionBehavior = []
        if let panel = window as? OverlayPanel,
           let screen = panel.screen,
           let id = Self.displayID(for: screen),
           pool[id] == nil {
            pool[id] = panel
            scheduleIdleEviction()
        } else {
            window.close()
        }
    }

    private func scheduleIdleEviction() {
        idleEvictWorkItem?.cancel()
        guard !pool.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in self?.evictAll() }
        idleEvictWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleEvictionDelay, execute: work)
    }

    private func makePanel(for screen: NSScreen) -> OverlayPanel {
        let panel = OverlayPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.sharingType = Self.overlaySharingType
        panel.animationBehavior = .none
        return panel
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

final class OverlayPanel: NSPanel {
    var surfacePresentationToken: UInt64 = 0
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
