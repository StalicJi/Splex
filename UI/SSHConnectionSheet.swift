import AppKit

/// 新增或編輯 SSH 連線的 sheet：連線目標（可從 `~/.ssh/config` 選）與名稱。
///
/// 不使用 NSAlert：輸入不合法時要在 sheet 內顯示原因並保留輸入內容。
@MainActor
final class SSHConnectionSheet: NSObject {
    /// sheet 顯示期間保留參照，關閉後釋放。
    private static var presented: SSHConnectionSheet?

    private let workspaceID: WorkspaceID
    private let editing: SSHConnectionID?
    private let manager: WorkspaceManager
    private let panel: NSPanel

    private let destinationField = NSComboBox(string: "")
    private let nameField = NSTextField(string: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    static func present(
        workspaceID: WorkspaceID, editing: SSHConnectionID?, manager: WorkspaceManager, window: NSWindow,
        hosts: [String] = SSHConfigHosts.load()
    ) {
        guard presented == nil else { return }
        var existing: SSHConnection?
        if let editing {
            // 要編輯的項目已不存在就不開 sheet。
            guard let found = manager.sshConnections(in: workspaceID).first(where: { $0.id == editing }) else { return }
            existing = found
        }
        let sheet = SSHConnectionSheet(
            workspaceID: workspaceID, editing: editing, manager: manager, hosts: hosts, existing: existing)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in
            presented = nil
        }
        sheet.panel.makeFirstResponder(sheet.destinationField)
    }

    private init(
        workspaceID: WorkspaceID, editing: SSHConnectionID?, manager: WorkspaceManager, hosts: [String],
        existing: SSHConnection?
    ) {
        self.workspaceID = workspaceID
        self.editing = editing
        self.manager = manager
        panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        destinationField.addItems(withObjectValues: hosts)
        if let existing {
            destinationField.stringValue = Self.editableText(for: existing.command)
            nameField.stringValue = existing.name
        }
        panel.contentView = makeContentView(isEditing: existing != nil)
        resizeToFit()
    }

    /// 去掉開頭的 `ssh ` 與結尾換行；保留 Shell 引號，重新解析才還原得回同樣的參數。
    private static func editableText(for command: SSHCommand) -> String {
        String(command.launchInput.dropFirst("ssh ".count)).trimmingCharacters(in: .newlines)
    }

    private func resizeToFit() {
        guard let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        panel.setContentSize(contentView.fittingSize)
    }

    // MARK: - 版面

    private func makeContentView(isEditing: Bool) -> NSView {
        let title = NSTextField(labelWithString: isEditing ? "編輯 SSH 連線" : "新增 SSH 連線")
        title.font = .boldSystemFont(ofSize: 13)

        destinationField.placeholderString = "user@host -p 2222"
        nameField.placeholderString = "空白時使用連線目標"

        let grid = NSGridView(views: [
            [label("連線目標："), destinationField],
            [NSGridCell.emptyContentView, hint("可從 ~/.ssh/config 選擇，或直接輸入，例如 user@host -p 2222。")],
            [label("名稱："), nameField],
        ])
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        for field in [destinationField, nameField] {
            field.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }

        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = 480
        errorLabel.isHidden = true

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton(title: "儲存", target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancelButton, saveButton])

        let stack = NSStackView(views: [title, grid, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        // 同 WorkspaceSettingsSheet：明確要求右側留白，sheet 寬度才包含右邊界。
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

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        resizeToFit()
    }

    // MARK: - 動作

    @objc private func save() {
        let command: SSHCommand
        switch SSHCommand.parse(destinationField.stringValue) {
        case .success(let parsed): command = parsed
        case .failure(let error):
            showError(error.message)
            return
        }
        do {
            if let editing {
                try manager.updateSSHConnection(editing, name: nameField.stringValue, command: command, in: workspaceID)
            } else {
                try manager.addSSHConnection(name: nameField.stringValue, command: command, to: workspaceID)
            }
        } catch let error as SSHConnectionError {
            showError(error.message)
            return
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
