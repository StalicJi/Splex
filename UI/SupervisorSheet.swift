import AppKit

/// 「設定主管」「編輯主管」sheet：編輯 repo 主管的 `supervisor.json` 與 `RULES.md`。
///
/// 草稿要問 GitLab（非同步），所以 sheet 先以「載入中…」出現，草稿到了才換成表單；
/// 查不到 GitLab 專案時只顯示原因與「關閉」。驗證失敗留在 sheet 內，不使用 NSAlert。
@MainActor
final class SupervisorSheet: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    /// sheet 顯示期間保留參照，關閉後釋放。
    private static var presented: SupervisorSheet?
    private static let formWidth: CGFloat = 540

    private let repositoryRoot: String
    private let supervisors: SupervisorManager
    private let workspaces: WorkspaceManager
    private let tasks: TaskManager
    private let isEditing: Bool
    private let panel: NSPanel

    /// 重新啟動主管的動作；預設呼叫 manager，測試換成可失敗的版本。
    private let restartSupervisor: (String) throws -> Void
    /// 設定已寫入但重新啟動還沒成功：再按一次不能只靠 `save` 的回傳值（第二次會是 `.saved`），否則永遠不再重啟。
    private var pendingRestart = false

    /// 載入時的設定；用來判斷這次修改要不要重新啟動主管。
    private var original: SupervisorDraft?

    private let authorsArea = SupervisorSheet.makeTextArea(label: "白名單作者", height: 50)
    private let labelFilterField = NSTextField(string: "")
    private let pollField = NSTextField(string: "")
    private let concurrencyField = NSTextField(string: "")
    private let retriesField = NSTextField(string: "")
    private let needsInfoField = NSTextField(string: "")
    private let queuedField = NSTextField(string: "")
    private let reviewField = NSTextField(string: "")
    private let blockedField = NSTextField(string: "")
    private let supervisorAllowArea = SupervisorSheet.makeTextArea(label: "主管允許清單", height: 90)
    private let workerAllowArea = SupervisorSheet.makeTextArea(label: "工作 agent 允許清單", height: 90)
    private let rulesArea = SupervisorSheet.makeTextArea(label: "工作規則", height: 150)
    private let checksWarning = NSStackView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let primaryButton = NSButton(title: "", target: nil, action: nil)

    static func present(
        repositoryRoot: String, on window: NSWindow, supervisors: SupervisorManager, workspaces: WorkspaceManager,
        tasks: TaskManager, restart: ((String) throws -> Void)? = nil
    ) {
        guard presented == nil else { return }
        let sheet = SupervisorSheet(
            repositoryRoot: repositoryRoot, supervisors: supervisors, workspaces: workspaces, tasks: tasks,
            restart: restart ?? { try supervisors.restart(forRepository: $0) })
        presented = sheet
        window.beginSheet(sheet.panel) { _ in presented = nil }
        Task { await sheet.load() }
    }

    /// 移除前先確認（不使用阻塞的 `runModal`）；完成後告知保留的資料夾路徑。
    static func confirmRemoval(repositoryRoot: String, on window: NSWindow, supervisors: SupervisorManager) {
        let name = (repositoryRoot as NSString).lastPathComponent
        WorkspaceActions.confirm(
            on: window, message: "要移除「\(name)」的主管嗎？",
            detail: "會關閉主管 Workspace 並解除主管；主管資料夾會保留。進行中的任務不受影響。",
            confirmTitle: "移除"
        ) {
            let folder = supervisors.remove(forRepository: repositoryRoot)
            // 確認的 sheet 還在收起，等它結束再顯示結果。
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "已移除主管"
                alert.informativeText = folder.isEmpty ? "" : "資料夾保留在：\(folder)"
                alert.beginSheetModal(for: window)
            }
        }
    }

    private init(repositoryRoot: String, supervisors: SupervisorManager, workspaces: WorkspaceManager, tasks: TaskManager,
        restart: @escaping (String) throws -> Void
    ) {
        restartSupervisor = restart
        self.repositoryRoot = repositoryRoot
        self.supervisors = supervisors
        self.workspaces = workspaces
        self.tasks = tasks
        isEditing = supervisors.binding(forRepository: repositoryRoot) != nil
        panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        show(message: "載入中…", closeTitle: "取消")
    }

    private func load() async {
        do {
            let draft = try await supervisors.makeDraft(forRepository: repositoryRoot)
            guard panel.sheetParent != nil else { return }
            original = draft
            panel.contentView = makeFormView(draft: draft)
            // sheet 先以「載入中…」顯示過，key view loop 還是舊內容的；換上表單後重算，Tab 才走得到各欄位。
            panel.recalculateKeyViewLoop()
            updatePrimaryButton()
            resizeToFit()
        } catch SupervisorError.notGitLabProject {
            show(message: "這個 repo 的 origin 不是設定的 GitLab，不能設定主管", closeTitle: "關閉")
        } catch {
            show(message: error.localizedDescription, closeTitle: "關閉")
        }
    }

    private func resizeToFit() {
        guard let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        panel.setContentSize(contentView.fittingSize)
    }

    // MARK: - 版面

    private func show(message: String, closeTitle: String) {
        guard panel.sheetParent != nil || original == nil else { return }
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = Typography.text
        label.preferredMaxLayoutWidth = Self.formWidth
        let close = NSButton(title: closeTitle, target: self, action: #selector(cancel))
        close.font = Typography.text
        close.keyEquivalent = "\u{1b}"
        let stack = NSStackView(views: [label, NSStackView(views: [NSView(), close])])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.widthAnchor.constraint(equalToConstant: Self.formWidth + 40).isActive = true
        panel.contentView = stack
        resizeToFit()
    }

    private func makeFormView(draft: SupervisorDraft) -> NSView {
        let config = draft.config
        let name = (repositoryRoot as NSString).lastPathComponent
        let title = NSTextField(labelWithString: isEditing ? "\(name) 的主管" : "設定 \(name) 的主管")
        title.font = Typography.textEmphasized

        authorsArea.textView.string = config.allowedAuthors.joined(separator: "\n")
        supervisorAllowArea.textView.string = config.supervisorAllow.joined(separator: "\n")
        workerAllowArea.textView.string = config.workerAllow.joined(separator: "\n")
        rulesArea.textView.string = draft.rules
        for area in [authorsArea, supervisorAllowArea, workerAllowArea, rulesArea] { area.textView.delegate = self }

        let fields: [(NSTextField, String, String, CGFloat)] = [
            (labelFilterField, "label 過濾", config.labelFilter, 160),
            (pollField, "輪詢間隔", String(config.pollMinutes), 48),
            (concurrencyField, "並行上限", String(config.maxConcurrent), 48),
            (retriesField, "檢查失敗重試", String(config.checkRetries), 48),
            (needsInfoField, "狀態 label：需補資料", config.labels.needsInfo, 110),
            (queuedField, "狀態 label：排隊", config.labels.queued, 110),
            (reviewField, "狀態 label：審閱", config.labels.review, 110),
            (blockedField, "狀態 label：阻塞", config.labels.blocked, 110),
        ]
        for (field, label, value, width) in fields {
            field.stringValue = value
            field.font = Typography.data
            field.setAccessibilityLabel(label)
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
        }

        let form = NSStackView(views: [
            readOnlyRow("GitLab 專案", config.gitLabProject),
            readOnlyRow("GitLab 網址", config.gitLabBaseURL),
            readOnlyRow("repo 目錄", config.repositoryRoot),
            section("白名單作者（一行一個 username）", authorsArea.scrollView),
            captionedRow([("label 過濾（空白為全部）", labelFilterField)]),
            captionedRow([("輪詢間隔（分鐘）", pollField), ("並行上限", concurrencyField), ("檢查失敗重試", retriesField)]),
            captionedRow([
                ("需補資料", needsInfoField), ("排隊", queuedField), ("審閱", reviewField), ("阻塞", blockedField),
            ]),
            makeChecksWarning(),
            section("主管允許清單（一行一條）", supervisorAllowArea.scrollView, restore: ("還原主管允許清單", #selector(restoreSupervisorAllow))),
            section("工作 agent 允許清單（一行一條）", workerAllowArea.scrollView, restore: ("還原工作 agent 允許清單", #selector(restoreWorkerAllow))),
            section("工作規則（RULES.md）", rulesArea.scrollView, restore: ("還原工作規則", #selector(restoreRules))),
        ])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 12
        form.translatesAutoresizingMaskIntoConstraints = false

        let documentView = FlippedView()
        documentView.addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: documentView.topAnchor),
            form.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            form.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            form.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
        ])
        let scrollView = NSScrollView()
        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scrollView.widthAnchor.constraint(equalToConstant: Self.formWidth + 16),
            scrollView.heightAnchor.constraint(equalToConstant: 480),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])

        errorLabel.font = Typography.text
        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = Self.formWidth
        errorLabel.isHidden = true

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.font = Typography.text
        primaryButton.target = self
        primaryButton.action = #selector(commit)
        primaryButton.keyEquivalent = "\r"
        primaryButton.font = Typography.text
        let buttons = NSStackView(views: [NSView(), cancelButton, primaryButton])

        let stack = NSStackView(views: [title, scrollView, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: scrollView.widthAnchor).isActive = true
        return stack
    }

    private static func makeTextArea(label: String, height: CGFloat) -> TextArea {
        let scrollView = NSTextView.scrollableTextView()
        let textView = scrollView.documentView as! NSTextView
        textView.font = Typography.data
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.setAccessibilityLabel(label)
        scrollView.borderType = .bezelBorder
        scrollView.widthAnchor.constraint(equalToConstant: formWidth).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: height).isActive = true
        return TextArea(scrollView: scrollView, textView: textView)
    }

    private func readOnlyRow(_ caption: String, _ value: String) -> NSView {
        let captionLabel = NSTextField(labelWithString: caption)
        captionLabel.font = Typography.textEmphasized
        captionLabel.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = Typography.data
        valueLabel.isSelectable = true
        valueLabel.lineBreakMode = .byTruncatingMiddle
        let row = NSStackView(views: [captionLabel, valueLabel])
        row.spacing = 8
        return row
    }

    private func section(_ heading: String, _ area: NSView, restore: (title: String, action: Selector)? = nil) -> NSView {
        let headingLabel = NSTextField(labelWithString: heading)
        headingLabel.font = Typography.textEmphasized
        var headerViews: [NSView] = [headingLabel]
        if let restore {
            let button = NSButton(title: "還原預設", target: self, action: restore.action)
            button.bezelStyle = .inline
            button.font = Typography.text
            button.setAccessibilityLabel(restore.title)
            headerViews += [NSView(), button]
        }
        let header = NSStackView(views: headerViews)
        header.widthAnchor.constraint(equalToConstant: Self.formWidth).isActive = true
        let stack = NSStackView(views: [header, area])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        return stack
    }

    private func captionedRow(_ items: [(caption: String, field: NSTextField)]) -> NSView {
        let columns = items.map { item -> NSView in
            let caption = NSTextField(labelWithString: item.caption)
            caption.font = Typography.text
            caption.textColor = .secondaryLabelColor
            let column = NSStackView(views: [caption, item.field])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 2
            return column
        }
        let row = NSStackView(views: columns)
        row.alignment = .top
        row.spacing = 16
        return row
    }

    private func makeChecksWarning() -> NSView {
        let label = NSTextField(wrappingLabelWithString: "這個 Project 還沒有設定檢查，任務的 submit 永遠不會通過。")
        label.font = Typography.text
        label.textColor = .systemOrange
        label.preferredMaxLayoutWidth = Self.formWidth - 90
        let button = NSButton(title: "編輯檢查", target: self, action: #selector(editChecks))
        button.font = Typography.text
        checksWarning.setViews([label, button], in: .leading)
        checksWarning.spacing = 8
        refreshChecksWarning()
        return checksWarning
    }

    private func refreshChecksWarning() {
        checksWarning.isHidden = !(workspaces.project(forRepository: repositoryRoot)?.checkSettings?.checks.isEmpty ?? true)
    }

    // MARK: - 草稿與按鈕

    private func lines(of area: TextArea) -> [String] {
        area.textView.string.components(separatedBy: .newlines)
    }

    /// 表單目前的內容；數字欄不是整數時用 -1，交給 manager 的驗證回報範圍錯誤。
    private func currentDraft() -> SupervisorDraft? {
        guard var draft = original else { return nil }
        let number = { (field: NSTextField) in Int(field.stringValue.trimmingCharacters(in: .whitespaces)) ?? -1 }
        draft.config.allowedAuthors = lines(of: authorsArea)
        draft.config.labelFilter = labelFilterField.stringValue
        draft.config.pollMinutes = number(pollField)
        draft.config.maxConcurrent = number(concurrencyField)
        draft.config.checkRetries = number(retriesField)
        draft.config.labels = SupervisorLabels(
            needsInfo: needsInfoField.stringValue, queued: queuedField.stringValue,
            review: reviewField.stringValue, blocked: blockedField.stringValue)
        draft.config.supervisorAllow = lines(of: supervisorAllowArea)
        draft.config.workerAllow = lines(of: workerAllowArea)
        draft.rules = rulesArea.textView.string
        return draft
    }

    /// 主管允許清單變了要重新啟動主管 claude（與 `SupervisorFolder.supervisorAllowChanged` 同一條規則；repo 目錄唯讀）。
    private var needsRestart: Bool {
        guard isEditing, let original, let draft = currentDraft() else { return false }
        return SupervisorConfig.normalizedLines(draft.config.supervisorAllow)
            != SupervisorConfig.normalizedLines(original.config.supervisorAllow)
    }

    private func updatePrimaryButton() {
        primaryButton.title = !isEditing ? "建立" : (needsRestart || pendingRestart) ? "儲存並重新啟動主管" : "儲存"
    }

    func textDidChange(_ notification: Notification) {
        errorLabel.isHidden = true
        updatePrimaryButton()
    }

    func controlTextDidChange(_ notification: Notification) {
        errorLabel.isHidden = true
    }

    /// 作者與允許清單是短清單：Tab／Shift-Tab 換欄位。工作規則是大段文字，保留 Tab 插入。
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView !== rulesArea.textView else { return false }
        return TabKeyNavigation.moveFocus(from: textView, for: commandSelector)
    }

    // MARK: - 動作

    @objc private func restoreRules() {
        rulesArea.textView.string = SupervisorDefaults.rules
    }

    @objc private func restoreSupervisorAllow() {
        supervisorAllowArea.textView.string = SupervisorDefaults.supervisorAllow.joined(separator: "\n")
        updatePrimaryButton()
    }

    @objc private func restoreWorkerAllow() {
        let commands = workspaces.project(forRepository: repositoryRoot)?.checkSettings?.checks.map(\.command) ?? []
        workerAllowArea.textView.string = SupervisorDefaults.workerAllow(checkCommands: commands).joined(separator: "\n")
    }

    @objc private func editChecks() {
        ProjectChecksSheet.present(
            repositoryRoot: repositoryRoot, on: panel, workspaces: workspaces, tasks: tasks,
            onSave: { [weak self] in self?.refreshChecksWarning(); self?.resizeToFit() })
    }

    @objc private func commit() {
        panel.makeFirstResponder(nil)
        guard let draft = currentDraft() else { return }
        do {
            if isEditing {
                if try supervisors.save(draft, forRepository: repositoryRoot) == .needsRestart { pendingRestart = true }
                if pendingRestart {
                    do {
                        try restartSupervisor(repositoryRoot)
                    } catch {
                        throw RestartFailure(reason: error.localizedDescription)
                    }
                    pendingRestart = false
                }
            } else {
                try supervisors.create(draft, forRepository: repositoryRoot)
            }
            close()
        } catch let failure as RestartFailure {
            show(error: "設定已儲存，但重新啟動主管失敗：\(failure.reason)。請再按一次重試，或關閉後從主管列重新啟動。")
        } catch {
            show(error: error.localizedDescription)
        }
    }

    private func show(error message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        updatePrimaryButton()
        resizeToFit()
    }

    @objc private func cancel() {
        close()
    }

    private func close() {
        panel.sheetParent?.endSheet(panel)
    }
}

private struct RestartFailure: Error {
    let reason: String
}

private struct TextArea {
    let scrollView: NSScrollView
    let textView: NSTextView
}

/// 讓表單從上方開始捲動。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
