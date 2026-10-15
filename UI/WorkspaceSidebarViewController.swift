import AppKit

/// 左側 Workspace 清單。
///
/// - 點選或方向鍵切換 Workspace，按 Return 把焦點交回終端機。
/// - 右鍵選單：重新命名、關閉（結束終端機）、刪除。
/// - 清單順序固定，不因狀態改變重新排序，⌘1~9 的對應才不會跑掉。
/// - 有終端機需要注意時，名稱前顯示 ●，副標題改為最新一筆通知的內容。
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

        let root = NSStackView(views: [headerRow, scrollView])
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

    // MARK: - 私有輔助

    private func subtitle(for workspace: WorkspaceModel) -> String {
        let directory = (workspace.workingDirectory as NSString).abbreviatingWithTildeInPath
        let running = manager.runningSessionCount(in: workspace.id)
        return running > 0 ? "\(directory) · \(running) 執行中" : directory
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

/// Sidebar 的一列：需要注意標示、名稱、目錄與執行中數量（或通知內容）、快捷鍵提示。
private final class WorkspaceRowView: NSTableCellView {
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

        let nameRow = NSStackView(views: [attentionDot, nameLabel])
        nameRow.spacing = 4
        let texts = NSStackView(views: [nameRow, subtitleLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [texts, shortcutLabel])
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
