import AppKit

/// 需要使用者確認或輸入的 Workspace 操作。選單、Sidebar 與內容區共用，確保確認規則一致：
/// 任何會結束執行中程序的操作，都要先經過使用者同意。
@MainActor
enum WorkspaceActions {
    // MARK: - Workspace

    static func createWorkspace(manager: WorkspaceManager, window: NSWindow, onCreated: @escaping @MainActor () -> Void) {
        let form = CreateWorkspaceForm(defaultDirectory: defaultDirectory(manager: manager))
        let alert = NSAlert()
        alert.messageText = "新增 Workspace"
        alert.informativeText = "Workspace 是一套獨立的工作環境，切換時其他 Workspace 的終端機會持續執行。"
        alert.accessoryView = form.view
        alert.addButton(withTitle: "建立")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = form.nameField
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            do {
                try manager.createWorkspace(
                    name: form.nameField.stringValue,
                    workingDirectory: form.directoryField.stringValue,
                    linkToProject: form.linkProjectCheckbox.state == .on)
                onCreated()
            } catch {
                presentError(error, window: window)
            }
        }
    }

    static func renameWorkspace(_ id: WorkspaceID, manager: WorkspaceManager, window: NSWindow) {
        guard let workspace = manager.workspace(id) else { return }
        let field = NSTextField(string: workspace.name)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        let alert = NSAlert()
        alert.messageText = "重新命名 Workspace"
        alert.informativeText = "只會改變顯示名稱，不影響執行中的終端機。"
        alert.accessoryView = field
        alert.addButton(withTitle: "重新命名")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            manager.renameWorkspace(id, to: field.stringValue)
        }
    }

    /// 輸入框預設填目前顯示的名稱：自訂名稱，沒有時是作用中窗格的終端機標題。
    static func renameTab(_ tabID: TabID, manager: WorkspaceManager, window: NSWindow) {
        guard let workspaceID = manager.selectedWorkspace?.id,
              let tab = manager.selectedWorkspace?.tabs.first(where: { $0.id == tabID }) else { return }
        let currentName = tab.customName ?? tab.paneSessions[tab.activePaneID].map(manager.title(ofSession:)) ?? ""
        let field = NSTextField(string: currentName)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        let alert = NSAlert()
        alert.messageText = "重新命名 Tab"
        alert.informativeText = "清空可恢復自動名稱（目前執行的程式）。"
        alert.accessoryView = field
        alert.addButton(withTitle: "重新命名")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            manager.renameTab(tabID, in: workspaceID, to: field.stringValue)
        }
    }

    static func editSettings(_ id: WorkspaceID, manager: WorkspaceManager, tasks: TaskManager?, window: NSWindow) {
        WorkspaceSettingsSheet.present(for: id, manager: manager, tasks: tasks, window: window)
    }

    /// 關閉 Workspace：結束其中所有終端機，但保留 Workspace 與版面，之後可以重新啟動。
    static func closeWorkspaceSessions(_ id: WorkspaceID, manager: WorkspaceManager, window: NSWindow) {
        guard let workspace = manager.workspace(id) else { return }
        let running = manager.runningSessionCount(in: id)
        guard running > 0 else { return }
        guard manager.needsConfirmationToTerminateSessions(in: id) else {
            manager.terminateSessions(in: id)
            return
        }
        confirm(
            on: window,
            message: "要結束「\(workspace.name)」中的 \(running) 個終端機嗎？",
            detail: "其中有程序仍在執行，結束後會被終止。Workspace 與版面會保留，之後可以重新啟動。",
            confirmTitle: "結束終端機"
        ) {
            manager.terminateSessions(in: id)
        }
    }

    /// 刪除 Workspace 或丟棄任務時附上的提醒；沒有保存的連線就不提。
    static func sshDeletionNote(count: Int) -> String? {
        count > 0 ? "也會一併刪除 \(count) 個 SSH 連線設定。" : nil
    }

    /// 刪除 Workspace 設定。有執行中的終端機時明確警告，並提供取消。
    static func deleteWorkspace(_ id: WorkspaceID, manager: WorkspaceManager, window: NSWindow) {
        guard let workspace = manager.workspace(id) else { return }
        let running = manager.runningSessionCount(in: id)
        let message = running > 0
            ? "「\(workspace.name)」中有 \(running) 個執行中的終端機"
            : "要刪除 Workspace「\(workspace.name)」嗎？"
        let baseDetail = running > 0
            ? "刪除 Workspace 會終止這些終端機中的程序，且無法復原。不會刪除任何檔案。"
            : "只會移除 Splex 中的 Workspace 設定，不會刪除任何檔案。"
        let detail = [baseDetail, sshDeletionNote(count: manager.sshConnections(in: id).count)]
            .compactMap { $0 }.joined(separator: "\n")
        confirm(on: window, message: message, detail: detail,
                confirmTitle: running > 0 ? "結束終端機並刪除" : "刪除") {
            manager.deleteWorkspace(id)
        }
    }

    // MARK: - Tab / Pane

    static func closeTab(_ tabID: TabID, manager: WorkspaceManager, window: NSWindow) {
        guard let workspaceID = manager.selectedWorkspace?.id else { return }
        guard manager.needsConfirmationToCloseTab(tabID, in: workspaceID) else {
            manager.closeTab(tabID, in: workspaceID)
            return
        }
        confirm(on: window, message: "要關閉這個 Tab 嗎？",
                detail: "Tab 中仍有程序在執行，關閉後會被終止。", confirmTitle: "關閉") {
            manager.closeTab(tabID, in: workspaceID)
        }
    }

    static func closePane(_ pane: PaneID, manager: WorkspaceManager, window: NSWindow) {
        guard let workspaceID = manager.selectedWorkspace?.id else { return }
        guard manager.needsConfirmationToClosePane(pane, in: workspaceID) else {
            manager.closePane(pane, in: workspaceID)
            return
        }
        confirm(on: window, message: "要關閉這個終端機嗎？",
                detail: "終端機中仍有程序在執行，關閉後會被終止。", confirmTitle: "關閉") {
            manager.closePane(pane, in: workspaceID)
        }
    }

    // MARK: - 共用對話框

    static func confirm(
        on window: NSWindow, message: String, detail: String, confirmTitle: String,
        onConfirm: @escaping @MainActor () -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        let confirmButton = alert.addButton(withTitle: confirmTitle)
        confirmButton.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { onConfirm() }
        }
    }

    static func presentError(_ error: Error, window: NSWindow) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "無法完成操作"
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
    }

    private static func defaultDirectory(manager: WorkspaceManager) -> String {
        guard let workspace = manager.selectedWorkspace, let tab = workspace.selectedTab,
              let sessionID = tab.paneSessions[tab.activePaneID],
              let directory = manager.liveSession(sessionID)?.workingDirectory else { return NSHomeDirectory() }
        return directory
    }
}

/// 「新增 Workspace」對話框的表單：名稱、工作目錄（可用 Finder 選擇）、是否關聯為 Project。
@MainActor
private final class CreateWorkspaceForm: NSObject {
    let nameField = NSTextField(string: "")
    let directoryField: NSTextField
    let linkProjectCheckbox = NSButton(checkboxWithTitle: "關聯為 Project（同一目錄的 Workspace 共用）", target: nil, action: nil)
    let view: NSView

    init(defaultDirectory: String) {
        directoryField = NSTextField(string: defaultDirectory)
        let chooseButton = NSButton(title: "選擇…", target: nil, action: nil)
        let directoryRow = NSStackView(views: [directoryField, chooseButton])
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "名稱："), nameField],
            [NSTextField(labelWithString: "工作目錄："), directoryRow],
            [NSGridCell.emptyContentView, linkProjectCheckbox],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.frame = NSRect(x: 0, y: 0, width: 420, height: 90)
        view = grid
        super.init()

        nameField.placeholderString = "預設為資料夾名稱"
        nameField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        directoryField.widthAnchor.constraint(equalToConstant: 230).isActive = true
        chooseButton.target = self
        chooseButton.action = #selector(chooseDirectory)
    }

    @objc private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: directoryField.stringValue)
        if panel.runModal() == .OK, let url = panel.url {
            directoryField.stringValue = url.path
        }
    }
}
