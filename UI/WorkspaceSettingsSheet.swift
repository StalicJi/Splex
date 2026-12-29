import AppKit

/// 「Workspace 設定」sheet：名稱、工作目錄、預設指令、環境變數，以及關聯的 Project。
///
/// 不使用 NSAlert：環境變數格式錯誤或目錄不存在時，要在 sheet 內顯示錯誤並保留輸入內容，
/// 而 NSAlert 按下按鈕後一定會關閉。
@MainActor
final class WorkspaceSettingsSheet: NSObject, NSTextFieldDelegate {
    /// sheet 顯示期間保留參照，關閉後釋放。
    private static var presented: WorkspaceSettingsSheet?

    private let workspaceID: WorkspaceID
    private let manager: WorkspaceManager
    private let tasks: TaskManager?
    private let panel: NSPanel
    private let originalProject: ProjectModel?
    private let initialDirectory: String

    private struct ProjectInput {
        let name: String
        let environment: String
    }

    private var projectInputs: [ProjectRelinkTarget: ProjectInput] = [:]
    private var displayedProject: ProjectRelinkTarget?
    private var manualRelinkChoice: Bool?

    private let nameField = NSTextField(string: "")
    private let directoryField = NSTextField(string: "")
    private let commandField = NSTextField(string: "")
    private let environmentEditor = EnvironmentEditor()
    private let linkProjectCheckbox = NSButton(checkboxWithTitle: "關聯 Project", target: nil, action: nil)
    private let relinkWarning = NSTextField(wrappingLabelWithString: "")
    private let relinkCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var relinkRow: NSGridRow?
    private let projectNameField = NSTextField(string: "")
    private let projectEnvironmentEditor = EnvironmentEditor()
    private let sharedProjectLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    static func present(for workspaceID: WorkspaceID, manager: WorkspaceManager, tasks: TaskManager?, window: NSWindow) {
        guard presented == nil, let draft = manager.settingsDraft(for: workspaceID) else { return }
        let sheet = WorkspaceSettingsSheet(workspaceID: workspaceID, manager: manager, tasks: tasks, draft: draft)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in
            presented = nil
        }
        sheet.panel.makeFirstResponder(sheet.nameField)
    }

    private init(workspaceID: WorkspaceID, manager: WorkspaceManager, tasks: TaskManager?, draft: WorkspaceSettingsDraft) {
        self.workspaceID = workspaceID
        self.manager = manager
        self.tasks = tasks
        let project = manager.project(manager.workspace(workspaceID)?.projectID)
        originalProject = project
        displayedProject = project.map { .existing($0.id) }
        initialDirectory = (draft.workingDirectory as NSString).standardizingPath
        panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        panel.contentView = makeContentView()
        fill(with: draft)
        updateRelink()
    }

    /// 內容高度會隨錯誤訊息、Project 說明顯示與否而改變。
    private func resizeToFit() {
        guard let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        panel.setContentSize(contentView.fittingSize)
    }

    // MARK: - 版面

    private func makeContentView() -> NSView {
        let title = NSTextField(labelWithString: "Workspace 設定")
        title.font = .boldSystemFont(ofSize: 13)

        let chooseButton = NSButton(title: "選擇…", target: self, action: #selector(chooseDirectory))
        let directoryRow = NSStackView(views: [directoryField, chooseButton])
        commandField.placeholderString = "使用登入 Shell"
        nameField.placeholderString = "名稱"
        directoryField.delegate = self
        linkProjectCheckbox.target = self
        linkProjectCheckbox.action = #selector(linkProjectChanged)
        relinkCheckbox.target = self
        relinkCheckbox.action = #selector(relinkChoiceChanged)
        relinkCheckbox.lineBreakMode = .byTruncatingMiddle
        styleHint(relinkWarning)
        let relinkNote = hint("已開啟的終端機會留在原本的資料夾；之後從那裡開的新終端機，也會使用新 Project 的環境變數。")
        let relinkSection = NSStackView(views: [relinkWarning, relinkCheckbox, relinkNote])
        relinkSection.orientation = .vertical
        relinkSection.alignment = .leading
        relinkSection.spacing = 6
        relinkSection.widthAnchor.constraint(equalToConstant: 380).isActive = true
        for view in [relinkWarning, relinkCheckbox, relinkNote] as [NSView] {
            view.widthAnchor.constraint(equalTo: relinkSection.widthAnchor).isActive = true
        }

        let grid = NSGridView(views: [
            [label("名稱："), nameField],
            [label("工作目錄："), directoryRow],
            [NSGridCell.emptyContentView, hint("沒有開啟中的終端機時，新 Tab 與重新啟動使用這個目錄。")],
            [label("預設指令："), commandField],
            [NSGridCell.emptyContentView, hint("例如 claude。指定指令時，指令結束後窗格會保留畫面，按任意鍵才關閉。")],
            [label("環境變數："), environmentEditor.view],
            [NSGridCell.emptyContentView, hint("每行一個 NAME=value，# 開頭為註解。同名時優先於 Project 的設定。")],
            [NSGridCell.emptyContentView, linkProjectCheckbox],
            [NSGridCell.emptyContentView, relinkSection],
            [label("Project 名稱："), projectNameField],
            [label("Project 環境變數："), projectEnvironmentEditor.view],
            [NSGridCell.emptyContentView, sharedProjectLabel],
        ])
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        // 關聯 Project 的勾選框前多留一點距離，區隔 Workspace 與 Project 的設定。
        grid.row(at: 7).topPadding = 10
        relinkRow = grid.row(at: 8)

        for field in [nameField, commandField, projectNameField] {
            field.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        directoryField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        styleHint(sharedProjectLabel)

        let footnote = hint("設定只套用到之後啟動的終端機，執行中的終端機不受影響。")
        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = 520
        errorLabel.isHidden = true

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton(title: "儲存", target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancelButton, saveButton])

        let stack = NSStackView(views: [title, grid, footnote, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        // alignment 為 .leading 時，stack 右側的 edgeInsets 只是弱 constraint，fittingSize 不會算進去，
        // 面板會剛好貼齊表格右緣。明確要求右側留白，sheet 寬度才包含右邊界。
        grid.trailingAnchor.constraint(
            lessThanOrEqualTo: stack.trailingAnchor, constant: -stack.edgeInsets.right).isActive = true
        return stack
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func hint(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        styleHint(field)
        return field
    }

    private func styleHint(_ field: NSTextField) {
        field.textColor = .secondaryLabelColor
        field.font = .systemFont(ofSize: 11)
        field.preferredMaxLayoutWidth = 380
    }

    // MARK: - 內容

    private func fill(with draft: WorkspaceSettingsDraft) {
        nameField.stringValue = draft.name
        directoryField.stringValue = draft.workingDirectory
        commandField.stringValue = draft.defaultCommand
        environmentEditor.text = EnvironmentText.format(draft.environment)
        linkProjectCheckbox.state = draft.project == nil ? .off : .on
        if let project = draft.project {
            fillProject(project)
        }
        updateSharing(for: originalProject?.id)
    }

    private func updateSharing(for projectID: ProjectID?) {
        let sharing = manager.otherWorkspaceNames(sharing: projectID, excluding: workspaceID)
        sharedProjectLabel.stringValue = sharing.isEmpty
            ? "" : "這個 Project 也被「\(sharing.joined(separator: "」、「"))」使用，修改會一併影響它們。"
    }

    private func fillProject(_ project: ProjectSettingsDraft) {
        projectNameField.stringValue = project.name
        projectEnvironmentEditor.text = EnvironmentText.format(project.environment)
    }

    private func updateProjectFieldsEnabled() {
        let linked = linkProjectCheckbox.state == .on
        projectNameField.isEnabled = linked
        projectEnvironmentEditor.isEnabled = linked
        sharedProjectLabel.isHidden = !linked || sharedProjectLabel.stringValue.isEmpty
    }

    private var directoryInput: String {
        directoryField.currentEditor()?.string ?? directoryField.stringValue
    }

    private func updateRelink() {
        let directory = (directoryInput as NSString).standardizingPath
        let linked = linkProjectCheckbox.state == .on
        let target = originalProject.flatMap { original in
            linked && tasks?.task(forWorkspace: workspaceID) == nil
                ? manager.relinkTarget(outside: original, directory: directory) : nil
        }
        relinkRow?.isHidden = target == nil
        // AppKit 的文字欄位外框會比版面對齊範圍多 2pt，提醒出現時替外框預留空間。
        relinkRow?.gridView?.column(at: 1).trailingPadding = target == nil ? 0 : 2
        if let originalProject, let target {
            let path = (originalProject.rootDirectory as NSString).abbreviatingWithTildeInPath
            relinkWarning.stringValue = "工作目錄不在 Project「\(originalProject.name)」的資料夾（\(path)）底下。"
            relinkCheckbox.title = "改關聯到「\(manager.projectSettings(for: target).name)」的 Project"
            relinkCheckbox.state = (manualRelinkChoice ?? (directory != initialDirectory)) ? .on : .off
        } else {
            relinkCheckbox.state = .off
        }

        let original = originalProject.map { ProjectRelinkTarget.existing($0.id) }
        if linked && originalProject == nil {
            switchProject(to: manager.firstLinkTarget(directory: directory))
        } else {
            switchProject(to: relinkCheckbox.state == .on ? target : original)
        }
        updateProjectFieldsEnabled()
        resizeToFit()
    }

    private func projectInput(for target: ProjectRelinkTarget) -> ProjectInput {
        let project = manager.projectSettings(for: target)
        return ProjectInput(name: project.name, environment: EnvironmentText.format(project.environment))
    }

    private func switchProject(to target: ProjectRelinkTarget?) {
        guard let target, target != displayedProject else { return }
        // 開啟目錄選擇器時，Project 名稱可能還在 field editor 裡。先結束編輯，再保存舊文字並換入新對象的內容。
        if projectNameField.currentEditor() != nil {
            panel.makeFirstResponder(nil)
        }
        if let displayedProject {
            projectInputs[displayedProject] = ProjectInput(
                name: projectNameField.stringValue, environment: projectEnvironmentEditor.text)
        }
        displayedProject = target
        let input = projectInputs[target] ?? projectInput(for: target)
        projectNameField.stringValue = input.name
        projectEnvironmentEditor.text = input.environment
        if case .existing(let id) = target {
            updateSharing(for: id)
        } else {
            updateSharing(for: nil)
        }
    }

    /// 從表單組回設定；環境變數格式錯誤時回傳 nil 並顯示錯誤。
    private func makeDraft() -> WorkspaceSettingsDraft? {
        do {
            let environment = try parse(environmentEditor, label: "環境變數")
            var project: ProjectSettingsDraft?
            if linkProjectCheckbox.state == .on {
                project = ProjectSettingsDraft(
                    name: projectNameField.stringValue,
                    environment: try parse(projectEnvironmentEditor, label: "Project 環境變數"))
            }
            return WorkspaceSettingsDraft(
                name: nameField.stringValue,
                workingDirectory: directoryInput,
                defaultCommand: commandField.stringValue,
                environment: environment,
                project: project,
                relinkTarget: project == nil ? nil : displayedProject)
        } catch {
            showError(error.localizedDescription)
            return nil
        }
    }

    private func parse(_ editor: EnvironmentEditor, label: String) throws -> [String: String] {
        do {
            return try EnvironmentText.parse(editor.text)
        } catch {
            editor.focus(in: panel)
            throw SettingsFormError(message: "\(label)：\(error.localizedDescription)")
        }
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        resizeToFit()
    }

    // MARK: - 動作

    @objc private func linkProjectChanged() {
        if let originalProject, linkProjectCheckbox.state == .on,
           projectNameField.stringValue.isEmpty, projectInputs.isEmpty {
            fillProject(manager.projectSettings(for: .existing(originalProject.id)))
        }
        updateRelink()
    }

    @objc private func relinkChoiceChanged() {
        manualRelinkChoice = relinkCheckbox.state == .on
        updateRelink()
    }

    func controlTextDidChange(_ notification: Notification) {
        // 換入 Project 環境變數會清除還原紀錄，等使用者按儲存時再核對還原後的目錄。
        let undoManager = directoryField.currentEditor()?.undoManager
        guard undoManager?.isUndoing != true, undoManager?.isRedoing != true else { return }
        updateRelink()
    }

    @objc private func chooseDirectory() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.allowsMultipleSelection = false
        openPanel.directoryURL = URL(fileURLWithPath: directoryField.stringValue)
        openPanel.beginSheetModal(for: panel) { [weak self] response in
            guard response == .OK, let url = openPanel.url else { return }
            self?.applyDirectorySelection(url)
        }
    }

    func applyDirectorySelection(_ url: URL) {
        directoryField.stringValue = url.path
        updateRelink()
    }

    @objc private func save() {
        let previousProject = displayedProject
        updateRelink()
        guard previousProject == displayedProject else {
            showError(WorkspaceManagerError.relinkTargetChanged.localizedDescription)
            return
        }
        guard let draft = makeDraft() else { return }
        do {
            if let created = try manager.applySettings(draft, to: workspaceID), originalProject != nil {
                linkUnlinkedTaskWorkspaces(to: created)
            }
        } catch {
            showError(error.localizedDescription)
            return
        }
        close()
    }

    private func linkUnlinkedTaskWorkspaces(to projectID: ProjectID) {
        guard let tasks else { return }
        for task in tasks.tasks {
            guard let workspace = manager.workspace(task.workspaceID),
                  workspace.projectID == nil,
                  manager.project(forRepository: task.repositoryRoot)?.id == projectID else { continue }
            manager.linkWorkspace(workspace.id, toProject: projectID)
        }
    }

    @objc private func cancel() {
        close()
    }

    private func close() {
        panel.sheetParent?.endSheet(panel)
    }
}

private struct SettingsFormError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 環境變數的多行文字編輯區：等寬字型，關閉智慧引號等自動替換，避免值被改掉。
@MainActor
private final class EnvironmentEditor {
    let view: NSScrollView
    private let textView: NSTextView

    init() {
        view = NSTextView.scrollableTextView()
        textView = view.documentView as! NSTextView
        view.borderType = .bezelBorder
        view.widthAnchor.constraint(equalToConstant: 380).isActive = true
        view.heightAnchor.constraint(equalToConstant: 72).isActive = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.allowsUndo = true
    }

    var text: String {
        get { textView.string }
        set {
            textView.string = newValue
            // 還原紀錄記的是舊內容的位置，照著還原會超出範圍而當掉。
            textView.undoManager?.removeAllActions()
        }
    }

    var isEnabled: Bool {
        get { textView.isEditable }
        set {
            textView.isEditable = newValue
            textView.textColor = newValue ? .textColor : .disabledControlTextColor
        }
    }

    func focus(in window: NSWindow) {
        window.makeFirstResponder(textView)
    }
}
