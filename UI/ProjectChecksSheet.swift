import AppKit

/// 「{repository} 的檢查」sheet：編輯 Project 的檢查清單、自動執行與逾時，以及建立任務 worktree 後的初始化指令。
///
/// repository 還沒有 Project 時，按儲存才建立（並把已開著的任務 Workspace 補關聯上去）；取消不會留下空的 Project。
/// 不使用 NSAlert：驗證失敗要留在 sheet 內標出該列並保留輸入。
@MainActor
final class ProjectChecksSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    /// sheet 顯示期間保留參照，關閉後釋放。
    private static var presented: ProjectChecksSheet?
    private static let rowDragType = NSPasteboard.PasteboardType("com.splex.project-check-row")
    private static let nameColumn = NSUserInterfaceItemIdentifier("name")
    private static let commandColumn = NSUserInterfaceItemIdentifier("command")

    private let repositoryRoot: String
    private let workspaces: WorkspaceManager
    private let tasks: TaskManager
    private let onSave: (() -> Void)?
    private let panel: NSPanel

    private var checks: [ProjectCheck]
    /// 驗證失敗而標紅的列（0 起算）；編輯過就清掉。
    private var invalidRow: Int?

    private let table = ChecksTableView()
    private let autoRunCheckbox = NSButton(checkboxWithTitle: "回答完成時自動執行", target: nil, action: nil)
    private let timeoutField = NSTextField(string: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let removeButton = NSButton(title: "－", target: nil, action: nil)
    private let setupScrollView = NSTextView.scrollableTextView()
    private var setupCommandView: NSTextView { setupScrollView.documentView as! NSTextView }
    private let setupTimeoutField = NSTextField(string: "")

    static func present(
        repositoryRoot: String, on window: NSWindow, workspaces: WorkspaceManager, tasks: TaskManager,
        onSave: (() -> Void)? = nil
    ) {
        guard presented == nil else { return }
        let sheet = ProjectChecksSheet(
            repositoryRoot: repositoryRoot, workspaces: workspaces, tasks: tasks, onSave: onSave)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in presented = nil }
    }

    private init(repositoryRoot: String, workspaces: WorkspaceManager, tasks: TaskManager, onSave: (() -> Void)?) {
        self.repositoryRoot = repositoryRoot
        self.workspaces = workspaces
        self.tasks = tasks
        self.onSave = onSave
        let settings = workspaces.project(forRepository: repositoryRoot)?.checkSettings ?? ProjectCheckSettings()
        checks = settings.checks
        panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        panel.contentView = makeContentView(settings: settings)
        updateButtons()
        resizeToFit()
    }

    private func resizeToFit() {
        guard let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        panel.setContentSize(contentView.fittingSize)
    }

    // MARK: - 版面

    private func makeContentView(settings: ProjectCheckSettings) -> NSView {
        let name = (repositoryRoot as NSString).lastPathComponent
        let title = NSTextField(labelWithString: "\(name) 的檢查")
        title.font = Typography.textEmphasized

        configureTable()
        let scrollView = NSScrollView()
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.widthAnchor.constraint(equalToConstant: 520).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: 170).isActive = true

        let addButton = NSButton(title: "＋", target: self, action: #selector(addRow))
        removeButton.target = self
        removeButton.action = #selector(removeRow)
        for (button, label) in [(addButton, "新增檢查"), (removeButton, "刪除檢查")] {
            button.bezelStyle = .smallSquare
            button.font = Typography.text
            button.setAccessibilityLabel(label)
            button.toolTip = label
        }
        table.setAccessibilityLabel("檢查清單")
        let tableButtons = NSStackView(views: [addButton, removeButton])
        tableButtons.spacing = 4

        autoRunCheckbox.state = settings.runsAutomatically ? .on : .off
        autoRunCheckbox.font = Typography.text
        timeoutField.stringValue = String(settings.timeoutMinutes)
        timeoutField.font = Typography.data
        timeoutField.alignment = .right
        timeoutField.toolTip = "超過算失敗"
        timeoutField.delegate = self
        timeoutField.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let timeoutLabel = NSTextField(labelWithString: "逾時：")
        let minutesLabel = NSTextField(labelWithString: "分鐘")
        for label in [timeoutLabel, minutesLabel] {
            label.font = Typography.text
            label.toolTip = "超過算失敗"
        }
        let timeoutRow = NSStackView(views: [timeoutLabel, timeoutField, minutesLabel])
        timeoutRow.spacing = 4

        let setupSection = makeSetupSection(setup: workspaces.project(forRepository: repositoryRoot)?.worktreeSetup)

        let hint = NSTextField(wrappingLabelWithString: "依序執行，遇到失敗就停。任務 worktree 沒有被忽略的依賴時，把安裝或連結寫成第一項。")
        hint.font = Typography.text
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 520

        errorLabel.font = Typography.text
        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = 520
        errorLabel.isHidden = true

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.font = Typography.text
        let saveButton = NSButton(title: "儲存", target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        saveButton.font = Typography.text
        let buttons = NSStackView(views: [NSView(), cancelButton, saveButton])

        let stack = NSStackView(views: [title, scrollView, tableButtons, autoRunCheckbox, timeoutRow, hint, setupSection, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: scrollView.widthAnchor).isActive = true
        scrollView.trailingAnchor.constraint(
            lessThanOrEqualTo: stack.trailingAnchor, constant: -stack.edgeInsets.right).isActive = true
        return stack
    }

    /// 「建立 worktree 後先執行」：多行指令（約 3 行高）、逾時分鐘與可用的環境變數提示。
    private func makeSetupSection(setup: WorktreeSetup?) -> NSView {
        let heading = NSTextField(labelWithString: "建立 worktree 後先執行")
        heading.font = Typography.textEmphasized

        setupCommandView.string = setup?.command ?? ""
        setupCommandView.font = Typography.data
        setupCommandView.isRichText = false
        setupCommandView.isAutomaticQuoteSubstitutionEnabled = false
        setupCommandView.isAutomaticDashSubstitutionEnabled = false
        setupCommandView.isAutomaticTextReplacementEnabled = false
        setupCommandView.isAutomaticSpellingCorrectionEnabled = false
        setupCommandView.textContainerInset = NSSize(width: 2, height: 4)
        setupCommandView.setAccessibilityLabel("初始化指令")
        setupCommandView.delegate = self
        let scrollView = setupScrollView
        scrollView.borderType = .bezelBorder
        scrollView.widthAnchor.constraint(equalToConstant: 520).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: 60).isActive = true

        setupTimeoutField.stringValue = String(setup?.timeoutMinutes ?? WorktreeSetup(command: "").timeoutMinutes)
        setupTimeoutField.font = Typography.data
        setupTimeoutField.alignment = .right
        setupTimeoutField.setAccessibilityLabel("初始化逾時")
        setupTimeoutField.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let timeoutLabel = NSTextField(labelWithString: "逾時：")
        let minutesLabel = NSTextField(labelWithString: "分鐘")
        for label in [timeoutLabel, minutesLabel] { label.font = Typography.text }
        let timeoutRow = NSStackView(views: [timeoutLabel, setupTimeoutField, minutesLabel])
        timeoutRow.spacing = 4

        let hint = NSTextField(wrappingLabelWithString: "可用 $SPLEX_TASK_PORT（起始 port，可用到 +9）。留空表示不需要初始化。")
        hint.font = Typography.text
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 520

        let section = NSStackView(views: [heading, scrollView, timeoutRow, hint])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        return section
    }

    private func configureTable() {
        let nameColumn = NSTableColumn(identifier: Self.nameColumn)
        nameColumn.title = "名稱"
        nameColumn.headerCell.font = Typography.text
        nameColumn.width = 140
        let commandColumn = NSTableColumn(identifier: Self.commandColumn)
        commandColumn.title = "指令"
        commandColumn.headerCell.font = Typography.text
        commandColumn.width = 360
        table.addTableColumn(nameColumn)
        table.addTableColumn(commandColumn)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.allowsMultipleSelection = false
        table.registerForDraggedTypes([Self.rowDragType])
        table.draggingDestinationFeedbackStyle = .gap
        table.onMoveRow = { [weak self] offset in self?.moveSelectedRow(by: offset) }
        let menu = NSMenu()
        for (title, offset) in [("上移", -1), ("下移", 1)] {
            let item = NSMenuItem(title: title, action: #selector(moveRowFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = offset
            menu.addItem(item)
        }
        table.menu = menu
    }

    // MARK: - 表格

    func numberOfRows(in tableView: NSTableView) -> Int { checks.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn?.identifier else { return nil }
        let isCommand = column == Self.commandColumn
        let field = NSTextField(string: isCommand ? checks[row].command : checks[row].name)
        field.identifier = column
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.font = isCommand ? Typography.data : Typography.text
        field.placeholderString = isCommand ? "例如 make test" : "檢查 \(row + 1)"
        field.textColor = isCommand && row == invalidRow ? .systemRed : .labelColor
        field.target = self
        field.action = #selector(cellEdited(_:))
        field.delegate = self
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    /// 初始化指令欄裡的 Tab／Shift-Tab 換欄位，不插入 tab 字元。
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        TabKeyNavigation.moveFocus(from: textView, for: commandSelector)
    }

    /// 打字當下就寫回，儲存時不會漏掉還在編輯的內容。
    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField, field !== timeoutField { writeBack(field) }
    }

    @objc private func cellEdited(_ sender: NSTextField) {
        writeBack(sender)
    }

    private func writeBack(_ field: NSTextField) {
        let row = table.row(for: field)
        guard checks.indices.contains(row) else { return }
        if field.identifier == Self.commandColumn {
            checks[row].command = field.stringValue
            if row == invalidRow { invalidRow = nil; field.textColor = .labelColor }
        } else {
            checks[row].name = field.stringValue
        }
        errorLabel.isHidden = true
    }

    // 拖曳排序
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.rowDragType)
        return item
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        dropOperation == .above ? .move : []
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let text = info.draggingPasteboard.string(forType: Self.rowDragType), let source = Int(text),
              checks.indices.contains(source) else { return false }
        let destination = Self.destinationIndex(source: source, dropRow: row)
        move(from: source, to: destination)
        return true
    }

    /// 拖到第 `dropRow` 列「上方」；來源在它前面時，先移除來源會讓目標索引少 1。
    static func destinationIndex(source: Int, dropRow: Int) -> Int {
        source < dropRow ? dropRow - 1 : dropRow
    }

    private func move(from source: Int, to destination: Int) {
        guard checks.indices.contains(source), checks.indices.contains(destination), source != destination else { return }
        checks.insert(checks.remove(at: source), at: destination)
        if invalidRow == source { invalidRow = destination }
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: destination), byExtendingSelection: false)
    }

    private func moveSelectedRow(by offset: Int) {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0 else { return }
        move(from: row, to: row + offset)
    }

    @objc private func moveRowFromMenu(_ sender: NSMenuItem) {
        moveSelectedRow(by: sender.tag)
    }

    // MARK: - 動作

    private func updateButtons() {
        removeButton.isEnabled = table.selectedRow >= 0
    }

    @objc private func addRow() {
        checks.append(ProjectCheck(id: CheckID(), name: "", command: ""))
        table.reloadData()
        let row = checks.count - 1
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        table.editColumn(0, row: row, with: nil, select: true)
        errorLabel.isHidden = true
    }

    @objc private func removeRow() {
        let row = table.selectedRow
        guard checks.indices.contains(row) else { return }
        checks.remove(at: row)
        invalidRow = nil
        table.reloadData()
        if !checks.isEmpty {
            table.selectRowIndexes(IndexSet(integer: min(row, checks.count - 1)), byExtendingSelection: false)
        }
        updateButtons()
    }

    @objc private func save() {
        panel.makeFirstResponder(nil)
        // 逾時欄不是整數時用 0 交給 validated() 判斷，與「超出範圍」同一個錯誤。
        let timeout = Int(timeoutField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        let settings = ProjectCheckSettings(
            checks: checks, runsAutomatically: autoRunCheckbox.state == .on, timeoutMinutes: timeout)
        let cleanedSettings: ProjectCheckSettings
        switch settings.validated() {
        case .failure(let problem):
            show(problem)
            return
        case .success(let cleaned):
            cleanedSettings = cleaned
        }
        // 兩份設定都通過才一起寫入；初始化失敗時檢查也不存。
        let setup: WorktreeSetup?
        switch validatedSetup() {
        case .failure:
            let range = WorktreeSetup.timeoutRange
            showError("初始化逾時必須是 \(range.lowerBound)～\(range.upperBound) 分鐘。")
            return
        case .success(let cleaned):
            setup = cleaned
        }
        let isNewProject = workspaces.project(forRepository: repositoryRoot) == nil
        _ = workspaces.saveCheckSettings(cleanedSettings, forRepository: repositoryRoot)
        let projectID = workspaces.saveWorktreeSetup(setup, forRepository: repositoryRoot)
        if isNewProject { tasks.linkTaskWorkspaces(ofRepository: repositoryRoot, toProject: projectID) }
        onSave?()
        close()
    }

    /// 空白指令代表「不需要初始化」：不檢查逾時，成功值為 `nil`（清除既有設定）。
    private func validatedSetup() -> Result<WorktreeSetup?, WorktreeSetup.Problem> {
        let command = setupCommandView.string
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .success(nil) }
        let timeout = Int(setupTimeoutField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        return WorktreeSetup(command: command, timeoutMinutes: timeout).validated().map { $0 }
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        resizeToFit()
    }

    private func show(_ problem: ProjectCheckSettings.Problem) {
        switch problem {
        case .emptyCommand(let row):
            invalidRow = row - 1
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
            table.scrollRowToVisible(row - 1)
            errorLabel.stringValue = "第 \(row) 列的指令不能是空白。"
        case .invalidTimeout:
            let range = ProjectCheckSettings.timeoutRange
            errorLabel.stringValue = "逾時必須是 \(range.lowerBound)～\(range.upperBound) 的整數。"
        }
        showError(errorLabel.stringValue)
    }

    @objc private func cancel() {
        close()
    }

    private func close() {
        panel.sheetParent?.endSheet(panel)
    }
}

/// 表格：⌥↑／⌥↓ 移動選取的列，讓排序不必靠滑鼠。
@MainActor
private final class ChecksTableView: NSTableView {
    var onMoveRow: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        // 方向鍵事件一定帶 .function（數字鍵盤的還帶 .numericPad），開著 Caps Lock 時還帶 .capsLock；
        // 比對前要先拿掉，否則 ⌥ 永遠對不上。
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.function, .numericPad, .capsLock])
        if modifiers == .option, let special = event.specialKey, special == .upArrow || special == .downArrow {
            onMoveRow?(special == .upArrow ? -1 : 1)
            return
        }
        super.keyDown(with: event)
    }
}
