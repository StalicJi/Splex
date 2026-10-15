import AppKit

/// 左側 Workspace 清單。
///
/// - 點選或方向鍵切換 Workspace，按 Return 把焦點交回終端機。
/// - 右鍵選單：重新命名、關閉（結束終端機）、刪除。
/// - 清單順序固定，不因狀態改變重新排序，⌘1~9 的對應才不會跑掉。
/// - 每列顯示名稱、⌘N 快捷鍵與終端機數量；有終端機需要注意時，第二行改為 ● 與最新一筆通知的內容。
/// - 下方 Quick Access：從 Project 或目前 repository 的 Git worktree 開啟 Workspace（已有就切換過去）。
@MainActor
final class WorkspaceSidebarViewController: NSViewController {
    var onActivateTerminal: (() -> Void)?

    private let manager: WorkspaceManager
    private let tableView = SidebarTableView()
    private var rows: [Row] = []
    private var isApplyingSelection = false

    private struct Row: Equatable {
        let id: WorkspaceID
        let name: String
        let subtitle: String
        let shortcut: String?
        let needsAttention: Bool
    }

    init(manager: WorkspaceManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceSidebarViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("workspace"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.rowHeight = 40
        tableView.dataSource = self
        tableView.delegate = self
        tableView.menu = makeContextMenu()
        tableView.onReturn = { [weak self] in self?.onActivateTerminal?() }
        tableView.setAccessibilityLabel("Workspace 清單")

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        let header = NSTextField(labelWithString: "WORKSPACES")
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        let addButton = NSButton(
            image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Workspace") ?? NSImage(),
            target: self, action: #selector(createWorkspace))
        addButton.bezelStyle = .accessoryBarAction
        addButton.isBordered = false
        addButton.toolTip = "新增 Workspace（⌘N）"
        let headerRow = NSStackView(views: [header, NSView(), addButton])
        headerRow.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 4, right: 8)

        let root = NSStackView(views: [headerRow, scrollView, makeQuickAccess()])
        root.orientation = .vertical
        root.alignment = .width
        root.spacing = 0
        view = root
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
    }

    func reload() {
        let newRows = manager.workspaces.enumerated().map { index, workspace in
            let attention = manager.latestAttention(in: workspace.id)
            return Row(
                id: workspace.id,
                name: workspace.name,
                subtitle: attention?.attention.summary ?? subtitle(for: workspace),
                shortcut: index < 9 ? "⌘\(index + 1)" : nil,
                needsAttention: attention != nil)
        }
        if newRows != rows {
            rows = newRows
            tableView.reloadData()
        }
        applySelection()
    }

    // MARK: - Quick Access

    private lazy var projectsButton = quickAccessButton(
        title: "Projects", symbol: "folder", action: #selector(showProjectsMenu(_:)))
    private lazy var worktreesButton = quickAccessButton(
        title: "Worktrees", symbol: "arrow.triangle.branch", action: #selector(showWorktreesMenu(_:)))

    private func makeQuickAccess() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        let header = NSTextField(labelWithString: "QUICK ACCESS")
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [separator, header, projectsButton, worktreesButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 10, right: 8)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
        return stack
    }

    private func quickAccessButton(title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(
            title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
            target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.contentTintColor = .secondaryLabelColor
        button.font = .systemFont(ofSize: 12)
        return button
    }

    /// 已建立的 Project；選擇後切換到關聯它的 Workspace，沒有時在 Project 目錄新建。
    func makeProjectsMenu() -> NSMenu {
        let menu = NSMenu()
        let projects = manager.projects
        if projects.isEmpty {
            menu.addItem(disabledItem("還沒有 Project（可在 Workspace 設定中關聯）"))
        }
        for project in projects {
            let item = NSMenuItem(title: project.name, action: #selector(openProject(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = project.id
            item.toolTip = (project.rootDirectory as NSString).abbreviatingWithTildeInPath
            menu.addItem(item)
        }
        return menu
    }

    /// 目前 repository 的 worktree；已有 Workspace 的打勾，選擇後切換或新建。
    func makeWorktreesMenu(_ worktrees: [GitWorktree]) -> NSMenu {
        let menu = NSMenu()
        if worktrees.isEmpty {
            menu.addItem(disabledItem("目前的 Workspace 不在 Git repository 內"))
        }
        let openDirectories = Set(manager.workspaces.map(\.workingDirectory))
        for worktree in worktrees {
            let path = (worktree.path as NSString).abbreviatingWithTildeInPath
            let item = NSMenuItem(
                title: "\(worktree.displayName)　\(path)", action: #selector(openWorktree(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = worktree
            item.state = openDirectories.contains(worktree.path) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(disabledItem("建立新的 worktree 尚未支援"))
        return menu
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func showProjectsMenu(_ sender: NSButton) {
        popUp(makeProjectsMenu(), below: sender)
    }

    /// `git worktree list` 會啟動子程序，在背景執行完再顯示選單。
    @objc private func showWorktreesMenu(_ sender: NSButton) {
        guard let id = manager.selectedWorkspace?.id, let directory = manager.currentDirectory(in: id) else {
            popUp(makeWorktreesMenu([]), below: sender)
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let worktrees = GitWorktree.list(at: directory)
            await MainActor.run {
                guard let self else { return }
                self.popUp(self.makeWorktreesMenu(worktrees), below: sender)
            }
        }
    }

    private func popUp(_ menu: NSMenu, below button: NSButton) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func openProject(_ sender: NSMenuItem) {
        guard let projectID = sender.representedObject as? ProjectID else { return }
        openWorkspace { try $0.openProject(projectID) }
    }

    @objc private func openWorktree(_ sender: NSMenuItem) {
        guard let worktree = sender.representedObject as? GitWorktree else { return }
        openWorkspace { try $0.openWorkspace(atDirectory: worktree.path, name: worktree.displayName) }
    }

    private func openWorkspace(_ open: (WorkspaceManager) throws -> WorkspaceID) {
        do {
            _ = try open(manager)
            onActivateTerminal?()
        } catch {
            guard let window = view.window else { return }
            WorkspaceActions.presentError(error, window: window)
        }
    }

    // MARK: - 私有輔助

    /// 第二行：全部執行中時顯示數量，有已結束的終端機時一併標示。
    private func subtitle(for workspace: WorkspaceModel) -> String {
        let total = workspace.tabs.reduce(0) { $0 + $1.paneSessions.count }
        let running = manager.runningSessionCount(in: workspace.id)
        if total == 0 {
            return "沒有終端機"
        }
        return running == total ? "\(total) 個終端機" : "\(running)／\(total) 個終端機執行中"
    }

    private func applySelection() {
        guard let selectedID = manager.selectedWorkspace?.id,
              let row = rows.firstIndex(where: { $0.id == selectedID }) else {
            tableView.deselectAll(nil)
            return
        }
        guard tableView.selectedRow != row else { return }
        isApplyingSelection = true
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        isApplyingSelection = false
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "重新命名…", action: #selector(renameClickedWorkspace), keyEquivalent: "")
        menu.addItem(withTitle: "設定…", action: #selector(editClickedWorkspaceSettings), keyEquivalent: "")
        menu.addItem(withTitle: "關閉（結束其中的終端機）", action: #selector(closeClickedWorkspace), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "刪除 Workspace…", action: #selector(deleteClickedWorkspace), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        return menu
    }

    private var clickedWorkspaceID: WorkspaceID? {
        rows.indices.contains(tableView.clickedRow) ? rows[tableView.clickedRow].id : nil
    }

    @objc private func createWorkspace() {
        guard let window = view.window else { return }
        WorkspaceActions.createWorkspace(manager: manager, window: window)
    }

    @objc private func renameClickedWorkspace() {
        guard let id = clickedWorkspaceID, let window = view.window else { return }
        WorkspaceActions.renameWorkspace(id, manager: manager, window: window)
    }

    @objc private func editClickedWorkspaceSettings() {
        guard let id = clickedWorkspaceID, let window = view.window else { return }
        WorkspaceActions.editSettings(id, manager: manager, window: window)
    }

    @objc private func closeClickedWorkspace() {
        guard let id = clickedWorkspaceID, let window = view.window else { return }
        WorkspaceActions.closeWorkspaceSessions(id, manager: manager, window: window)
    }

    @objc private func deleteClickedWorkspace() {
        guard let id = clickedWorkspaceID, let window = view.window else { return }
        WorkspaceActions.deleteWorkspace(id, manager: manager, window: window)
    }
}

extension WorkspaceSidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("WorkspaceRow")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? WorkspaceRowView
            ?? WorkspaceRowView(identifier: identifier)
        let item = rows[row]
        cell.configure(
            name: item.name, subtitle: item.subtitle, shortcut: item.shortcut, needsAttention: item.needsAttention)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingSelection, rows.indices.contains(tableView.selectedRow) else { return }
        manager.selectWorkspace(rows[tableView.selectedRow].id)
    }
}

/// 按 Return 時把焦點交回終端機的清單。
private final class SidebarTableView: NSTableView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Sidebar 的一列：圖示、名稱、快捷鍵提示；第二行是終端機數量，需要注意時改為 ● 與通知內容。
private final class WorkspaceRowView: NSTableCellView {
    private let iconView = NSImageView(
        image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage())
    private let attentionDot = NSTextField(labelWithString: "●")
    private let nameLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        shortcutLabel.font = .systemFont(ofSize: 11)
        shortcutLabel.textColor = .tertiaryLabelColor
        // 選取列的背景是強調色，用橘色才分得出來。
        attentionDot.font = .systemFont(ofSize: 9)
        attentionDot.textColor = .systemOrange
        attentionDot.setAccessibilityElement(false)

        iconView.contentTintColor = .secondaryLabelColor
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        let subtitleRow = NSStackView(views: [attentionDot, subtitleLabel])
        subtitleRow.spacing = 3
        let texts = NSStackView(views: [nameLabel, subtitleRow])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [iconView, texts, NSView(), shortcutLabel])
        row.alignment = .firstBaseline
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceRowView 不支援從 Interface Builder 建立")
    }

    func configure(name: String, subtitle: String, shortcut: String?, needsAttention: Bool) {
        attentionDot.isHidden = !needsAttention
        nameLabel.stringValue = name
        subtitleLabel.stringValue = subtitle
        subtitleLabel.textColor = needsAttention ? .labelColor : .secondaryLabelColor
        subtitleLabel.lineBreakMode = needsAttention ? .byTruncatingTail : .byTruncatingMiddle
        shortcutLabel.stringValue = shortcut ?? ""
        let state = needsAttention ? "，需要注意" : ""
        setAccessibilityLabel("\(name)\(state)，\(subtitle)")
    }
}
