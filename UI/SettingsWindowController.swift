import AppKit

/// App 層級的設定視窗（Splex › 設定…，⌘,）：外觀（跟隨系統／淺色／深色）、狀態列要顯示哪幾家 AI CLI 的用量、
/// 長指令結束提示的開關與門檻秒數，以及是否發出系統通知；macOS 沒有允許通知時，在通知那一列下方提示並提供「打開通知設定」。
///
/// 只有一個視窗，關掉後再開沿用同一個；每次顯示都重新讀取目前的外觀，選單改過外觀時也會同步。
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private let appearanceControl = NSSegmentedControl(
        labels: AppearanceMode.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private lazy var usageCheckboxes: [(AgentUsageProvider, NSButton)] = [
        (.claude, NSButton(checkboxWithTitle: "Claude Code", target: self, action: #selector(usageChanged(_:)))),
        (.codex, NSButton(checkboxWithTitle: "Codex", target: self, action: #selector(usageChanged(_:)))),
    ]
    private lazy var notificationCheckbox = NSButton(
        checkboxWithTitle: "顯示系統通知", target: self, action: #selector(notificationsChanged(_:)))
    private lazy var draftCheckbox = NSButton(
        checkboxWithTitle: "為新指派和相關留言自動擬稿", target: self, action: #selector(draftsChanged(_:)))
    private lazy var finishCheckbox = NSButton(
        checkboxWithTitle: "長指令結束時提示", target: self, action: #selector(finishNoticeChanged(_:)))
    private lazy var thresholdField = NSTextField(string: "")
    private let thresholdStepper = NSStepper()
    private let authorization: NotificationAuthorizing
    private let usageReader: (AgentUsageProvider) -> AgentUsage?
    private let usageEmptyNote = NSTextField(wrappingLabelWithString: "")
    private var usageEmptyNoteRow: NSGridRow?
    private let claudeConnection: ClaudeUsageConnection
    private let claudePrompt: (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome
    private let claudeErrorPresenter: (NSAlert) -> Void
    private let claudeConnectionNote = NSTextField(wrappingLabelWithString: "")
    private let claudeConnectionButton = NSButton(title: "", target: nil, action: nil)
    private let claudeConnectionStack = NSStackView()
    private var claudeConnectionRow: NSGridRow?
    private let permissionWarning = NSStackView()
    private var permissionWarningRow: NSGridRow?
    private var activationObserver: NSObjectProtocol?
    private let gitLabRow: GitLabSettingsRow
    private let gitHubRow: GitHubSettingsRow

    init(
        authorization: NotificationAuthorizing = UserNotificationAuthorization(),
        usageReader: @escaping (AgentUsageProvider) -> AgentUsage? = { AgentUsageReader.standard.read($0) },
        claudeConnection: ClaudeUsageConnection = .standard,
        claudePrompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = {
            ClaudeUsageConnectionPrompt.run(connection: $0)
        },
        claudeErrorPresenter: @escaping (NSAlert) -> Void = { _ = $0.runModal() },
        gitLabPreferences: GitLabPreferences = GitLabPreferences(),
        gitLabTokenReader: any GitLabTokenReading = GitLabTokenReader(),
        gitHubPreferences: GitHubPreferences = GitHubPreferences(),
        gitHubTokenReader: any GitLabTokenReading = GitHubTokenReader()
    ) {
        self.authorization = authorization
        self.usageReader = usageReader
        self.claudeConnection = claudeConnection
        self.claudePrompt = claudePrompt
        self.claudeErrorPresenter = claudeErrorPresenter
        gitLabRow = GitLabSettingsRow(preferences: gitLabPreferences, tokenReader: gitLabTokenReader)
        gitHubRow = GitHubSettingsRow(preferences: gitHubPreferences, tokenReader: gitHubTokenReader)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "設定"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        appearanceControl.target = self
        appearanceControl.action = #selector(appearanceChanged)
        appearanceControl.setAccessibilityLabel("外觀")
        let label = NSTextField(labelWithString: "外觀：")
        label.font = Typography.text
        let note = NSTextField(wrappingLabelWithString: "外框和終端機一起換。")
        note.toolTip = "Ghostty 設定檔有淺色／深色主題時，終端機會換成對應的主題。"
        note.font = Typography.text
        note.textColor = .secondaryLabelColor

        let usageLabel = NSTextField(labelWithString: "狀態列用量：")
        usageLabel.font = Typography.text
        let usageBoxes = NSStackView(views: usageCheckboxes.map(\.1))
        usageBoxes.orientation = .vertical
        usageBoxes.alignment = .leading
        usageBoxes.spacing = Spacing.tight
        let usageNote = NSTextField(wrappingLabelWithString: "在狀態列顯示 5 小時與每週用量。")
        usageNote.toolTip = "Claude Code 用量由 Splex 接上的 statusline 提供；Codex 讀 ~/.codex/sessions 的紀錄。"
        usageNote.font = Typography.text
        usageNote.textColor = .secondaryLabelColor
        usageNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        configureClaudeConnectionRow()

        usageEmptyNote.font = Typography.text
        usageEmptyNote.textColor = .secondaryLabelColor
        usageEmptyNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let finishLabel = NSTextField(labelWithString: "長指令：")
        finishLabel.font = Typography.text
        let finishControls = makeFinishControls()
        let finishNote = NSTextField(wrappingLabelWithString: "背景的指令跑很久，結束時提醒你。")
        finishNote.toolTip = "背景窗格的指令跑超過設定秒數、結束時標成需要注意：成功 WAIT、失敗 FAIL。"
            + "不含互動式 ssh；需要 shell integration；不讀 Ghostty 的 notify-on-command-finish 設定。"
        finishNote.font = Typography.text
        finishNote.textColor = .secondaryLabelColor
        finishNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let notificationLabel = NSTextField(labelWithString: "系統通知：")
        notificationLabel.font = Typography.text
        let notificationNote = NSTextField(wrappingLabelWithString: "Splex 在背景時提醒終端機待辦和新留言。單據指派給你時，前景和背景都會提醒。")
        notificationNote.toolTip = "例如 Claude Code 等你授權或回覆、回答完成、子代理失敗、長指令結束、響鈴。"
        notificationNote.font = Typography.text
        notificationNote.textColor = .secondaryLabelColor
        notificationNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        configurePermissionWarning()

        let gitLabStatus = NSStackView(views: [gitLabRow.statusLine, gitLabRow.recheckButton])
        gitLabStatus.orientation = .vertical
        gitLabStatus.alignment = .leading
        gitLabStatus.spacing = Spacing.tight
        gitLabRow.statusLine.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let gitHubStatus = NSStackView(views: [gitHubRow.statusLine, gitHubRow.recheckButton])
        gitHubStatus.orientation = .vertical
        gitHubStatus.alignment = .leading
        gitHubStatus.spacing = Spacing.tight
        gitHubRow.statusLine.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        let gitHubLabel = NSTextField(labelWithString: "GitHub：")
        gitHubLabel.font = Typography.text
        let draftLabel = NSTextField(labelWithString: "我的單：")
        draftLabel.font = Typography.text
        let draftNote = NSTextField(wrappingLabelWithString: "將單據與近期留言交給 Claude Code 或 Codex 擬稿。確認後才送出。")
        draftNote.font = Typography.text
        draftNote.textColor = .secondaryLabelColor
        draftNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let grid = NSGridView(views: [
            [label, appearanceControl], [NSGridCell.emptyContentView, note],
            [usageLabel, usageBoxes], [NSGridCell.emptyContentView, usageNote],
            [NSGridCell.emptyContentView, claudeConnectionStack],
            [NSGridCell.emptyContentView, usageEmptyNote],
            [finishLabel, finishControls], [NSGridCell.emptyContentView, finishNote],
            [notificationLabel, notificationCheckbox], [NSGridCell.emptyContentView, notificationNote],
            [NSGridCell.emptyContentView, permissionWarning],
            [gitLabRow.label, gitLabRow.checkbox], [NSGridCell.emptyContentView, gitLabRow.field],
            [NSGridCell.emptyContentView, gitLabStatus],
            [gitHubLabel, gitHubRow.checkbox], [NSGridCell.emptyContentView, gitHubStatus],
            [draftLabel, draftCheckbox], [NSGridCell.emptyContentView, draftNote],
        ])
        // 依 view 找列：之後再插入新的一組也不會讓列號位移。
        usageEmptyNoteRow = grid.cell(for: usageEmptyNote)?.row
        usageEmptyNoteRow?.isHidden = true
        claudeConnectionRow = grid.cell(for: claudeConnectionStack)?.row
        claudeConnectionRow?.isHidden = true
        permissionWarningRow = grid.cell(for: permissionWarning)?.row
        permissionWarningRow?.isHidden = true
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = Spacing.small
        // 外觀、用量、長指令、通知四組之間多留一點距離。
        for groupLabel in [usageLabel, finishLabel, notificationLabel, gitLabRow.label, gitHubLabel, draftLabel] {
            grid.cell(for: groupLabel)?.row?.topPadding = Spacing.gutter
        }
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
        draftCheckbox.state = IssueDraftPreferences.isEnabled ? .on : .off
        reloadFinishControls()
        reloadUsageEmptyNote()
        reloadPermissionWarning()
        gitLabRow.reload()
        gitHubRow.reload()
        super.showWindow(sender)
        // 視窗顯示時 AppKit 會重排按鍵循環，顯示後再指定，勾選框的下一個才是秒數欄位。
        finishCheckbox.nextKeyView = thresholdField
    }

    private func makeFinishControls() -> NSStackView {
        let prefix = NSTextField(labelWithString: "跑超過")
        let suffix = NSTextField(labelWithString: "秒")
        for label in [prefix, suffix] { label.font = Typography.text }
        thresholdField.font = Typography.text
        thresholdField.alignment = .right
        thresholdField.target = self
        thresholdField.action = #selector(thresholdEntered)
        thresholdField.delegate = self
        thresholdField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        thresholdStepper.minValue = Double(CommandFinishRule.secondsRange.lowerBound)
        thresholdStepper.maxValue = Double(CommandFinishRule.secondsRange.upperBound)
        thresholdStepper.increment = 1
        thresholdStepper.valueWraps = false
        thresholdStepper.target = self
        thresholdStepper.action = #selector(thresholdStepped)
        for control in [thresholdField, thresholdStepper] as [NSControl] {
            control.setAccessibilityLabel("提示門檻（秒）")
        }
        let controls = NSStackView(views: [finishCheckbox, prefix, thresholdField, thresholdStepper, suffix])
        controls.orientation = .horizontal
        controls.alignment = .firstBaseline
        controls.spacing = Spacing.tight
        return controls
    }

    private func reloadFinishControls() {
        finishCheckbox.state = CommandFinishPreferences.isEnabled ? .on : .off
        showThreshold(CommandFinishPreferences.minimumSeconds)
        updateThresholdControlsEnabled()
    }

    private func showThreshold(_ seconds: Int) {
        thresholdField.stringValue = String(seconds)
        thresholdStepper.integerValue = seconds
    }

    private func updateThresholdControlsEnabled() {
        let isEnabled = finishCheckbox.state == .on
        thresholdField.isEnabled = isEnabled
        thresholdStepper.isEnabled = isEnabled
    }

    @objc private func finishNoticeChanged(_ sender: NSButton) {
        CommandFinishPreferences.isEnabled = sender.state == .on
        updateThresholdControlsEnabled()
    }

    @objc private func thresholdEntered() {
        commitThreshold()
    }

    @objc private func thresholdStepped() {
        CommandFinishPreferences.minimumSeconds = thresholdStepper.integerValue
        showThreshold(thresholdStepper.integerValue)
    }

    /// 範圍內的整數才寫入並同步箭頭；其他輸入（非數字、超出範圍）退回目前儲存的值，不寫入。
    private func commitThreshold() {
        let text = thresholdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seconds = Int(text), CommandFinishRule.secondsRange.contains(seconds) {
            CommandFinishPreferences.minimumSeconds = seconds
            showThreshold(seconds)
        } else {
            showThreshold(CommandFinishPreferences.minimumSeconds)
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard (notification.object as? NSTextField) === thresholdField else { return }
        commitThreshold()
    }

    /// 還在編輯秒數時直接關視窗，也要把輸入寫進去。
    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        gitLabRow.commit()
    }

    @objc private func notificationsChanged(_ sender: NSButton) {
        NotificationPreferences.isEnabled = sender.state == .on
        reloadPermissionWarning()
    }

    @objc private func draftsChanged(_ sender: NSButton) {
        IssueDraftPreferences.isEnabled = sender.state == .on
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
    /// Claude Code 的說明與按鈕改由 `reloadClaudeConnection` 處理。
    private func reloadUsageEmptyNote() {
        reloadClaudeConnection()
        let codexSelected = usageCheckboxes.contains { $0.0 == .codex && $0.1.state == .on }
        let showCodexNote = codexSelected && usageReader(.codex) == nil
        usageEmptyNote.stringValue = "還沒有 Codex 的用量紀錄。"
        usageEmptyNote.toolTip = "~/.codex/sessions 沒有紀錄；用過 Codex 後就會出現。"
        usageEmptyNoteRow?.isHidden = !showCodexNote
    }

    private func configureClaudeConnectionRow() {
        claudeConnectionNote.font = Typography.text
        claudeConnectionNote.textColor = .secondaryLabelColor
        claudeConnectionNote.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        claudeConnectionButton.bezelStyle = .rounded
        claudeConnectionButton.controlSize = .small
        claudeConnectionButton.target = self
        claudeConnectionButton.action = #selector(claudeConnectionPressed)
        claudeConnectionStack.setViews([claudeConnectionNote, claudeConnectionButton], in: .leading)
        claudeConnectionStack.orientation = .horizontal
        claudeConnectionStack.alignment = .firstBaseline
        claudeConnectionStack.spacing = Spacing.small
    }

    /// 依接上狀態（spec 第 4 節）換說明與按鈕；沒勾選 Claude Code 時整列隱藏。
    private func reloadClaudeConnection() {
        let claudeSelected = usageCheckboxes.contains { $0.0 == .claude && $0.1.state == .on }
        claudeConnectionRow?.isHidden = !claudeSelected
        guard claudeSelected else { return }
        let state = claudeConnection.state(hasUsageData: usageReader(.claude) != nil)
        let (note, buttonTitle): (String, String?) = switch state {
        case .claudeMissing: ("沒有偵測到 Claude Code", nil)
        case .notConnected: ("還沒接上 Claude Code。", "接上 Claude Code")
        case .connected(hasData: false): (ClaudeUsageConnectionPrompt.connectedWaitingNotice, "中斷連接")
        case .connected(hasData: true): ("已接上", "中斷連接")
        case .overridden: ("statusline 已被改掉，用量不會再更新", "重新接上")
        case .ownStatusLine: ("目前由你自己的 statusline 提供", "接上 Claude Code")
        }
        claudeConnectionNote.stringValue = note
        claudeConnectionButton.title = buttonTitle ?? ""
        claudeConnectionButton.isHidden = buttonTitle == nil
        claudeConnectionButton.toolTip = buttonTitle == "接上 Claude Code"
            ? "讓 Splex 設定 Claude Code 的 statusline，用量才會出現在狀態列。" : nil
    }

    @objc private func claudeConnectionPressed() {
        if claudeConnectionButton.title == "中斷連接" {
            do {
                try claudeConnection.disconnect()
            } catch {
                let alert = NSAlert()
                alert.messageText = "無法中斷 Claude Code 的連接"
                alert.informativeText = error.message
                alert.addButton(withTitle: "好")
                claudeErrorPresenter(alert)
            }
        } else {
            _ = claudePrompt(claudeConnection)
        }
        reloadClaudeConnection()
        // 狀態列聽這個通知重新判斷，按完不用等下一次定時更新。
        NotificationCenter.default.post(name: AgentUsagePreferences.didChange, object: nil)
    }

    @objc private func appearanceChanged() {
        guard AppearanceMode.allCases.indices.contains(appearanceControl.selectedSegment) else { return }
        AppearanceMode.select(AppearanceMode.allCases[appearanceControl.selectedSegment])
    }
}
