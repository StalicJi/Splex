import AppKit

/// App 層級的設定視窗（Splex › 設定…，⌘,）：外觀（跟隨系統／淺色／深色）、狀態列要顯示哪幾家 AI CLI 的用量，
/// 以及是否發出系統通知；macOS 沒有允許通知時，在通知那一列下方提示並提供「打開通知設定」。
///
/// 只有一個視窗，關掉後再開沿用同一個；每次顯示都重新讀取目前的外觀，選單改過外觀時也會同步。
@MainActor
final class SettingsWindowController: NSWindowController {
    private let appearanceControl = NSSegmentedControl(
        labels: AppearanceMode.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private lazy var usageCheckboxes: [(AgentUsageProvider, NSButton)] = [
        (.claude, NSButton(checkboxWithTitle: "Claude Code", target: self, action: #selector(usageChanged(_:)))),
        (.codex, NSButton(checkboxWithTitle: "Codex", target: self, action: #selector(usageChanged(_:)))),
    ]
    private lazy var notificationCheckbox = NSButton(
        checkboxWithTitle: "App 不在前景時發出通知", target: self, action: #selector(notificationsChanged(_:)))
    private let authorization: NotificationAuthorizing
    private let usageReader: (AgentUsageProvider) -> AgentUsage?
    private let usageEmptyNote = NSTextField(wrappingLabelWithString: "")
    private var usageEmptyNoteRow: NSGridRow?
    private let permissionWarning = NSStackView()
    private var permissionWarningRow: NSGridRow?
    private var activationObserver: NSObjectProtocol?

    init(
        authorization: NotificationAuthorizing = UserNotificationAuthorization(),
        usageReader: @escaping (AgentUsageProvider) -> AgentUsage? = { AgentUsageReader.standard.read($0) }
    ) {
        self.authorization = authorization
        self.usageReader = usageReader
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "設定"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        appearanceControl.target = self
        appearanceControl.action = #selector(appearanceChanged)
        appearanceControl.setAccessibilityLabel("外觀")
        let label = NSTextField(labelWithString: "外觀：")
        label.font = Typography.text
        let note = NSTextField(wrappingLabelWithString: "外框與終端機一起切換；Ghostty 設定檔有淺色／深色主題時會換成對應的主題。")
        note.font = Typography.text
        note.textColor = .secondaryLabelColor

        let usageLabel = NSTextField(labelWithString: "狀態列用量：")
        usageLabel.font = Typography.text
        let usageBoxes = NSStackView(views: usageCheckboxes.map(\.1))
        usageBoxes.orientation = .vertical
        usageBoxes.alignment = .leading
        usageBoxes.spacing = Spacing.tight
        let usageNote = NSTextField(wrappingLabelWithString:
            "顯示 5 小時與每週用量。Claude Code 需要 statusline 腳本寫出 ~/.claude/splex-usage.json；Codex 讀 ~/.codex/sessions 的紀錄。")
        usageNote.font = Typography.text
        usageNote.textColor = .secondaryLabelColor
        usageNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true


        usageEmptyNote.font = Typography.text
        usageEmptyNote.textColor = .secondaryLabelColor
        usageEmptyNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let notificationLabel = NSTextField(labelWithString: "系統通知：")
        notificationLabel.font = Typography.text
        let notificationNote = NSTextField(wrappingLabelWithString:
            "終端機需要注意時（例如 Claude Code 等你授權或回覆、回答完成、子代理失敗、響鈴）跳出 macOS 通知，點通知切到那個終端機。")
        notificationNote.font = Typography.text
        notificationNote.textColor = .secondaryLabelColor
        notificationNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        configurePermissionWarning()

        let grid = NSGridView(views: [
            [label, appearanceControl], [NSGridCell.emptyContentView, note],
            [usageLabel, usageBoxes], [NSGridCell.emptyContentView, usageNote],
            [NSGridCell.emptyContentView, usageEmptyNote],
            [notificationLabel, notificationCheckbox], [NSGridCell.emptyContentView, notificationNote],
            [NSGridCell.emptyContentView, permissionWarning],
        ])
        usageEmptyNoteRow = grid.row(at: 4)
        usageEmptyNoteRow?.isHidden = true
        permissionWarningRow = grid.row(at: 7)
        permissionWarningRow?.isHidden = true
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = Spacing.small
        // 外觀、用量、通知三組之間多留一點距離。
        grid.row(at: 2).topPadding = Spacing.gutter
        grid.row(at: 5).topPadding = Spacing.gutter
        grid.columnSpacing = Spacing.small
        note.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let content = NSView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: Spacing.section + Spacing.small),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -(Spacing.section + Spacing.small)),
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: Spacing.section),
        ])
        window.contentView = content
        window.center()

        // 從系統設定打開權限後切回 Splex，提示要跟著消失。
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.window?.isVisible == true else { return }
                self?.reloadPermissionWarning()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SettingsWindowController 不支援從 Interface Builder 建立")
    }

    override func showWindow(_ sender: Any?) {
        reloadAppearance()
        let enabled = AgentUsagePreferences.enabledProviders
        for (provider, checkbox) in usageCheckboxes { checkbox.state = enabled.contains(provider) ? .on : .off }
        notificationCheckbox.state = NotificationPreferences.isEnabled ? .on : .off
        reloadUsageEmptyNote()
        reloadPermissionWarning()
        super.showWindow(sender)
    }

    @objc private func notificationsChanged(_ sender: NSButton) {
        NotificationPreferences.isEnabled = sender.state == .on
        reloadPermissionWarning()
    }

    private func configurePermissionWarning() {
        let icon = NSImageView(image: NSImage(
            systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemOrange
        let text = NSTextField(labelWithString: "macOS 尚未允許 Splex 發出通知")
        text.font = Typography.text
        let button = NSButton(
            title: NotificationPermissionReminder.openSettingsTitle, target: self, action: #selector(openNotificationSettings))
        button.controlSize = .small
        permissionWarning.setViews([icon, text, button], in: .leading)
        permissionWarning.orientation = .horizontal
        permissionWarning.alignment = .centerY
        permissionWarning.spacing = Spacing.tight
    }

    /// 通知開關關閉時不提示權限：使用者本來就不要通知。
    private func reloadPermissionWarning() {
        guard NotificationPreferences.isEnabled else {
            permissionWarningRow?.isHidden = true
            return
        }
        authorization.checkAuthorization { [weak self] isAuthorized in
            self?.permissionWarningRow?.isHidden = isAuthorized || !NotificationPreferences.isEnabled
        }
    }

    @objc private func openNotificationSettings() {
        NotificationPermissionReminder.openSystemSettings()
    }

    private func reloadAppearance() {
        appearanceControl.selectedSegment = AppearanceMode.allCases.firstIndex(of: AppearanceMode.current) ?? 0
    }

    @objc private func usageChanged(_ sender: NSButton) {
        guard let provider = usageCheckboxes.first(where: { $0.1 === sender })?.0 else { return }
        AgentUsagePreferences.setEnabled(sender.state == .on, for: provider)
        reloadUsageEmptyNote()
    }

    /// 勾選了卻讀不到資料時狀態列會直接不顯示，這裡逐家說明原因，避免使用者不知道為什麼沒東西。
    private func reloadUsageEmptyNote() {
        let lines = usageCheckboxes.compactMap { provider, checkbox -> String? in
            guard checkbox.state == .on, usageReader(provider) == nil else { return nil }
            switch provider {
            case .claude: return "目前讀不到 Claude Code 用量：需要 statusline 寫出 ~/.claude/splex-usage.json"
            case .codex: return "目前讀不到 Codex 用量：~/.codex/sessions 沒有紀錄"
            }
        }
        usageEmptyNote.stringValue = lines.joined(separator: "\n")
        usageEmptyNoteRow?.isHidden = lines.isEmpty
    }

    @objc private func appearanceChanged() {
        guard AppearanceMode.allCases.indices.contains(appearanceControl.selectedSegment) else { return }
        AppearanceMode.select(AppearanceMode.allCases[appearanceControl.selectedSegment])
    }
}
