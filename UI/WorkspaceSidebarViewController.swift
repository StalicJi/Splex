import AppKit

/// 左側 Workspace 清單。
///
/// - 點選或方向鍵切換 Workspace，按 Return 把焦點交回終端機。
/// - 右鍵選單：重新命名、關閉（結束終端機）、刪除。
/// - 清單順序固定，不因狀態改變重新排序，⌘1~9 的對應才不會跑掉。
/// - 每列顯示名稱、⌘N 快捷鍵與終端機數量；有終端機需要注意時，第二行改為橘色圓點與最新一筆通知的內容。
/// - 下方 Quick Access：從 Project 或目前 repository 的 Git worktree 開啟 Workspace（已有就切換過去）。
///   也可以用選單指令 ⇧⌘O / ⌥⌘O 開啟同樣的選單，⇧⌘L 把鍵盤焦點移到清單。
@MainActor
final class WorkspaceSidebarViewController: NSViewController {
    var onActivateTerminal: (() -> Void)?

    private let manager: WorkspaceManager
    private let tableView = SidebarTableView()
    private var rows: [Row] = []
    private var isApplyingSelection = false
    /// Sidebar 內容的左側起點。source list 的列本身從 16pt 開始，標題與 Quick Access 對齊到同一條線。
    fileprivate static let contentLeading: CGFloat = 16
    /// 目錄是否在 Git repository 內，決定列的圖示。只在第一次遇到某個目錄時讀檔。
    private var gitRepositoryCache: [String: Bool] = [:]

    fileprivate struct Row: Equatable {
        let id: WorkspaceID
        let name: String
        let subtitle: String
        /// 1~9 對應 ⌘1~⌘9；第 10 個以後沒有快捷鍵。
        let shortcutNumber: Int?
        let needsAttention: Bool
        let isGitRepository: Bool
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
        tableView.rowHeight = 44
        tableView.dataSource = self
        tableView.delegate = self
        tableView.menu = makeContextMenu()
        tableView.onReturn = { [weak self] in self?.onActivateTerminal?() }
        tableView.setAccessibilityLabel("Workspace 清單")

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        let header = Typography.sectionHeader("WORKSPACES")
        let addButton = NSButton(
            image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Workspace") ?? NSImage(),
            target: self, action: #selector(createWorkspace))
        addButton.bezelStyle = .accessoryBarAction
        addButton.isBordered = false
        addButton.toolTip = "新增 Workspace（⌘N）"
        addButton.contentTintColor = .secondaryLabelColor
        let headerRow = NSStackView(views: [header, NSView(), addButton])
        headerRow.edgeInsets = NSEdgeInsets(
            top: Spacing.gutter, left: Self.contentLeading, bottom: Spacing.tight, right: Spacing.small)

        let root = NSStackView(views: [headerRow, scrollView, makeQuickAccess()])
        root.orientation = .vertical
        root.alignment = .width
        root.spacing = 0
        // 垂直 NSStackView 的 .width 只讓子 View 彼此等寬，不保證撐滿；明確讓每一段與 Sidebar 同寬，
        // 否則 Quick Access 會縮成內容寬度並被推到右側。
        for section in root.arrangedSubviews {
            section.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        // 多出的高度交給 Workspace 清單，Quick Access 維持內容高度。
        scrollView.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        root.translatesAutoresizingMaskIntoConstraints = false

        // Sidebar 是全高的，會延伸到工具列與紅綠燈底下，上緣貼齊 safe area 避開它們。
        let container = NSView()
        container.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
    }

    func reload() {
        let newRows = manager.workspaces.enumerated().map { index, workspace in
            let attention = manager.latestAttention(in: workspace.id)
            return Row(
                id: workspace.id,
                name: workspace.name,
                subtitle: attention?.attention.summary ?? subtitle(for: workspace),
                shortcutNumber: index < 9 ? index + 1 : nil,
                needsAttention: attention != nil,
                isGitRepository: isGitRepository(workspace.workingDirectory))
        }
        if newRows != rows {
            rows = newRows
            tableView.reloadData()
        }
        applySelection()
    }

    private func isGitRepository(_ directory: String) -> Bool {
        if let cached = gitRepositoryCache[directory] {
            return cached
        }
        let isRepository = GitBranchReader.branch(at: directory) != nil
        gitRepositoryCache[directory] = isRepository
        return isRepository
    }

    /// 選取列的名稱用粗體；其他列一般字重，層次才分得出來。
    private func refreshSelectionStyle() {
        tableView.enumerateAvailableRowViews { rowView, row in
            (rowView.view(atColumn: 0) as? WorkspaceRowView)?.isSelectedRow = row == tableView.selectedRow
        }
    }

    // MARK: - Quick Access

    private lazy var projectsButton = quickAccessButton(
        title: "Projects", symbol: "folder", action: #selector(showProjectsMenu(_:)))
    private lazy var worktreesButton = quickAccessButton(
        title: "Worktrees", symbol: "square.stack.3d.up", action: #selector(showWorktreesMenu(_:)))

    private func makeQuickAccess() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        let header = Typography.sectionHeader("QUICK ACCESS")
        let stack = NSStackView(views: [separator, header, projectsButton, worktreesButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.tight
        stack.setCustomSpacing(Spacing.gutter, after: separator)
        stack.setCustomSpacing(Spacing.small, after: header)
        stack.edgeInsets = NSEdgeInsets(
            top: Spacing.small, left: Self.contentLeading, bottom: Spacing.gutter, right: Self.contentLeading)
        stack.setContentHuggingPriority(.required, for: .vertical)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -Self.contentLeading * 2).isActive = true
        return stack
    }

    private func quickAccessButton(title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(
            title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
            target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.contentTintColor = .secondaryLabelColor
        button.font = Typography.body
        button.toolTip = "從 \(title) 開啟 Workspace"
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

    /// 把鍵盤焦點移到 Workspace 清單；之後可用方向鍵切換，按 Return 回到終端機。
    func focusWorkspaceList() {
        view.window?.makeFirstResponder(tableView)
    }

    func presentProjectsMenu() {
        present(makeProjectsMenu(), anchoredTo: projectsButton)
    }

    /// `git worktree list` 會啟動子程序，在背景執行完再顯示選單。
    func presentWorktreesMenu() {
        guard let id = manager.selectedWorkspace?.id, let directory = manager.currentDirectory(in: id) else {
            present(makeWorktreesMenu([]), anchoredTo: worktreesButton)
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let worktrees = GitWorktree.list(at: directory)
            await MainActor.run {
                guard let self else { return }
                self.present(self.makeWorktreesMenu(worktrees), anchoredTo: self.worktreesButton)
            }
        }
    }

    @objc private func showProjectsMenu(_ sender: NSButton) {
        presentProjectsMenu()
    }

    @objc private func showWorktreesMenu(_ sender: NSButton) {
        presentWorktreesMenu()
    }

    /// Sidebar 顯示時在按鈕下方彈出；Sidebar 收起（例如 Focus Mode）時改在視窗中央彈出。
    private func present(_ menu: NSMenu, anchoredTo button: NSButton) {
        if button.window != nil && !button.isHiddenOrHasHiddenAncestor {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + Spacing.tight), in: button)
        } else if let contentView = view.window?.contentView {
            let center = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
            menu.popUp(positioning: nil, at: center, in: contentView)
        }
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
        cell.configure(rows[row])
        cell.isSelectedRow = row == tableView.selectedRow
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshSelectionStyle()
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

/// Sidebar 的一列：圖示、名稱、快捷鍵提示；第二行是終端機數量，需要注意時改為圓點與通知內容。
///
/// 選取列在作用中視窗是強調色背景，文字與圖示改用反白色；橘色圓點也改成白色，否則對比不足。
private final class WorkspaceRowView: NSTableCellView {
    private let iconView = NSImageView()
    private let attentionDot = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")
    private var needsAttention = false

    var isSelectedRow = false {
        didSet { nameLabel.font = isSelectedRow ? Typography.rowTitleSelected : Typography.rowTitle }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        nameLabel.font = Typography.rowTitle
        nameLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = Typography.caption
        shortcutLabel.font = Typography.caption
        attentionDot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        attentionDot.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 6, weight: .regular)
        attentionDot.setAccessibilityElement(false)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setAccessibilityElement(false)
        shortcutLabel.setAccessibilityElement(false)

        let subtitleRow = NSStackView(views: [attentionDot, subtitleLabel])
        subtitleRow.spacing = Spacing.tight
        let texts = NSStackView(views: [nameLabel, subtitleRow])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = Spacing.hairline
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [iconView, texts, NSView(), shortcutLabel])
        row.alignment = .firstBaseline
        row.spacing = Spacing.small
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        // source list 的列本身從 16pt 開始（實測），圖示貼齊列的起點，與標題、Quick Access 對齊。
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceRowView 不支援從 Interface Builder 建立")
    }

    fileprivate func configure(_ row: WorkspaceSidebarViewController.Row) {
        needsAttention = row.needsAttention
        iconView.image = NSImage(
            systemSymbolName: row.isGitRepository ? "arrow.triangle.branch" : "folder", accessibilityDescription: nil)
        attentionDot.isHidden = !row.needsAttention
        nameLabel.stringValue = row.name
        subtitleLabel.stringValue = row.subtitle
        subtitleLabel.lineBreakMode = row.needsAttention ? .byTruncatingTail : .byTruncatingMiddle
        shortcutLabel.stringValue = row.shortcutNumber.map { "⌘\($0)" } ?? ""
        applyColors()

        let state = row.needsAttention ? "，需要注意" : ""
        let shortcut = row.shortcutNumber.map { "，快捷鍵 Command \($0)" } ?? ""
        setAccessibilityLabel("\(row.name)\(state)，\(row.subtitle)\(shortcut)")
    }

    private func applyColors() {
        let emphasized = backgroundStyle == .emphasized
        let onAccent = NSColor.alternateSelectedControlTextColor
        nameLabel.textColor = emphasized ? onAccent : .labelColor
        subtitleLabel.textColor = emphasized
            ? onAccent.withAlphaComponent(needsAttention ? 1 : 0.8)
            : (needsAttention ? .labelColor : .secondaryLabelColor)
        shortcutLabel.textColor = emphasized ? onAccent.withAlphaComponent(0.7) : .tertiaryLabelColor
        iconView.contentTintColor = emphasized ? onAccent : .secondaryLabelColor
        attentionDot.contentTintColor = emphasized ? onAccent : .systemOrange
    }
}
