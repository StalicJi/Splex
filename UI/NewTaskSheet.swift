import AppKit

/// 「新任務」sheet：Repository、基底 branch、Agent、名稱、任務描述、驗收條件與檢查；即時預覽會建立的 branch 與 worktree 路徑。
///
/// 建立失敗時在 sheet 內顯示原因並保留輸入內容。
/// 描述欄按 Return 換行，⌘Return 送出。
@MainActor
final class NewTaskSheet: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    typealias RepositoryPicker = @MainActor (NSWindow, String, @escaping @MainActor (URL) -> Void) -> Void

    struct IssueInput {
        let handoff: IssueHandoff
        let directory: String?
        let checkRepository: (String) async -> String?
        var pickRepository: RepositoryPicker = NewTaskSheet.pickRepository
    }

    /// sheet 顯示期間保留參照，關閉後釋放。
    private static var presented: NewTaskSheet?

    private let tasks: TaskManager
    private let workspaces: WorkspaceManager
    private let panel: CommandReturnPanel
    private let issue: IssueInput?
    private var checkingIssueRepository = false
    private var createdTaskID: TaskID?

    private let repositoryLabel = NSTextField(labelWithString: "")
    private let branchPopup = NSPopUpButton()
    private let agentPopup = NSPopUpButton()
    private let nameField = NSTextField(string: "")
    private let promptView: NSTextView
    private let promptScrollView: NSScrollView
    private let criteriaView: NSTextView
    private let criteriaScrollView: NSScrollView
    private let criteriaHintLabel = NSTextField(wrappingLabelWithString: "")
    private let checksLabel = NSTextField(labelWithString: "")
    private let previewLabel = NSTextField(wrappingLabelWithString: "")
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let createButton = NSButton(title: "建立", target: nil, action: nil)
    private var draftControls: [NSControl] = []

    private var repositoryRoot = ""
    private var previewTask: Task<Void, Never>?
    /// 建立中的工作；取消時中止子程序，由 TaskManager 負責回復。
    private var createTask: Task<Void, Never>?
    private var isCreating: Bool { createTask != nil }
    private var problem: String? = "請選擇 Repository。"

    /// `directory`：作用中終端機所在的目錄，用來找預設的 repository。
    static func present(
        tasks: TaskManager, workspaces: WorkspaceManager, directory: String?, window: NSWindow,
        issue: IssueInput? = nil, onCreated: ((TaskID) -> Void)? = nil
    ) {
        guard presented == nil else { return }
        let sheet = NewTaskSheet(tasks: tasks, workspaces: workspaces, issue: issue)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in
            presented?.previewTask?.cancel()
            presented = nil
            if let id = sheet.createdTaskID { onCreated?(id) }
        }
        if issue != nil {
            sheet.panel.makeFirstResponder(sheet.promptView)
            sheet.promptView.setSelectedRange(NSRange(location: 0, length: 0))
        } else {
            sheet.panel.makeFirstResponder(sheet.nameField)
        }
        if let directory { sheet.loadDefaults(forDirectory: directory) }
    }

    private init(tasks: TaskManager, workspaces: WorkspaceManager, issue: IssueInput?) {
        self.tasks = tasks
        self.workspaces = workspaces
        self.issue = issue
        promptScrollView = NSTextView.scrollableTextView()
        promptView = promptScrollView.documentView as! NSTextView
        criteriaScrollView = NSTextView.scrollableTextView()
        criteriaView = criteriaScrollView.documentView as! NSTextView
        panel = CommandReturnPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        if let issue {
            nameField.stringValue = issue.handoff.taskName
            promptView.string = issue.handoff.prompt
        }
        panel.onCommandReturn = { [weak self] in self?.create() }
        panel.contentView = makeContentView()
        updateState()
    }

    private func resizeToFit() {
        guard let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        panel.setContentSize(contentView.fittingSize)
    }

    // MARK: - 版面

    private func makeContentView() -> NSView {
        let title = NSTextField(labelWithString: "新任務")
        title.font = .boldSystemFont(ofSize: 13)

        let chooseButton = NSButton(title: "選擇…", target: self, action: #selector(chooseRepository))
        repositoryLabel.lineBreakMode = .byTruncatingMiddle
        repositoryLabel.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let repositoryRow = NSStackView(views: [repositoryLabel, chooseButton])

        branchPopup.target = self
        branchPopup.action = #selector(inputChanged)
        agentPopup.addItems(withTitles: TaskAgent.allCases.map(\.rawValue))
        agentPopup.target = self
        agentPopup.action = #selector(inputChanged)
        nameField.placeholderString = "任務名稱"
        nameField.delegate = self
        nameField.widthAnchor.constraint(equalToConstant: 380).isActive = true

        promptScrollView.borderType = .bezelBorder
        promptScrollView.widthAnchor.constraint(equalToConstant: 380).isActive = true
        promptScrollView.heightAnchor.constraint(equalToConstant: issue == nil ? 120 : 200).isActive = true
        promptView.font = Typography.text
        promptView.isRichText = false
        promptView.isAutomaticQuoteSubstitutionEnabled = false
        promptView.isAutomaticDashSubstitutionEnabled = false
        promptView.allowsUndo = true
        promptView.delegate = self

        criteriaScrollView.borderType = .bezelBorder
        criteriaScrollView.widthAnchor.constraint(equalToConstant: 380).isActive = true
        criteriaScrollView.heightAnchor.constraint(equalToConstant: 64).isActive = true
        criteriaView.identifier = NSUserInterfaceItemIdentifier("acceptanceCriteria")
        criteriaView.font = Typography.text
        criteriaView.isRichText = false
        criteriaView.isAutomaticQuoteSubstitutionEnabled = false
        criteriaView.isAutomaticDashSubstitutionEnabled = false
        criteriaView.allowsUndo = true
        criteriaView.delegate = self

        configureHint(criteriaHintLabel)
        updateCriteriaHint()
        checksLabel.font = Typography.text
        checksLabel.lineBreakMode = .byTruncatingTail
        checksLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let editChecksButton = NSButton(title: "編輯檢查…", target: self, action: #selector(editChecks))
        editChecksButton.font = Typography.text
        let setupButton = NSButton(title: "Worktree 初始化…", target: self, action: #selector(editWorktreeSetup))
        setupButton.font = Typography.text
        draftControls = [chooseButton, branchPopup, agentPopup, nameField, editChecksButton, setupButton]
        let checksRow = NSStackView(views: [checksLabel, editChecksButton, setupButton])
        checksRow.spacing = 12
        updateChecksLine()
        for label in [previewLabel, problemLabel] {
            label.font = .systemFont(ofSize: 11)
            label.preferredMaxLayoutWidth = 380
        }
        previewLabel.textColor = .secondaryLabelColor
        problemLabel.textColor = .secondaryLabelColor

        var rows: [[NSView]] = []
        if let issue {
            let byline = label(issue.handoff.byline)
            byline.lineBreakMode = .byTruncatingTail
            byline.toolTip = byline.stringValue
            byline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            rows.append([label("單據："), byline])
        }
        rows += [
            [label("Repository："), repositoryRow],
            [label("基底 branch："), branchPopup],
            [label("Agent："), agentPopup],
            [label("名稱："), nameField],
            [NSGridCell.emptyContentView, previewLabel],
            [label("任務描述："), promptScrollView],
        ]
        if issue != nil {
            let notice = label("單據內容是別人寫的，建立前請先看過。")
            configureHint(notice)
            rows.append([NSGridCell.emptyContentView, notice])
        }
        rows += [
            [label("驗收條件：", font: Typography.text), criteriaScrollView],
            [NSGridCell.emptyContentView, criteriaHintLabel],
            [label("檢查：", font: Typography.text), checksRow],
            [NSGridCell.emptyContentView, problemLabel],
        ]
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        // 文字框沒有文字基線，以基線對齊會讓標籤浮在文字框上方，這一列改成上緣對齊。
        for box in [promptScrollView, criteriaScrollView] {
            if let boxRow = grid.cell(for: box)?.row {
                boxRow.rowAlignment = .none
                boxRow.yPlacement = .top
            }
        }

        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = 520
        errorLabel.isHidden = true

        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        createButton.target = self
        createButton.action = #selector(create)
        createButton.toolTip = "⌘Return"
        let buttons = NSStackView(views: [progress, NSView(), cancelButton, createButton])

        let stack = NSStackView(views: [title, grid, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        // 與 Workspace 設定 sheet 相同：明確要求右側留白，sheet 寬度才包含右邊界。
        grid.trailingAnchor.constraint(
            lessThanOrEqualTo: stack.trailingAnchor, constant: -stack.edgeInsets.right).isActive = true
        return stack
    }

    private func label(_ text: String, font: NSFont? = nil) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        if let font { field.font = font }
        return field
    }

    private func configureHint(_ field: NSTextField) {
        field.textColor = .secondaryLabelColor
        field.font = Typography.text
        field.preferredMaxLayoutWidth = 380
    }

    private func updateCriteriaHint() {
        criteriaHintLabel.stringValue = "描述、驗收條件與檢查清單會一起送給 \(selectedAgent.rawValue)。驗收條件選填，一行一條。"
    }

    /// 顯示建立任務當下 Project 的檢查名稱；沒有設定時寫「未設定」。
    private func updateChecksLine() {
        let names = workspaces.project(forRepository: repositoryRoot)?.checkSettings?.checks.map(\.name) ?? []
        checksLabel.stringValue = names.isEmpty ? "未設定" : names.joined(separator: " → ")
        checksLabel.toolTip = checksLabel.stringValue
    }

    private var selectedAgent: TaskAgent {
        agentPopup.titleOfSelectedItem.flatMap(TaskAgent.init(rawValue:)) ?? .claude
    }

    // MARK: - 內容

    private var draft: TaskManager.Draft {
        TaskManager.Draft(
            repositoryRoot: repositoryRoot, baseBranch: branchPopup.titleOfSelectedItem ?? "",
            name: nameField.stringValue, prompt: promptView.string,
            agentType: selectedAgent, acceptanceCriteria: TaskBrief.normalizedCriteria(criteriaView.string),
            issueURL: issue?.handoff.url)
    }

    private func loadDefaults(forDirectory directory: String) {
        Task { [weak self] in
            guard let self, let defaults = await tasks.formDefaults(forDirectory: directory) else { return }
            apply(defaults)
        }
    }

    private func apply(_ defaults: TaskFormDefaults) {
        repositoryRoot = defaults.repositoryRoot
        repositoryLabel.stringValue = defaults.repositoryRoot
        repositoryLabel.toolTip = defaults.repositoryRoot
        branchPopup.removeAllItems()
        branchPopup.addItems(withTitles: defaults.branches)
        branchPopup.selectItem(withTitle: defaults.baseBranch)
        updateChecksLine()
        schedulePreview()
    }

    /// 欄位改變時重新預覽；前一次還沒完成的預覽直接取消。
    private func schedulePreview() {
        updateCriteriaHint()
        previewTask?.cancel()
        let draft = draft
        previewTask = Task { [weak self] in
            guard let self else { return }
            let preview = await tasks.preview(draft)
            guard !Task.isCancelled else { return }
            show(preview, hasName: !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func show(_ preview: TaskPreview, hasName: Bool) {
        let path = (preview.worktreePath as NSString).abbreviatingWithTildeInPath
        previewLabel.stringValue = hasName ? "會建立 branch \(preview.branch)，worktree 放在 \(path)" : ""
        problem = preview.problem
        updateState()
    }

    private func updateState() {
        problemLabel.stringValue = problem ?? ""
        problemLabel.isHidden = problem == nil
        previewLabel.isHidden = previewLabel.stringValue.isEmpty
        createButton.isEnabled = problem == nil && !isCreating
        resizeToFit()
    }

    private func setIssueDraftEditable(_ editable: Bool) {
        guard issue != nil else { return }
        if !editable, nameField.currentEditor() != nil { panel.makeFirstResponder(nil) }
        for control in draftControls { control.isEnabled = editable }
        promptView.isEditable = editable
        criteriaView.isEditable = editable
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        resizeToFit()
    }

    // MARK: - 動作

    func controlTextDidChange(_ notification: Notification) {
        schedulePreview()
    }

    func textDidChange(_ notification: Notification) {
        schedulePreview()
    }

    @objc private func inputChanged() {
        schedulePreview()
    }

    @objc private func editChecks() {
        guard !repositoryRoot.isEmpty else {
            showError("請先選擇 Repository。")
            return
        }
        ProjectChecksSheet.present(
            repositoryRoot: repositoryRoot, on: panel, workspaces: workspaces, tasks: tasks,
            onSave: { [weak self] in self?.updateChecksLine() })
    }

    @objc private func editWorktreeSetup() {
        guard !repositoryRoot.isEmpty else {
            showError("請先選擇 Repository。")
            return
        }
        WorktreeSetupSheet.present(repositoryRoot: repositoryRoot, on: panel, workspaces: workspaces, tasks: tasks)
    }

    @objc private func chooseRepository() {
        let pick = issue?.pickRepository ?? Self.pickRepository
        pick(panel, repositoryRoot) { [weak self] url in
            guard let self else { return }
            Task {
                let defaults = await self.tasks.formDefaults(forDirectory: url.path)
                guard self.issue == nil || !self.isCreating else { return }
                guard let defaults else {
                    self.showError("\(url.path) 不在 Git repository 內。")
                    return
                }
                self.errorLabel.isHidden = true
                self.apply(defaults)
            }
        }
    }

    static func pickRepository(on panel: NSWindow, directory: String, onPick: @escaping @MainActor (URL) -> Void) {
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.allowsMultipleSelection = false
        if !directory.isEmpty { openPanel.directoryURL = URL(fileURLWithPath: directory) }
        openPanel.beginSheetModal(for: panel) { response in
            if response == .OK, let url = openPanel.url { onPick(url) }
        }
    }

    @objc private func create() {
        guard !isCreating, createButton.isEnabled else { return }
        setIssueDraftEditable(false)
        let draft = draft
        errorLabel.isHidden = true
        progress.startAnimation(nil)
        createTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let issue {
                    let problem = await issue.checkRepository(draft.repositoryRoot)
                    checkingIssueRepository = false
                    try Task.checkCancellation()
                    if let problem { throw TaskManagerError.invalidDraft(problem) }
                }
                createdTaskID = try await tasks.create(draft)
                close()
            } catch is CancellationError {
                close()
            } catch {
                createTask = nil
                progress.stopAnimation(nil)
                setIssueDraftEditable(true)
                showError((error as? WorktreeSetupError)?.formMessage ?? TaskManager.describe(error))
                updateState()
            }
        }
        checkingIssueRepository = issue != nil
        updateState()
    }

    /// 建立中按取消：中止建立，回復完成後才關閉 sheet。
    @objc private func cancel() {
        if let createTask {
            createTask.cancel()
            if checkingIssueRepository { close() }
            return
        }
        close()
    }

    private func close() {
        panel.sheetParent?.endSheet(panel)
    }
}

/// ⌘Return 送出的 sheet。不用按鈕的 keyEquivalent：以 Return 為快捷鍵的按鈕會被視窗當成預設按鈕，
/// 預設按鈕的快捷鍵在 sheet 不是 key window 時（例如 App 在背景）會被 AppKit 停用，行為因此隨狀態改變。
private final class CommandReturnPanel: NSPanel {
    var onCommandReturn: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\r", modifiers == .command, let onCommandReturn {
            onCommandReturn()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
