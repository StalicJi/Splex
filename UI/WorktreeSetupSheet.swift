import AppKit

/// 專案的 worktree 初始化設定。欄位驗證留在 sheet 內，方便直接修改有問題的路徑。
@MainActor
final class WorktreeSetupSheet: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    private static var presented: WorktreeSetupSheet?
    private static let editorWidth: CGFloat = 520

    private let repositoryRoot: String
    private let workspaces: WorkspaceManager
    private let tasks: TaskManager
    let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)

    private let links = NSTextView.scrollableTextView()
    private let copies = NSTextView.scrollableTextView()
    private let command = NSTextView.scrollableTextView()
    private let timeoutField = NSTextField(string: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    static func present(repositoryRoot: String, on window: NSWindow, workspaces: WorkspaceManager, tasks: TaskManager) {
        guard presented == nil else { return }
        let sheet = WorktreeSetupSheet(repositoryRoot: repositoryRoot, workspaces: workspaces, tasks: tasks)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in presented = nil }
    }

    init(repositoryRoot: String, workspaces: WorkspaceManager, tasks: TaskManager) {
        self.repositoryRoot = repositoryRoot
        self.workspaces = workspaces
        self.tasks = tasks
        super.init()
        let setup = workspaces.project(forRepository: repositoryRoot)?.worktreeSetup ?? WorktreeSetup()
        panel.contentView = makeContentView(setup)
        resizeToFit()
    }

    private func makeContentView(_ setup: WorktreeSetup) -> NSView {
        let name = (repositoryRoot as NSString).lastPathComponent
        let title = NSTextField(labelWithString: "\(name) 的 Worktree 初始化")
        title.font = Typography.textEmphasized

        configure(links, label: "連結清單", text: setup.links.joined(separator: "\n"), height: 64)
        configure(copies, label: "複製清單", text: setup.copies.joined(separator: "\n"), height: 64)
        configure(command, label: "初始化指令", text: setup.command ?? "", height: 84)

        let hint = NSTextField(wrappingLabelWithString: "路徑每行一個，從 repository 根目錄算起。依序連結、複製，再執行指令。")
        hint.font = Typography.text
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = Self.editorWidth

        timeoutField.identifier = NSUserInterfaceItemIdentifier("worktreeSetupTimeout")
        timeoutField.stringValue = Int(exactly: setup.timeout).map(String.init) ?? String(setup.timeout)
        timeoutField.font = Typography.data
        timeoutField.alignment = .right
        timeoutField.delegate = self
        timeoutField.setAccessibilityLabel("逾時秒數")
        timeoutField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let timeoutRow = NSStackView(views: [label("逾時"), timeoutField, label("秒")])
        timeoutRow.spacing = 4

        errorLabel.font = Typography.text
        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = Self.editorWidth
        errorLabel.isHidden = true

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.font = Typography.text
        let saveButton = NSButton(title: "儲存", target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        saveButton.font = Typography.text
        let buttons = NSStackView(views: [NSView(), cancelButton, saveButton])

        let stack = NSStackView(views: [
            title, hint, label("連結清單"), links, label("複製清單"), copies,
            label("初始化指令（選填）"), command, timeoutRow, errorLabel, buttons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: links.widthAnchor).isActive = true
        links.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor, constant: -stack.edgeInsets.right).isActive = true
        return stack
    }

    private func configure(_ scrollView: NSScrollView, label: String, text: String, height: CGFloat) {
        scrollView.borderType = .bezelBorder
        scrollView.widthAnchor.constraint(equalToConstant: Self.editorWidth).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: height).isActive = true
        let editor = self.editor(in: scrollView)
        editor.setAccessibilityLabel(label)
        editor.font = Typography.data
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.allowsUndo = true
        editor.delegate = self
        editor.string = text
    }

    private func editor(in scrollView: NSScrollView) -> NSTextView {
        scrollView.documentView as! NSTextView
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = Typography.text
        return field
    }

    private func resizeToFit() {
        guard let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        panel.setContentSize(view.fittingSize)
    }

    private func paths(in scrollView: NSScrollView, label: String) -> [String]? {
        let editor = editor(in: scrollView)
        let text = editor.string
        var paths: [String] = []
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let path = String(line)
            guard WorktreeSetup.relativePath(path) != nil else {
                showError("\(label)第 \(index + 1) 列須填寫 repository 內的相對路徑。")
                let range = NSRange(line.startIndex..<line.endIndex, in: text)
                panel.makeFirstResponder(editor)
                editor.setSelectedRange(range)
                editor.scrollRangeToVisible(range)
                return nil
            }
            paths.append(path)
        }
        return paths
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        resizeToFit()
    }

    func textDidChange(_ notification: Notification) { clearError() }

    func controlTextDidChange(_ notification: Notification) { clearError() }

    private func clearError() {
        guard !errorLabel.isHidden else { return }
        errorLabel.isHidden = true
        resizeToFit()
    }

    @objc private func save() {
        panel.makeFirstResponder(nil)
        guard let links = paths(in: links, label: "連結清單"),
              let copies = paths(in: copies, label: "複製清單") else { return }
        guard let timeout = TimeInterval(timeoutField.stringValue.trimmingCharacters(in: .whitespaces)),
              WorktreeSetup.allowsTimeout(timeout) else {
            showError("逾時必須大於 0 且不超過 1800 秒。")
            panel.makeFirstResponder(timeoutField)
            return
        }
        var setup = WorktreeSetup(links: links, copies: copies, command: editor(in: command).string, timeout: timeout)
        setup.command = setup.shellCommand
        let isNewProject = workspaces.project(forRepository: repositoryRoot) == nil
        let settings = setup.isEmpty && timeout == WorktreeSetup.defaultTimeout ? nil : setup
        let projectID = workspaces.saveWorktreeSetup(settings, forRepository: repositoryRoot)
        if isNewProject, let projectID { tasks.linkTaskWorkspaces(ofRepository: repositoryRoot, toProject: projectID) }
        panel.sheetParent?.endSheet(panel)
    }

    @objc private func cancel() {
        panel.sheetParent?.endSheet(panel)
    }
}
