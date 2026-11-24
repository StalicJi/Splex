import AppKit

/// 「Workspace 設定」sheet：名稱、工作目錄、預設指令、環境變數，以及關聯的 Project。
///
/// 不使用 NSAlert：環境變數格式錯誤或目錄不存在時，要在 sheet 內顯示錯誤並保留輸入內容，
/// 而 NSAlert 按下按鈕後一定會關閉。
@MainActor
final class WorkspaceSettingsSheet: NSObject {
    /// sheet 顯示期間保留參照，關閉後釋放。
    private static var presented: WorkspaceSettingsSheet?

    private let workspaceID: WorkspaceID
    private let manager: WorkspaceManager
    private let panel: NSPanel

    private let nameField = NSTextField(string: "")
    private let directoryField = NSTextField(string: "")
    private let commandField = NSTextField(string: "")
    private let environmentEditor = EnvironmentEditor()
    private let linkProjectCheckbox = NSButton(checkboxWithTitle: "關聯 Project", target: nil, action: nil)
    private let projectNameField = NSTextField(string: "")
    private let projectEnvironmentEditor = EnvironmentEditor()
    private let sharedProjectLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    static func present(for workspaceID: WorkspaceID, manager: WorkspaceManager, window: NSWindow) {
        guard presented == nil, let draft = manager.settingsDraft(for: workspaceID) else { return }
        let sheet = WorkspaceSettingsSheet(workspaceID: workspaceID, manager: manager, draft: draft)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in
            presented = nil
        }
        sheet.panel.makeFirstResponder(sheet.nameField)
    }

    private init(workspaceID: WorkspaceID, manager: WorkspaceManager, draft: WorkspaceSettingsDraft) {
        self.workspaceID = workspaceID
        self.manager = manager
        panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        panel.contentView = makeContentView()
        fill(with: draft)
        resizeToFit()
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
        linkProjectCheckbox.target = self
        linkProjectCheckbox.action = #selector(linkProjectChanged)

        let grid = NSGridView(views: [
            [label("名稱："), nameField],
            [label("工作目錄："), directoryRow],
            [NSGridCell.emptyContentView, hint("沒有開啟中的終端機時，新 Tab 與重新啟動使用這個目錄。")],
            [label("預設指令："), commandField],
            [NSGridCell.emptyContentView, hint("例如 claude。指定指令時，指令結束後窗格會保留畫面，按任意鍵才關閉。")],
            [label("環境變數："), environmentEditor.view],
            [NSGridCell.emptyContentView, hint("每行一個 NAME=value，# 開頭為註解。同名時優先於 Project 的設定。")],
            [NSGridCell.emptyContentView, linkProjectCheckbox],
            [label("Project 名稱："), projectNameField],
            [label("Project 環境變數："), projectEnvironmentEditor.view],
            [NSGridCell.emptyContentView, sharedProjectLabel],
        ])
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        // 關聯 Project 的勾選框前多留一點距離，區隔 Workspace 與 Project 的設定。
        grid.row(at: 7).topPadding = 10

        for field in [nameField, commandField, projectNameField] {
            field.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        directoryField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        sharedProjectLabel.textColor = .secondaryLabelColor
        sharedProjectLabel.font = .systemFont(ofSize: 11)
        sharedProjectLabel.preferredMaxLayoutWidth = 380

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
        field.textColor = .secondaryLabelColor
        field.font = .systemFont(ofSize: 11)
        field.preferredMaxLayoutWidth = 380
        return field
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
        let sharing = manager.otherWorkspaceNames(sharingProjectWith: workspaceID)
        sharedProjectLabel.stringValue = sharing.isEmpty
            ? "" : "這個 Project 也被「\(sharing.joined(separator: "」、「"))」使用，修改會一併影響它們。"
        updateProjectFieldsEnabled()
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
                workingDirectory: directoryField.stringValue,
                defaultCommand: commandField.stringValue,
                environment: environment,
                project: project)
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
        // 勾選時帶入既有 Project（或依目錄建議的新 Project）；取消勾選時保留已輸入的內容，再次勾選可以還原。
        if linkProjectCheckbox.state == .on && projectNameField.stringValue.isEmpty {
            fillProject(manager.projectDraft(forLinking: workspaceID, directory: directoryField.stringValue))
        }
        updateProjectFieldsEnabled()
        resizeToFit()
    }

    @objc private func chooseDirectory() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.allowsMultipleSelection = false
        openPanel.directoryURL = URL(fileURLWithPath: directoryField.stringValue)
        openPanel.beginSheetModal(for: panel) { [weak self] response in
            guard response == .OK, let url = openPanel.url else { return }
            self?.directoryField.stringValue = url.path
        }
    }

    @objc private func save() {
        guard let draft = makeDraft() else { return }
        do {
            try manager.applySettings(draft, to: workspaceID)
        } catch {
            showError(error.localizedDescription)
            return
        }
        close()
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
