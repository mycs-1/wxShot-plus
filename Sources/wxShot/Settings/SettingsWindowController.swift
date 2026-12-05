import AppKit

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()
    var onMenuBarToggle: ((Bool) -> Void)?

    private let recorder = ShortcutRecorderView()
    private let shortcutSettings = ShortcutSettingsView()
    private let weChatStatusLabel = NSTextField(labelWithString: "")
    private let ownerLabel = NSTextField(labelWithString: "")
    private var policyButtons: [WeChatPolicy: NSButton] = [:]
    private let permissionLabel = NSTextField(labelWithString: "")
    private let permissionButton = NSButton()
    private let launchAtLoginCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let menuBarCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let languagePopup = NSPopUpButton()
    private let translationSourcePopup = NSPopUpButton()
    private var refreshTimer: Timer?

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 540), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        buildContent(); refreshAll()
        for name in [Notification.Name.weChatStateDidChange, .hotkeyDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshWeChatSection() }
        }
        NotificationCenter.default.addObserver(forName: .languageDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.buildContent(); self?.refreshAll()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func showAsSettings() {
        refreshAll(); window?.center(); scrollToTop(); showWindow(nil); NSApp.activate(ignoringOtherApps: true)
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshPermission(); WeChatMonitor.shared.refresh()
        }
    }

    func windowWillClose(_ notification: Notification) {
        recorder.cancelRecording(); refreshTimer?.invalidate(); refreshTimer = nil
    }

    private func buildContent() {
        window?.title = L10n.wxSettingsWindowTitle
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)

        func title(_ t: String) -> NSTextField { let l = NSTextField(labelWithString: t); l.font = .systemFont(ofSize: 13, weight: .semibold); return l }
        func note(_ t: String) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: t); l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor; l.preferredMaxLayoutWidth = 470; return l
        }
        func div() -> NSBox {
            let b = NSBox(); b.boxType = .separator; b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 472).isActive = true; return b
        }

        let name = NSTextField(labelWithString: "wxShot+"); name.font = .systemFont(ofSize: 22, weight: .semibold)
        let ver = NSTextField(labelWithString: "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
        ver.textColor = .secondaryLabelColor
        let hdr = NSStackView(views: [name, ver]); hdr.alignment = .firstBaseline; hdr.spacing = 8
        stack.addArrangedSubview(hdr)

        [title(L10n.wxSectionShortcut), recorder, note(L10n.wxShortcutDefaultNote),
         div(), title(L10n.settingsTabShortcuts), shortcutSettings, note(L10n.toolbarSettingsShortcutHint), note(L10n.clipboardShortcutHint),
         div(), title(L10n.wxSectionWeChat)].forEach(stack.addArrangedSubview)

        weChatStatusLabel.font = .systemFont(ofSize: 12); weChatStatusLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(weChatStatusLabel)
        policyButtons = [:]
        for (p, t) in [(WeChatPolicy.auto, L10n.wxPolicyAuto), (.alwaysUs, L10n.wxPolicyAlways), (.yieldWhenRunning, L10n.wxPolicyYield)] {
            let b = NSButton(radioButtonWithTitle: t, target: self, action: #selector(policyChanged(_:)))
            policyButtons[p] = b; stack.addArrangedSubview(b)
        }
        ownerLabel.font = .systemFont(ofSize: 12, weight: .medium)
        [ownerLabel, note(L10n.wxPolicyHint), div(), title(L10n.permissionsHeader)].forEach(stack.addArrangedSubview)

        permissionLabel.font = .systemFont(ofSize: 13)
        permissionButton.title = L10n.wxOpenSystemSettings; permissionButton.bezelStyle = .rounded
        permissionButton.target = self; permissionButton.action = #selector(openPermissionSettings)
        let pRow = NSStackView(views: [permissionLabel, permissionButton]); pRow.spacing = 12
        stack.addArrangedSubview(pRow)

        [div(), title(L10n.wxSectionGeneral)].forEach(stack.addArrangedSubview)
        launchAtLoginCheckbox.title = L10n.launchAtLogin; launchAtLoginCheckbox.target = self; launchAtLoginCheckbox.action = #selector(launchAtLoginChanged)
        menuBarCheckbox.title = L10n.showMenuBarIcon; menuBarCheckbox.target = self; menuBarCheckbox.action = #selector(menuBarChanged)
        [launchAtLoginCheckbox, menuBarCheckbox].forEach(stack.addArrangedSubview)

        languagePopup.removeAllItems(); AppLanguage.allCases.forEach { languagePopup.addItem(withTitle: $0.displayName) }
        languagePopup.target = self; languagePopup.action = #selector(languageChanged)
        stack.addArrangedSubview(languagePopup)

        let srcLbl = NSTextField(labelWithString: "翻译源"); srcLbl.font = .systemFont(ofSize: 13)
        translationSourcePopup.removeAllItems(); OverlayTranslationSource.allCases.forEach { translationSourcePopup.addItem(withTitle: $0.displayTitle) }
        translationSourcePopup.target = self; translationSourcePopup.action = #selector(translationSourceChanged)
        let sRow = NSStackView(views: [srcLbl, translationSourcePopup]); sRow.spacing = 10; sRow.alignment = .centerY
        stack.addArrangedSubview(sRow)

        let fitting = stack.fittingSize
        stack.translatesAutoresizingMaskIntoConstraints = true
        stack.frame = NSRect(x: 0, y: 0, width: 520, height: fitting.height)
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.documentView = stack
        window?.contentView = scroll
        window?.setContentSize(NSSize(width: 520, height: min(fitting.height, 660)))
        scrollToTop()
    }

    private func scrollToTop() {
        guard let scroll = window?.contentView as? NSScrollView, let doc = scroll.documentView else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func refreshAll() {
        refreshWeChatSection(); refreshPermission()
        launchAtLoginCheckbox.state = LaunchAtLogin.isEnabled ? .on : .off
        menuBarCheckbox.state = Defaults.showMenuBar ? .on : .off
        if let i = AppLanguage.allCases.firstIndex(of: Defaults.language) { languagePopup.selectItem(at: i) }
        if let i = OverlayTranslationSource.allCases.firstIndex(of: Defaults.overlayTranslationSource) { translationSourcePopup.selectItem(at: i) }
    }

    private func refreshWeChatSection() {
        switch WeChatMonitor.shared.state {
        case .notRunning: weChatStatusLabel.stringValue = L10n.wxWeChatStatusNotRunning
        case .loginScreen: weChatStatusLabel.stringValue = L10n.wxWeChatStatusLoginScreen
        case .loggedIn: weChatStatusLabel.stringValue = L10n.wxWeChatStatusLoggedIn
        }
        for (p, b) in policyButtons { b.state = p == Defaults.weChatPolicy ? .on : .off }
        ownerLabel.stringValue = L10n.wxShortcutOwner(WeChatMonitor.shared.shouldOwnShortcut() ? "wxShot+" : L10n.wxOwnerWeChat)
    }

    private func refreshPermission() {
        let g = AppPermissions.screenRecordingGranted
        permissionLabel.stringValue = (g ? "✓ " : "⚠︎ ") + (g ? L10n.wxPermissionStatusGranted : L10n.wxPermissionStatusMissing)
        permissionLabel.textColor = g ? .labelColor : .systemOrange
        permissionButton.isHidden = g
    }

    @objc private func policyChanged(_ sender: NSButton) {
        guard let p = policyButtons.first(where: { $0.value === sender })?.key else { return }
        Defaults.weChatPolicy = p; refreshWeChatSection()
        NotificationCenter.default.post(name: .hotkeyDidChange, object: nil)
    }
    @objc private func openPermissionSettings() { OnboardingWindowController.shared.show() }
    @objc private func launchAtLoginChanged() {
        if !LaunchAtLogin.setEnabled(launchAtLoginCheckbox.state == .on) { launchAtLoginCheckbox.state = LaunchAtLogin.isEnabled ? .on : .off }
    }
    @objc private func menuBarChanged() { Defaults.showMenuBar = menuBarCheckbox.state == .on; onMenuBarToggle?(Defaults.showMenuBar) }
    @objc private func languageChanged() {
        let i = languagePopup.indexOfSelectedItem; if AppLanguage.allCases.indices.contains(i) { Defaults.language = AppLanguage.allCases[i] }
    }
    @objc private func translationSourceChanged() {
        let i = translationSourcePopup.indexOfSelectedItem
        if OverlayTranslationSource.allCases.indices.contains(i) { Defaults.overlayTranslationSource = OverlayTranslationSource.allCases[i] }
    }
}
