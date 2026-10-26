import AppKit

/// 「新任務」sheet：Repository、基底 branch、Agent、名稱、任務描述；即時預覽會建立的 branch 與 worktree 路徑。
///
/// 不使用 NSAlert：建立失敗時要在 sheet 內顯示 git 的錯誤並保留輸入內容。
/// 描述欄按 Return 換行，⌘Return 送出。
@MainActor
final class NewTaskSheet: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    /// sheet 顯示期間保留參照，關閉後釋放。
    private static var presented: NewTaskSheet?

    private let tasks: TaskManager
    private let panel: CommandReturnPanel

    private let repositoryLabel = NSTextField(labelWithString: "")
    private let branchPopup = NSPopUpButton()
    private let agentPopup = NSPopUpButton()
    private let nameField = NSTextField(string: "")
    private let promptView: NSTextView
    private let promptScrollView: NSScrollView
    private let promptHintLabel = NSTextField(wrappingLabelWithString: "")
    private let previewLabel = NSTextField(wrappingLabelWithString: "")
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let createButton = NSButton(title: "建立", target: nil, action: nil)

    private var repositoryRoot = ""
    private var previewTask: Task<Void, Never>?
    /// 建立中的工作；取消時中止它（git 子程序會被結束，TaskManager 負責回復）。
    private var createTask: Task<Void, Never>?
    private var isCreating: Bool { createTask != nil }
    private var problem: String? = "請選擇 Repository。"

    /// `directory`：作用中終端機所在的目錄，用來找預設的 repository。
    static func present(tasks: TaskManager, directory: String?, window: NSWindow) {
        guard presented == nil else { return }
        let sheet = NewTaskSheet(tasks: tasks)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in
            presented?.previewTask?.cancel()
            presented = nil
        }
        sheet.panel.makeFirstResponder(sheet.nameField)
        if let directory { sheet.loadDefaults(forDirectory: directory) }
    }

    private init(tasks: TaskManager) {
        self.tasks = tasks
        promptScrollView = NSTextView.scrollableTextView()
        promptView = promptScrollView.documentView as! NSTextView
        panel = CommandReturnPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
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
        promptScrollView.heightAnchor.constraint(equalToConstant: 120).isActive = true
        promptView.font = Typography.text
        promptView.isRichText = false
        promptView.isAutomaticQuoteSubstitutionEnabled = false
        promptView.isAutomaticDashSubstitutionEnabled = false
        promptView.allowsUndo = true
        promptView.delegate = self

        configureHint(promptHintLabel)
        updatePromptHint()
        for label in [previewLabel, problemLabel] {
            label.font = .systemFont(ofSize: 11)
            label.preferredMaxLayoutWidth = 380
        }
        previewLabel.textColor = .secondaryLabelColor
        problemLabel.textColor = .secondaryLabelColor

        let grid = NSGridView(views: [
            [label("Repository："), repositoryRow],
            [label("基底 branch："), branchPopup],
            [label("Agent："), agentPopup],
            [label("名稱："), nameField],
            [NSGridCell.emptyContentView, previewLabel],
            [label("任務描述："), promptScrollView],
            [NSGridCell.emptyContentView, promptHintLabel],
            [NSGridCell.emptyContentView, problemLabel],
        ])
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        // 文字框沒有文字基線，以基線對齊會讓標籤浮在文字框上方，這一列改成上緣對齊。
        if let promptRow = grid.cell(for: promptScrollView)?.row {
            promptRow.rowAlignment = .none
            promptRow.yPlacement = .top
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

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func configureHint(_ field: NSTextField) {
        field.textColor = .secondaryLabelColor
        field.font = .systemFont(ofSize: 11)
        field.preferredMaxLayoutWidth = 380
    }

    private func updatePromptHint() {
        promptHintLabel.stringValue = "描述會成為 \(selectedAgent.rawValue) 的第一個 prompt。Return 換行，⌘Return 建立。"
    }

    private var selectedAgent: TaskAgent {
        agentPopup.titleOfSelectedItem.flatMap(TaskAgent.init(rawValue:)) ?? .claude
    }

    // MARK: - 內容

    private var draft: TaskManager.Draft {
        TaskManager.Draft(
            repositoryRoot: repositoryRoot, baseBranch: branchPopup.titleOfSelectedItem ?? "",
            name: nameField.stringValue, prompt: promptView.string,
            agentType: selectedAgent)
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
        schedulePreview()
    }

    /// 欄位改變時重新預覽；前一次還沒完成的預覽直接取消。
    private func schedulePreview() {
        updatePromptHint()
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

    @objc private func chooseRepository() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.allowsMultipleSelection = false
        if !repositoryRoot.isEmpty { openPanel.directoryURL = URL(fileURLWithPath: repositoryRoot) }
        openPanel.beginSheetModal(for: panel) { [weak self] response in
            guard response == .OK, let url = openPanel.url, let self else { return }
            Task {
                guard let defaults = await self.tasks.formDefaults(forDirectory: url.path) else {
                    self.showError("\(url.path) 不在 Git repository 內。")
                    return
                }
                self.errorLabel.isHidden = true
                self.apply(defaults)
            }
        }
    }

    @objc private func create() {
        guard createButton.isEnabled else { return }
        let draft = draft
        errorLabel.isHidden = true
        progress.startAnimation(nil)
        createTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await tasks.create(draft)
                close()
            } catch is CancellationError {
                close()
            } catch {
                createTask = nil
                progress.stopAnimation(nil)
                showError(TaskManager.describe(error))
                updateState()
            }
        }
        updateState()
    }

    /// 建立中按取消：中止建立，回復完成後才關閉 sheet。
    @objc private func cancel() {
        if let createTask {
            createTask.cancel()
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
