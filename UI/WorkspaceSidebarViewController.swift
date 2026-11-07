import AppKit

/// 左側 Workspace 清單。
///
/// - 點選或方向鍵切換 Workspace，按 Return 把焦點交回終端機。
/// - 右鍵選單：重新命名、關閉（結束終端機）、刪除。
/// - 清單順序固定，不因狀態改變重新排序，⌘1~9 的對應才不會跑掉。
/// - 每列像一行終端機 prompt：固定欄位的狀態字（WAIT／RUN／EXIT／FAIL）、名稱、⌘N；
///   第二行是 branch（不在 Git repository 時是目錄），需要注意或 claude 仍在等你時改為通知內容，順序見 `detail(for:)`。
/// - 同一個 Project 有 2 個以上成員時自動成群（`SidebarLayout`）：群組列點一下展開或收合，不是選取列。
///   群組列上方與群組最後一列下方有分隔線，成員與它們的 SSH 列左側有導引線（`SidebarTableRowView`）。
/// - 每個 Workspace 列底下是它的 SSH 項目（`SidebarSSHRowView`）：點一下開啟或跳到連線中的窗格，也不是選取列。
/// - 下方 Quick Access：從 Project 或目前 repository 的 Git worktree 開啟 Workspace（已有就切換過去）。
///   也可以用選單指令 ⇧⌘O / ⌥⌘O 開啟同樣的選單，⇧⌘L 把鍵盤焦點移到清單。
@MainActor
final class WorkspaceSidebarViewController: NSViewController {
    var onActivateTerminal: (() -> Void)?
    /// 點 SSH 列、或選單的「連線」「再開一個區塊」，交給主視窗開啟（spec 5.3）。
    var onOpenSSH: ((SSHEntry.ID, WorkspaceID, SSHOpenMode) -> Void)?

    private let manager: WorkspaceManager
    private let tableView = SidebarTableView()
    private var rows: [Row] = []
    /// 產生 `rows` 的那一份版面；拖放要用它算放置點，不能重算（重算可能和畫面上的列不一致）。
    private var entries: [SidebarEntry] = []
    /// 每一列要畫的群組線，和 `entries`、`rows` 一一對應。
    private var rowDecorations: [SidebarRowDecoration] = []
    /// 正在拖的項目；用識別值記，拖曳途中列會變動，列號會失效。拖曳結束就清掉。
    private var draggingItem: SidebarDrag?
    /// 這一輪重載前狀態有改變的 Workspace 原本的狀態；建立 cell 時交給狀態欄位判斷要不要閃，用過就拿掉。
    /// 重載會換成新的 cell，所以狀態的前後比較只能由這裡記，不能靠 cell。
    private var previousStatuses: [WorkspaceID: SessionStatus?] = [:]
    /// 上一輪所有 Workspace 的狀態，包含收合時沒有列的成員：它們轉 WAIT 時列才出現，只看可見列會比不出轉變前的狀態。
    private var lastStatuses: [WorkspaceID: SessionStatus?] = [:]
    private var isApplyingSelection = false
    /// 這次滑鼠按下時點到的列；用識別值記，點擊過程中列可能變動。連點的第二下以後是 nil。
    private var pressedRowID: RowID?
    private var lastSelectedWorkspaceID: WorkspaceID?
    /// Sidebar 內容的左側起點：列內容比 source list 的 16pt 再內縮 4pt，選取卡片裡的左右留白才寬鬆；
    /// 標題與 Quick Access 對齊到同一條線。
    fileprivate static let contentLeading: CGFloat = 20
    /// source list 的列本身從 16pt 開始（實測），列內容要再內縮的距離。
    static let rowContentIndent = contentLeading - 16
    /// 群組成員的名稱比未分組的 Workspace 名稱多內縮的距離，一眼看得出屬於上面那一列。
    static let memberNameIndent = Spacing.small
    /// SSH 列的 `SSH` 與名稱比成員名稱再內縮 12pt：群組、成員、SSH 三層的起點各差一階，層級才分得出來。
    static let sshTextIndent = memberNameIndent + Spacing.gutter
    /// 拖曳排序時剪貼簿的型別，只用來讓表格接受這次拖放；拖的是什麼看 `draggingItem`。
    fileprivate static let rowDragType = NSPasteboard.PasteboardType("dev.splex.workspace-row")
    private let branches = GitBranchCache()

    fileprivate enum RowID: Hashable {
        case workspace(WorkspaceID)
        case group(ProjectID)
        case ssh(WorkspaceID, SSHEntry.ID)
    }

    fileprivate enum Row: Equatable {
        case workspace(WorkspaceRow)
        case group(SidebarGroup)
        case ssh(SidebarSSHRow)

        var id: RowID {
            switch self {
            case .workspace(let row): .workspace(row.id)
            case .group(let group): .group(group.projectID)
            case .ssh(let row): .ssh(row.workspaceID, row.entry.id)
            }
        }
    }

    fileprivate struct WorkspaceRow: Equatable {
        let id: WorkspaceID
        let name: String
        /// nil 表示沒有終端機。
        let status: SessionStatus?
        let detail: Detail
        let runningCount: RunningCount
        /// 1~9 對應 ⌘1~⌘9；第 10 個以後沒有快捷鍵。
        let shortcutNumber: Int?
        /// 群組成員的名稱多內縮一層，並改成中段截斷。
        let isGrouped: Bool
    }

    /// 第二行的內容。
    fileprivate enum Detail: Equatable {
        case branch(String)
        case directory(String)
        /// `check` 只在第二行是任務 Workspace 的提示時有值：尾端放一個不壓縮的檢查符號，短句寫進 tooltip 與語音名稱。
        case notice(String, check: TaskCheckSummary? = nil)
        /// 任務狀態；tooltip 是同一句，CLI 開的任務再加一行開啟者。`check` 是接在狀態後面的檢查短句，
        /// 符號和提示層一樣放在尾端、不壓縮，窄 Sidebar 截斷的是前段文字。
        case task(String, tooltip: String, check: TaskCheckSummary? = nil)

        /// 顯示與語音朗讀用的文字；任務層的檢查短句已包含在內（符號只畫在畫面上）。
        var text: String {
            switch self {
            case .branch(let text), .directory(let text), .notice(let text, _), .task(let text, _, _): text
            }
        }

        var tooltip: String {
            switch self {
            case .task(_, let tooltip, _): tooltip
            case .notice(let text, let check?): "\(text)\n\(check.text)"
            default: text
            }
        }

        /// 第二行尾端要畫的檢查符號；branch、目錄沒有。
        var check: TaskCheckSummary? {
            switch self {
            case .notice(_, let check), .task(_, _, let check): check
            case .branch, .directory: nil
            }
        }

        /// 語音名稱：提示層的短句不寫在畫面文字裡，要在這裡補上。
        var spokenText: String {
            if case .notice(let text, let check?) = self { return "\(text)，\(check.accessibilityLabel)" }
            return text
        }
    }

    /// 任務紀錄；任務 Workspace 的第二行顯示任務狀態，刪除改走丟棄任務。
    weak var tasks: TaskManager?
    /// 任務還沒貼到 agent 的審閱意見數，寫在第二行的任務狀態後面。
    var unpastedComments: (TaskID) -> Int = { _ in 0 }
    /// 任務 Workspace 裡 agent 的狀態；閒置時第二行加「{agent} 閒置」。
    var taskAgentPaneStatus: (TaskModel) -> AgentPaneStatus = { _ in .none }
    /// 任務的檢查狀態摘要；只有進行中、通過、失敗（`showsInSidebar`）才會顯示。
    var taskCheckSummary: ((TaskID) -> TaskCheckSummary?)?
    /// 丟棄、重試清理等任務動作，交給主視窗處理。
    var onTaskAction: ((TaskID, TaskBarAction) -> Void)?
    /// Workspace 已不存在的任務：清理沒做完，或啟動時發現遺失（只有這種任務存在時才顯示）。
    private let orphanedTaskArea = NSStackView()
    private var orphanedTasks: [TaskModel] = []

    init(manager: WorkspaceManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
        branches.onUpdate = { [weak self] in self?.reload() }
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
        // 選取卡片由 WorkspaceTableRowView 自己畫，關掉系統的選取樣式。
        tableView.selectionHighlightStyle = .none
        // 卡片上下各內縮 4pt，卡片高 52pt，兩行文字上下各留約 11pt。
        tableView.rowHeight = 60
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(tableViewClicked)
        tableView.menu = makeContextMenu()
        // 連點的第二下不記：群組列會收合又展開；第一下切換 Workspace 讓列移動的話，第二下還會打到別列。
        tableView.onMouseDown = { [weak self] row, clickCount in
            guard let self else { return }
            pressedRowID = clickCount == 1 && rows.indices.contains(row) ? rows[row].id : nil
        }
        // 拖曳列可以調整 Workspace 順序，拖曳時其他列讓出空位標示放開後的位置；
        // 窗格標題列或 Tab 拖到某一列上，則是把終端機搬到那個 Workspace。
        tableView.registerForDraggedTypes([Self.rowDragType, TerminalTransfer.pasteboardType])
        tableView.draggingDestinationFeedbackStyle = .gap
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.onReturn = { [weak self] in self?.onActivateTerminal?() }
        tableView.onHorizontalArrow = { [weak self] isExpanding in self?.setSelectedGroupCollapsed(!isExpanding) ?? false }
        tableView.setAccessibilityLabel("Workspace 清單")

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        // 系統設定為「一律顯示捲軸」時，Workspace 沒超出版面也會留一條捲軸軌道；只在需要捲動時才顯示。
        scrollView.autohidesScrollers = true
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

        orphanedTaskArea.orientation = .vertical
        orphanedTaskArea.alignment = .leading
        orphanedTaskArea.spacing = Spacing.tight
        orphanedTaskArea.edgeInsets = NSEdgeInsets(
            top: Spacing.small, left: Self.contentLeading, bottom: Spacing.small, right: Self.contentLeading)
        orphanedTaskArea.isHidden = true
        let root = NSStackView(views: [headerRow, scrollView, orphanedTaskArea, makeQuickAccess()])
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
        view.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
    }

    func reload() {
        // status(ofWorkspace:) 每次都會讀程序 argv，一輪只算一次，版面和閃爍比對共用這一份。
        // workspaces.json 被手動編輯或合併出重複的 WorkspaceID 時取第一筆，不能在啟動時當掉。
        let statuses = Dictionary(
            manager.workspaces.map { ($0.id, manager.status(ofWorkspace: $0.id)) }, uniquingKeysWith: { first, _ in first })
        entries = makeEntries(statuses: statuses)
        // 線只看列的排列；排列沒變時 `rows` 也相等、表格不重載，舊的列框畫的線仍然正確。
        rowDecorations = SidebarLayout.decorations(for: entries)
        let newRows = makeRows(entries: entries, statuses: statuses)
        if newRows != rows {
            previousStatuses = statuses.reduce(into: [:]) { changes, entry in
                if let old = lastStatuses[entry.key], old != entry.value { changes[entry.key] = old }
            }
            rows = newRows
            // 列變動時表格留著舊的選取列號，可能發出選取事件；這不是使用者切換 Workspace。
            isApplyingSelection = true
            tableView.reloadData()
            isApplyingSelection = false
        }
        lastStatuses = statuses
        applySelection()
        reloadOrphanedTasks()
    }

    private func makeEntries(statuses: [WorkspaceID: SessionStatus?]) -> [SidebarEntry] {
        SidebarLayout.entries(
            workspaces: manager.workspaces, projects: manager.document.projects,
            collapsed: manager.document.collapsedProjectIDs ?? [], selected: manager.selectedWorkspace?.id,
            status: { statuses[$0] ?? nil }, sshEntries: { manager.sshEntries(in: $0) })
    }

    private func makeRows(entries: [SidebarEntry], statuses: [WorkspaceID: SessionStatus?]) -> [Row] {
        entries.compactMap { entry in
            switch entry {
            case .group(let group):
                return .group(group)
            case .workspace(let id, let group, let shortcut):
                guard let workspace = manager.workspace(id) else { return nil }
                return .workspace(WorkspaceRow(
                    id: id,
                    name: workspace.name,
                    status: statuses[id] ?? nil,
                    detail: detail(for: workspace),
                    runningCount: manager.sessionCounts(in: id),
                    shortcutNumber: shortcut,
                    isGrouped: group != nil))
            case .ssh(let workspaceID, let entry):
                let status = SessionStatus.summary(of: entry.sessions.map { manager.status(of: $0, in: workspaceID) })
                return .ssh(SidebarSSHRow(workspaceID: workspaceID, entry: entry, status: status))
            }
        }
    }

    /// 點到群組列只展開或收合，不切換 Workspace；點到 SSH 列開啟該項目（由開啟流程切到它的 Workspace）。
    /// 兩者都不是選取列，Workspace 列的切換走選取事件。
    func activateRow(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .group(let group):
            manager.setGroupCollapsed(group.projectID, !manager.isGroupCollapsed(group.projectID))
        case .ssh(let ssh):
            onOpenSSH?(ssh.entry.id, ssh.workspaceID, .jumpOrOpen)
        case .workspace:
            break
        }
    }

    /// `clickedRow` 是按下時的列號，放開時列可能已經移動：點 Workspace 列會切換選取，收合群組裡前一個選取的成員
    /// 回到隱藏，底下的列往上移，舊列號就指到別列（例如下面的群組列）。所以要核對還是不是按下的那一列。
    @objc private func tableViewClicked() {
        let row = tableView.clickedRow
        guard rows.indices.contains(row), rows[row].id == pressedRowID else { return }
        activateRow(row)
    }

    /// VoiceOver 的「按下」：cell 可能是重載前建立的，用識別值找回現在的列號。
    private func activateRow(withID id: RowID) -> Bool {
        guard let row = rows.firstIndex(where: { $0.id == id }) else { return false }
        activateRow(row)
        return true
    }

    /// 這一列代表的 Workspace；群組列、SSH 列與超出範圍的列號是 nil。
    private func workspaceID(atRow row: Int) -> WorkspaceID? {
        guard rows.indices.contains(row), case .workspace(let workspace) = rows[row] else { return nil }
        return workspace.id
    }

    private func reloadOrphanedTasks() {
        let orphans = (tasks?.tasks ?? []).filter { manager.workspace($0.workspaceID) == nil }
        guard orphans != orphanedTasks else { return }
        orphanedTasks = orphans
        orphanedTaskArea.arrangedSubviews.forEach { $0.removeFromSuperview() }
        orphanedTaskArea.isHidden = orphans.isEmpty
        guard !orphans.isEmpty else { return }
        orphanedTaskArea.addArrangedSubview(Typography.sectionHeader("沒有 Workspace 的任務"))
        for task in orphans {
            let name = NSTextField(labelWithString: "\(task.name)（\(task.state.title)）")
            name.font = Typography.text
            name.lineBreakMode = .byTruncatingTail
            name.toolTip = task.state.tooltip
            // 清理未完成的重試清理；其他（遺失）只能丟棄。兩者都可以只移除紀錄。
            let primary: (String, TaskBarAction) = if case .cleanupFailed = task.state {
                ("重試清理", .retryCleanup)
            } else {
                ("丟棄任務…", .discard)
            }
            let buttons = [primary, ("只移除紀錄…", TaskBarAction.forget)].map { title, action in
                let button = NSButton(title: title, target: self, action: #selector(orphanedTaskButtonPressed(_:)))
                button.bezelStyle = .rounded
                button.controlSize = .small
                button.identifier = NSUserInterfaceItemIdentifier(task.id.description)
                button.tag = action == .forget ? 1 : 0
                return button
            }
            orphanedTaskArea.addArrangedSubview(NSStackView(views: [name, NSView()] + buttons))
        }
    }

    @objc private func orphanedTaskButtonPressed(_ sender: NSButton) {
        guard let task = orphanedTasks.first(where: { $0.id.description == sender.identifier?.rawValue }) else { return }
        if sender.tag == 1 {
            onTaskAction?(task.id, .forget)
        } else if case .cleanupFailed = task.state {
            onTaskAction?(task.id, .retryCleanup)
        } else {
            onTaskAction?(task.id, .discard)
        }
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
    /// 沿 responder chain 交給 `MainWindowController.newTask(_:)`。
    private lazy var newTaskButton: NSButton = {
        let button = quickAccessButton(title: "新任務", symbol: "plus.square", action: #selector(MainWindowController.newTask(_:)))
        button.target = nil
        button.toolTip = "建立任務：新的 worktree 與 branch，並在其中啟動 claude 或 codex（⇧⌘N）"
        return button
    }()

    private func makeQuickAccess() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        let header = Typography.sectionHeader("QUICK ACCESS")
        let stack = NSStackView(views: [separator, header, projectsButton, worktreesButton, newTaskButton])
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
        button.font = Typography.text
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
        } else {
            presentAtWindowCenter(menu)
        }
    }

    private func presentAtWindowCenter(_ menu: NSMenu) {
        guard let contentView = view.window?.contentView else { return }
        let center = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        menu.popUp(positioning: nil, at: center, in: contentView)
    }

    /// SSH 選單：Sidebar 顯示時貼在選取的 Workspace 列下方；收起（例如 Focus Mode）或選取列不在畫面上時在視窗中央。
    func presentSSHMenu(_ menu: NSMenu) {
        if let anchor = sshMenuAnchor {
            menu.popUp(positioning: nil, at: anchor, in: tableView)
        } else {
            presentAtWindowCenter(menu)
        }
    }

    /// SSH 選單貼的位置（表格座標）；nil 表示改在視窗中央。選取列被捲出畫面時貼過去看不到，也改在中央。
    var sshMenuAnchor: NSPoint? {
        let row = tableView.selectedRow
        guard row >= 0, tableView.window != nil, !tableView.isHiddenOrHasHiddenAncestor else { return nil }
        let rowRect = tableView.rect(ofRow: row)
        guard tableView.visibleRect.contains(rowRect) else { return nil }
        return NSPoint(x: rowRect.minX, y: rowRect.maxY)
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

    /// 第二行依序取第一個成立的（spec C1）：
    /// 1. 還沒看過的提示摘要
    /// 2. claude 仍在等你（提示看過也一樣）：「在等你：<在等什麼>」，和提示同樣的寫法與版面
    /// 3. 任務 Workspace：「任務 · <狀態>」，agent 閒置時加「 · {agent} 閒置」，有未貼的意見時加「 · 意見 N」
    /// 4. branch
    /// 5. 目錄
    private func detail(for workspace: WorkspaceModel) -> Detail {
        let task = tasks?.task(forWorkspace: workspace.id)
        let check = task.flatMap { taskCheckSummary?($0.id) }.flatMap { $0.showsInSidebar ? $0 : nil }
        if let notice = manager.latestAttention(in: workspace.id) {
            return .notice(notice.reason.summary, check: check)
        }
        if let waiting = manager.stillWaiting(in: workspace.id) {
            // 和等待提示的摘要同一句：看過提示後第二行的文字與版面都不變，Sidebar 不必重繪這一列。
            return .notice(AgentAlert.waiting(waiting.text).summary, check: check)
        }
        if let task {
            // 走到這裡代表 Workspace 沒有提示（第 1 層沒成立），閒置才值得提醒：agent 做完了、在等下一步。
            let idleAgent = taskAgentPaneStatus(task) == .idle ? task.agentType : nil
            let state = task.state.title(unpastedComments: unpastedComments(task.id), idleAgent: idleAgent)
            let text = ["任務 · \(state)", check?.text].compactMap { $0 }.joined(separator: " · ")
            let tooltip = task.tooltip(addingAgentAndOriginTo: text)
            return .task(text, tooltip: [tooltip, check?.tooltip].compactMap { $0 }.joined(separator: "\n"), check: check)
        }
        let directory = manager.currentDirectory(in: workspace.id) ?? workspace.workingDirectory
        if let branch = branches.branch(for: directory) {
            return .branch(branch)
        }
        return .directory((directory as NSString).abbreviatingWithTildeInPath)
    }

    private func applySelection() {
        let selectedID = manager.selectedWorkspace?.id
        let isNewSelection = selectedID != lastSelectedWorkspaceID
        lastSelectedWorkspaceID = selectedID
        guard let selectedID, let row = rows.firstIndex(where: { $0.id == .workspace(selectedID) }) else {
            tableView.deselectAll(nil)
            return
        }
        if tableView.selectedRow != row {
            isApplyingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            isApplyingSelection = false
        }
        // 只有選取換了才捲動。重載與列號改變不代表使用者要看選取列（別列的狀態更新、被藏的成員轉 WAIT、點群組列展開），
        // 這時捲動會把剛出現的 WAIT 列或游標下的群組列捲走。不看列號：跳到被藏的成員時可能剛好落在同一列。
        if isNewSelection { tableView.scrollRowToVisible(row) }
    }

    /// 從這個清單拖來的項目；其他來源（例如從 Finder 拖來的檔案）為 nil。
    fileprivate func draggedItem(from info: NSDraggingInfo) -> SidebarDrag? {
        info.draggingSource as? NSTableView === tableView ? draggingItem : nil
    }

    func finishDrag() {
        draggingItem = nil
    }

    /// 這次拖放真正的放置點；不合法時為 nil。
    fileprivate func drop(proposedRow row: Int, info: NSDraggingInfo) -> SidebarDrop? {
        guard let dragging = draggedItem(from: info) else { return nil }
        return SidebarLayout.drop(
            proposedRow: row, dragging: dragging, entries: entries, workspaces: manager.workspaces)
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        populateWorkspaceItems(menu, isTask: false)
        return menu
    }

    private func populateWorkspaceItems(_ menu: NSMenu, isTask: Bool) {
        menu.removeAllItems()
        menu.addItem(withTitle: "重新命名…", action: #selector(renameClickedWorkspace), keyEquivalent: "")
        menu.addItem(withTitle: "Workspace 設定…", action: #selector(editClickedWorkspaceSettings), keyEquivalent: "")
        menu.addItem(withTitle: "新增 SSH 連線…", action: #selector(addSSHToClickedWorkspace), keyEquivalent: "")
        menu.addItem(withTitle: "關閉（結束其中的終端機）", action: #selector(closeClickedWorkspace), keyEquivalent: "")
        menu.addItem(.separator())
        // 任務 Workspace 的「刪除」其實是丟棄任務（只刪 Workspace 會留下 worktree 與 branch），標題要照實寫。
        menu.addItem(withTitle: isTask ? "丟棄任務…" : "刪除 Workspace…", action: #selector(deleteClickedWorkspace), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
    }

    /// 右鍵點到的項目；選單開啟時記下識別值。計時器在 `.common` 模式，選單開著時列會變動，
    /// 列號和 `clickedRow` 都可能已經指到別列。
    private var contextMenuTarget: RowID?
    /// 右鍵選單開著的那一列；選單關閉時清掉（`contextMenuTarget` 要留到選單項目的動作執行完）。
    private var menuOpenRowID: RowID? {
        didSet { refreshSSHMenuState() }
    }

    /// 選單依列的種類重建（spec 5.5）：群組列只有展開或收合，SSH 列看保存與否，Workspace 列是既有項目。
    func prepareContextMenu(_ menu: NSMenu, forRow row: Int) {
        contextMenuTarget = rows.indices.contains(row) ? rows[row].id : nil
        switch contextMenuTarget {
        case .group(let projectID):
            populate(menu, with: [(manager.isGroupCollapsed(projectID) ? "展開" : "收合", #selector(toggleClickedGroup))])
        case .ssh(_, .saved):
            populate(menu, with: [
                ("連線", #selector(connectClickedSSH)), ("再開一個區塊", #selector(openAnotherClickedSSH)),
                ("編輯…", #selector(editClickedSSH)), ("刪除", #selector(deleteClickedSSH)),
            ])
        case .ssh(_, .unsaved):
            populate(menu, with: [("保存", #selector(saveClickedSSH)), ("再開一個區塊", #selector(openAnotherClickedSSH))])
        case .workspace, nil:
            let isTask = clickedWorkspaceID.flatMap { tasks?.task(forWorkspace: $0) } != nil
            populateWorkspaceItems(menu, isTask: isTask)
        }
    }

    private func populate(_ menu: NSMenu, with items: [(title: String, action: Selector)]) {
        menu.removeAllItems()
        for item in items {
            menu.addItem(withTitle: item.title, action: item.action, keyEquivalent: "").target = self
        }
    }

    /// 未保存的 SSH 列在自己的選單開著時也顯示保存按鈕（spec 4.3）。
    private func refreshSSHMenuState() {
        tableView.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? SidebarSSHRowView, rows.indices.contains(row) else { return }
            cell.isMenuOpen = rows[row].id == menuOpenRowID
        }
    }

    private var clickedWorkspaceID: WorkspaceID? {
        if case .workspace(let id) = contextMenuTarget { id } else { nil }
    }

    /// 選取的成員在群組內才處理，回傳是否已處理；不在群組內時方向鍵交還給表格。
    private func setSelectedGroupCollapsed(_ isCollapsed: Bool) -> Bool {
        guard let id = manager.selectedWorkspace?.id, let projectID = manager.groupID(of: id) else { return false }
        manager.setGroupCollapsed(projectID, isCollapsed)
        return true
    }

    @objc private func toggleClickedGroup() {
        guard case .group(let projectID) = contextMenuTarget else { return }
        manager.setGroupCollapsed(projectID, !manager.isGroupCollapsed(projectID))
    }

    @objc private func connectClickedSSH() {
        guard case .ssh(let workspaceID, let entryID) = contextMenuTarget else { return }
        onOpenSSH?(entryID, workspaceID, .jumpOrOpen)
    }

    @objc private func openAnotherClickedSSH() {
        guard case .ssh(let workspaceID, let entryID) = contextMenuTarget else { return }
        onOpenSSH?(entryID, workspaceID, .openAnother)
    }

    @objc private func editClickedSSH() {
        guard case .ssh(let workspaceID, .saved(let id)) = contextMenuTarget, let window = view.window else { return }
        SSHConnectionSheet.present(workspaceID: workspaceID, editing: id, manager: manager, window: window)
    }

    /// 只移除清單項目，不中斷連線中的區塊（spec 5.5），所以不用確認。
    @objc private func deleteClickedSSH() {
        guard case .ssh(let workspaceID, .saved(let id)) = contextMenuTarget else { return }
        manager.removeSSHConnection(id, in: workspaceID)
    }

    @objc private func saveClickedSSH() {
        guard case .ssh(let workspaceID, .unsaved(let command)) = contextMenuTarget else { return }
        saveUnsavedSSH(command, in: workspaceID)
    }

    @objc private func addSSHToClickedWorkspace() {
        guard let id = clickedWorkspaceID, let window = view.window else { return }
        SSHConnectionSheet.present(workspaceID: id, editing: nil, manager: manager, window: window)
    }

    /// 用連線目標當名稱直接存（spec 5.5）；參數有 sshpass 這類存不了的情況要說明原因。
    private func saveUnsavedSSH(_ command: SSHCommand, in workspaceID: WorkspaceID) {
        do {
            try manager.saveUnsavedSSH(command, in: workspaceID)
        } catch {
            guard let window = view.window else { return }
            Self.saveFailureAlert(for: error).beginSheetModal(for: window)
        }
    }

    static func saveFailureAlert(for error: Error) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "無法保存連線"
        alert.informativeText = (error as? SSHCommandError)?.message ?? (error as? SSHConnectionError)?.message
            ?? error.localizedDescription
        return alert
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
        // 只刪 Workspace 會留下 worktree 與 branch，任務一律走丟棄。
        if let task = tasks?.task(forWorkspace: id) {
            onTaskAction?(task.id, .discard)
            return
        }
        WorkspaceActions.deleteWorkspace(id, manager: manager, window: window)
    }
}

extension WorkspaceSidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// 需要注意的列多一行，通知內容才看得到重點（例如「需要你的許可才能執行 git push」）。
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return tableView.rowHeight }
        switch rows[row] {
        case .group:
            return Self.groupRowHeight
        case .ssh:
            return Self.sshRowHeight
        case .workspace(let workspace):
            if case .notice = workspace.detail { return Self.noticeRowHeight }
            return tableView.rowHeight
        }
    }

    fileprivate static let noticeRowHeight: CGFloat = 74
    fileprivate static let groupRowHeight: CGFloat = 32
    fileprivate static let sshRowHeight: CGFloat = 24

    /// 群組列和 SSH 列不是選取列，不畫卡片；每一列都依它在群組裡的位置畫分隔線與導引線。
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = workspaceID(atRow: row) == nil ? SidebarTableRowView() : WorkspaceTableRowView()
        rowView.decoration = rowDecorations.indices.contains(row) ? rowDecorations[row] : SidebarRowDecoration()
        return rowView
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        workspaceID(atRow: row) != nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .group(let group):
            let identifier = NSUserInterfaceItemIdentifier("SidebarGroupRow")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SidebarGroupRowView
                ?? SidebarGroupRowView(identifier: identifier)
            cell.configure(group)
            let rowID = rows[row].id
            cell.onPress = { [weak self] in self?.activateRow(withID: rowID) ?? false }
            return cell
        case .ssh(let ssh):
            let identifier = NSUserInterfaceItemIdentifier("SidebarSSHRow")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SidebarSSHRowView
                ?? SidebarSSHRowView(identifier: identifier)
            cell.configure(ssh)
            let rowID = rows[row].id
            cell.onPress = { [weak self] in self?.activateRow(withID: rowID) ?? false }
            cell.isMenuOpen = menuOpenRowID == rowID
            cell.onSave = nil
            if case .unsaved(let command) = ssh.entry.id {
                cell.onSave = { [weak self] in self?.saveUnsavedSSH(command, in: ssh.workspaceID) }
            }
            return cell
        case .workspace(let current):
            let identifier = NSUserInterfaceItemIdentifier("WorkspaceRow")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? WorkspaceRowView
                ?? WorkspaceRowView(identifier: identifier)
            let previous = previousStatuses.removeValue(forKey: current.id) ?? current.status
            cell.configure(current, previousStatus: previous)
            cell.isSelectedRow = row == tableView.selectedRow
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshSelectionStyle()
        guard !isApplyingSelection, let id = workspaceID(atRow: tableView.selectedRow) else { return }
        manager.selectWorkspace(id)
    }

    // MARK: 拖曳排序

    /// 群組收合時成員不能拖（規格 4.1）；群組列拖的是整組；SSH 列跟著所屬的 Workspace，自己不能拖。
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        draggingItem = nil
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .ssh:
            return nil
        case .group(let group):
            draggingItem = .group(group.projectID)
        case .workspace(let workspace):
            if let projectID = manager.groupID(of: workspace.id), manager.isGroupCollapsed(projectID) { return nil }
            draggingItem = .workspace(workspace.id)
        }
        let item = NSPasteboardItem()
        item.setString("row", forType: Self.rowDragType)
        return item
    }

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        finishDrag()
    }

    /// 排序：放置點交給 `SidebarLayout.drop` 調整（成員留在群組內、外人不切開群組、不切開 Workspace 和它的 SSH 列）。
    /// 搬終端機：放到目標 Workspace 那一列或它的 SSH 列上，不能是終端機目前所在的 Workspace，群組列不接受。
    func tableView(
        _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        if let transfer = TerminalTransfer(pasteboard: info.draggingPasteboard) {
            guard let target = transferTarget(proposedRow: row), manager.canTransfer(transfer, to: target.workspaceID)
            else { return [] }
            if target.row != row || dropOperation != .on {
                tableView.setDropRow(target.row, dropOperation: .on)
            }
            return .move
        }
        guard let drop = drop(proposedRow: row, info: info) else { return [] }
        if drop.row != row || dropOperation != .above {
            tableView.setDropRow(drop.row, dropOperation: .above)
        }
        return .move
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        if let transfer = TerminalTransfer(pasteboard: info.draggingPasteboard) {
            guard let target = transferTarget(proposedRow: row), manager.transfer(transfer, to: target.workspaceID)
            else { return false }
            onActivateTerminal?()
            return true
        }
        guard let dragging = draggedItem(from: info), let drop = drop(proposedRow: row, info: info) else { return false }
        switch dragging {
        case .workspace(let id):
            manager.moveWorkspaces([id], before: drop.before)
        case .group(let projectID):
            // 收合時被藏的成員也要一起搬，所以用文件順序的全部成員。
            let block = manager.workspaces.map(\.id).filter { manager.groupID(of: $0) == projectID }
            manager.moveWorkspaces(block, before: drop.before)
        }
        return true
    }

    /// 終端機要搬到哪個 Workspace、標示哪一列：游標在列與列之間時算下面那一列，在清單最後面時算最後一列。
    /// SSH 列算它所屬的 Workspace，標示改到那個 Workspace 列，看得出終端機會搬去哪裡；群組列不接受。
    private func transferTarget(proposedRow row: Int) -> (row: Int, workspaceID: WorkspaceID)? {
        let candidate = min(row, rows.count - 1)
        guard rows.indices.contains(candidate) else { return nil }
        switch rows[candidate] {
        case .workspace(let workspace):
            return (candidate, workspace.id)
        case .ssh(let ssh):
            guard let owner = rows.firstIndex(where: { $0.id == .workspace(ssh.workspaceID) }) else { return nil }
            return (owner, ssh.workspaceID)
        case .group:
            return nil
        }
    }
}

/// 按 Return 時把焦點交回終端機的清單。
private final class SidebarTableView: NSTableView {
    var onReturn: (() -> Void)?
    /// ←（false 代表收合）與 →（true 代表展開）；回傳 false 表示沒處理，照表格原本的行為。
    var onHorizontalArrow: ((_ isExpanding: Bool) -> Bool)?
    /// 按下滑鼠時游標下的列與連點次數，在 AppKit 開始追蹤這次點擊之前回報。
    var onMouseDown: ((_ row: Int, _ clickCount: Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(row(at: convert(event.locationInWindow, from: nil)), event.clickCount)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else if event.keyCode == 123 || event.keyCode == 124,
                  onHorizontalArrow?(event.keyCode == 124) == true {
            return
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Sidebar 的列框：依 `SidebarRowDecoration` 畫群組的分隔線與成員導引線（1pt、`separatorColor`，和 Inspector 的樹狀線同色）。
///
/// 線是列框裡的子 View，框在 `layout()` 直接算、不加 constraint，cell 與任何列的內容都不會被推動（The Fixed Column Rule）。
/// 線疊在選取卡片之上，導引線經過選取中的成員時才不會被卡片蓋住而斷開。
class SidebarTableRowView: NSTableRowView {
    /// 導引線的 x（列框座標）：選取卡片左緣與狀態欄左緣（source list 的列內容從 16pt 開始）的中間，
    /// 落在狀態欄左邊的留白裡；分隔線也從這裡畫起，和導引線在群組最後一列接成一個角。
    static let guideLineX = (WorkspaceTableRowView.cardInset.width + WorkspaceSidebarViewController.contentLeading
        - WorkspaceSidebarViewController.rowContentIndent) / 2

    var decoration = SidebarRowDecoration() {
        didSet {
            topSeparator.isHidden = !decoration.separatorAbove
            bottomSeparator.isHidden = !decoration.separatorBelow
            guideLine.isHidden = !decoration.guideLine
            needsLayout = true
        }
    }

    private let topSeparator = SidebarHairlineView()
    private let bottomSeparator = SidebarHairlineView()
    private let guideLine = SidebarHairlineView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for line in [topSeparator, bottomSeparator, guideLine] {
            line.isHidden = true
            addSubview(line)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SidebarTableRowView 不支援從 Interface Builder 建立")
    }

    override func layout() {
        super.layout()
        let lineX = Self.guideLineX
        let separatorWidth = max(0, bounds.width - 2 * lineX)
        let (topY, bottomY) = isFlipped ? (bounds.minY, bounds.maxY - 1) : (bounds.maxY - 1, bounds.minY)
        topSeparator.frame = NSRect(x: lineX, y: topY, width: separatorWidth, height: 1)
        bottomSeparator.frame = NSRect(x: lineX, y: bottomY, width: separatorWidth, height: 1)
        // 下緣有分隔線時導引線停在它上面：兩條半透明的線疊在一起，交會處會變深。
        let guideHeight = bounds.height - (decoration.separatorBelow ? 1 : 0)
        let guideY = isFlipped ? bounds.minY : bounds.maxY - guideHeight
        guideLine.frame = NSRect(x: lineX, y: guideY, width: 1, height: guideHeight)
    }
}

/// 1pt 的線，填滿自己的框；顏色在繪製時依目前外觀解析，淺色、深色切換不用重設。
/// 不接滑鼠，點在線上就是點在那一列。
final class SidebarHairlineView: NSView {
    let color: NSColor = .separatorColor

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// Workspace 列的選取卡片：無彩淺灰底、1pt 細框、圓角，沒有陰影。
///
/// source list 的選取由系統以 visual effect 畫出，沒辦法改成卡片，所以表格關掉系統選取，改在列裡放一層 View。
/// 卡片是無彩的灰，不是狀態色，不違反 One Plate Rule；文字維持一般顏色，不反白。
/// Sidebar 取得鍵盤焦點時，細框改用強調色，看得出焦點在清單上。
final class WorkspaceTableRowView: SidebarTableRowView {
    static let cornerRadius: CGFloat = 10
    /// 卡片左右離 Sidebar 邊緣 4pt；上下各內縮 4pt，相鄰兩列之間留 8pt 空隙。
    static let cardInset = NSSize(width: Spacing.tight, height: Spacing.tight)
    private let card = NSView()

    override var isSelected: Bool {
        didSet { updateCard() }
    }

    override var isEmphasized: Bool {
        didSet { updateCard() }
    }

    /// 卡片是淺灰底，選取列的文字不反白。
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    /// 測試用：卡片是否顯示。
    var isShowingCard: Bool { !card.isHidden }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        card.wantsLayer = true
        card.layer?.cornerRadius = Self.cornerRadius
        card.layer?.borderWidth = 1
        card.isHidden = true
        addSubview(card, positioned: .below, relativeTo: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceTableRowView 不支援從 Interface Builder 建立")
    }

    override func layout() {
        super.layout()
        card.frame = bounds.insetBy(dx: Self.cardInset.width, dy: Self.cardInset.height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCard()
    }

    /// layer 的 CGColor 不會跟著外觀與強調色更新，選取狀態或外觀改變時重新套用。
    /// 底色與 Inspector 分組卡片同一類（無彩、半透明），在淺色與深色材質上都看得出來。
    private func updateCard() {
        card.isHidden = !isSelected
        let border: NSColor = isEmphasized ? .controlAccentColor : .tertiaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            card.layer?.borderColor = border.cgColor
        }
    }
}

/// Sidebar 的一列，像一行終端機 prompt：
///
///     [RUN ] Splex                    ⌘3        [WAIT] splex · agent       ⌘1
///            ⎇ main                     3         💬 Claude 需要你的許可才能執行
///                                                    git push
///
/// 狀態欄位固定寬度，名稱與第二行從同一條線開始，視線可以由上往下掃過所有狀態。
/// 需要注意時第二行改為通知內容，從狀態欄位的左緣開始、用滿整列寬度、最多兩行，不顯示數量。
/// 狀態欄位的符號對齊 Sidebar 的內容起點，色塊往左突出（像懸掛標點），文字線才不會被推開。
/// 選取列是淺灰卡片（`WorkspaceTableRowView`），文字顏色不變。
private final class WorkspaceRowView: NSTableCellView {
    private let badge = StatusBadge()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailIcon = NSImageView()
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    /// 第二行尾端的檢查符號（提示層與任務層），不壓縮。
    private let checkIcon = NSImageView()
    private let countLabel = Typography.dataLabel()
    private let shortcutLabel = Typography.dataLabel()
    private var detail: WorkspaceSidebarViewController.Detail = .directory("")
    private var detailBelowName: NSLayoutConstraint!
    private var detailBelowBadge: NSLayoutConstraint!
    private weak var firstLine: NSStackView?
    private weak var secondLine: NSStackView?

    /// 兩行文字在 60pt 的列（52pt 的卡片）裡上下置中；通知列多出的一行往下長。
    private static let contentTop: CGFloat = 14

    var isSelectedRow = false {
        didSet { applyFonts() }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.maximumNumberOfLines = 2
        detailLabel.cell?.truncatesLastVisibleLine = true
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 第二行沒有彈性空白：說明文字撐滿剩下的寬度，數量貼齊右側。
        detailLabel.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        detailIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
        detailIcon.setContentHuggingPriority(.required, for: .horizontal)
        checkIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        checkIcon.setContentHuggingPriority(.required, for: .horizontal)
        checkIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        checkIcon.isHidden = true
        for view in [detailIcon, checkIcon, countLabel, shortcutLabel] as [NSView] {
            view.setAccessibilityElement(false)
        }
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.toolTip = "還開著／全部終端機"
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)

        let firstLine = NSStackView(views: [badge, nameLabel, NSView(), shortcutLabel])
        firstLine.spacing = Spacing.tight
        firstLine.setCustomSpacing(Spacing.small, after: nameLabel)
        let secondLine = NSStackView(views: [detailIcon, detailLabel, checkIcon, countLabel])
        secondLine.spacing = Spacing.tight
        // 檢查符號和數量是兩件事，多留一點距離，免得看成一組。
        secondLine.setCustomSpacing(Spacing.small, after: checkIcon)
        secondLine.alignment = .firstBaseline
        self.firstLine = firstLine
        self.secondLine = secondLine
        for line in [firstLine, secondLine] {
            line.translatesAutoresizingMaskIntoConstraints = false
            addSubview(line)
        }
        // source list 的列本身從 16pt 開始（實測）；狀態欄位的符號有 4pt 內距，往左移同樣距離讓符號對齊起點。
        detailBelowName = secondLine.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor)
        let indent = WorkspaceSidebarViewController.rowContentIndent
        detailBelowBadge = secondLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent)
        NSLayoutConstraint.activate([
            firstLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent - Spacing.tight),
            // 右側和左側同樣內縮，卡片裡左右留白一致。
            firstLine.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -indent),
            firstLine.topAnchor.constraint(equalTo: topAnchor, constant: Self.contentTop),
            secondLine.trailingAnchor.constraint(equalTo: firstLine.trailingAnchor),
            secondLine.topAnchor.constraint(equalTo: firstLine.bottomAnchor, constant: Spacing.hairline),
            detailBelowName,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceRowView 不支援從 Interface Builder 建立")
    }

    /// 多行的通知需要知道可用寬度才能換行。從整行寬度推算，不用說明文字自己的寬度，
    /// 否則一開始算出的窄寬度會讓文字一直維持窄的換行結果。
    override func layout() {
        super.layout()
        guard let secondLine else { return }
        let countWidth = countLabel.isHidden ? 0 : countLabel.intrinsicContentSize.width + secondLine.spacing
        // 符號前面隔 spacing；後面接數量時那段距離是 Spacing.small（countWidth 已經算了 spacing，這裡補差額）。
        let gapAfterCheck = countLabel.isHidden ? 0 : Spacing.small - secondLine.spacing
        let checkWidth = checkIcon.isHidden ? 0 : checkIcon.intrinsicContentSize.width + secondLine.spacing + gapAfterCheck
        let width = max(
            0, secondLine.frame.width - detailIcon.intrinsicContentSize.width - secondLine.spacing - countWidth - checkWidth)
        if abs(detailLabel.preferredMaxLayoutWidth - width) > 0.5 {
            detailLabel.preferredMaxLayoutWidth = width
            needsLayout = true
        }
    }

    /// previousStatus：這個 Workspace 上一輪的狀態（由清單提供，不看 cell 自己顯示過什麼）。
    fileprivate func configure(_ row: WorkspaceSidebarViewController.WorkspaceRow, previousStatus: SessionStatus?) {
        badge.setStatus(row.status, previous: previousStatus)
        detail = row.detail
        nameLabel.stringValue = row.name
        // 成員的名稱常常前綴相同（案號、Project 名），改中段截斷才看得到尾端的差異；被截斷時 tooltip 看完整名稱。
        nameLabel.lineBreakMode = row.isGrouped ? .byTruncatingMiddle : .byTruncatingTail
        nameLabel.toolTip = row.isGrouped ? row.name : nil
        if let firstLine {
            let indent = row.isGrouped ? WorkspaceSidebarViewController.memberNameIndent : 0
            firstLine.setCustomSpacing(firstLine.spacing + indent, after: badge)
        }
        detailLabel.stringValue = row.detail.text
        detailLabel.toolTip = row.detail.tooltip
        let isNotice: Bool
        switch row.detail {
        case .branch:
            detailIcon.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
            detailLabel.lineBreakMode = .byTruncatingMiddle
            isNotice = false
        case .directory:
            detailIcon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            detailLabel.lineBreakMode = .byTruncatingHead
            isNotice = false
        case .task:
            detailIcon.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
            detailLabel.lineBreakMode = .byTruncatingTail
            isNotice = false
        case .notice:
            detailIcon.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
            detailLabel.lineBreakMode = .byWordWrapping
            isNotice = true
        }
        let check = row.detail.check
        checkIcon.image = check?.symbolImage()
        checkIcon.toolTip = check == nil ? nil : row.detail.tooltip
        checkIcon.isHidden = check == nil
        detailLabel.maximumNumberOfLines = isNotice ? 2 : 1
        detailBelowName.isActive = !isNotice
        detailBelowBadge.isActive = isNotice
        countLabel.isHidden = isNotice || row.status == nil
        countLabel.stringValue = row.runningCount.text
        shortcutLabel.stringValue = row.shortcutNumber.map { "⌘\($0)" } ?? ""
        applyFonts()
        applyColors()

        let status = row.status.map { "，\($0.spokenName)" } ?? "，沒有終端機"
        let count = row.status == nil ? "" : "，\(row.runningCount.spokenText)"
        let shortcut = row.shortcutNumber.map { "，快捷鍵 Command \($0)" } ?? ""
        setAccessibilityLabel("\(row.name)\(status)，\(row.detail.spokenText)\(count)\(shortcut)")
    }

    /// 任務層：「任務 · 進行中 · 」後面接彩色短句；符號在尾端的 `checkIcon`，文字太長時截斷的是這段。
    private static func taskText(
        _ text: String, check: TaskCheckSummary, in appearance: NSAppearance
    ) -> NSAttributedString {
        let plain: [NSAttributedString.Key: Any] = [.font: Typography.data, .foregroundColor: NSColor.secondaryLabelColor]
        let prefix = String(text.dropLast(check.text.count))
        let result = NSMutableAttributedString(string: prefix, attributes: plain)
        result.append(NSAttributedString(
            string: check.text, attributes: [.font: Typography.data, .foregroundColor: check.color(in: appearance)]))
        return result
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// 選取中或需要注意時名稱用粗體；層次靠字重，不靠字級。
    private func applyFonts() {
        let emphasized = isSelectedRow || badge.status == .waiting
        nameLabel.font = emphasized ? Typography.textEmphasized : Typography.text
    }

    private func applyColors() {
        let isNotice = if case .notice = detail { true } else { false }
        nameLabel.textColor = .labelColor
        detailLabel.font = isNotice ? Typography.text : Typography.data
        detailLabel.textColor = isNotice ? .labelColor : .secondaryLabelColor
        detailIcon.contentTintColor = .secondaryLabelColor
        if let check = detail.check { checkIcon.contentTintColor = check.color(in: effectiveAppearance) }
        if case .task(let text, _, let check?) = detail {
            detailLabel.attributedStringValue = Self.taskText(text, check: check, in: effectiveAppearance)
        }
        countLabel.textColor = .secondaryLabelColor
        shortcutLabel.textColor = .secondaryLabelColor
    }
}

/// Sidebar 的群組列，像一個小標題：狀態欄、資料夾圖示、粗體的 Project 名稱、成員數、列尾 chevron。
///
///     [    ] <folder.fill> l1-ems               5 個 ⌄
///
/// 狀態欄和其他列對齊同一條線（The Fixed Column Rule）：展開時留寬但隱藏，收合時是被藏起來的成員的彙總。
/// 在等你或失敗的成員收合時仍然留著自己的列，彙總裡不會有它們，所以這裡不會出現第二個 WAIT 色塊，也不用閃爍。
/// 資料夾圖示從未分組名稱那條線開始，名稱接在圖示後面，比成員名稱更靠右，看得出是這一組的標題。
/// 右側只寫成員數、不寫成員的 ⌘ 編號範圍：「5 個 · ⌘2–6」的 6 會被看成數量，範圍也會把 220pt 下限的名稱擠掉。
final class SidebarGroupRowView: NSTableCellView {
    /// VoiceOver 的「按下」；回傳是否有處理。點擊不走這裡，由表格的動作處理。
    var onPress: (() -> Bool)?
    private let badge = StatusBadge()
    private let folderIcon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let countLabel = Typography.dataLabel()
    private let chevron = NSImageView()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        folderIcon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
        folderIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        folderIcon.contentTintColor = .secondaryLabelColor
        nameLabel.font = Typography.textEmphasized
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .secondaryLabelColor
        // 名稱太長時截斷的是名稱，圖示、成員數與 chevron 維持完整。
        for view in [folderIcon, countLabel, chevron] as [NSView] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            view.setAccessibilityElement(false)
        }

        let line = NSStackView(views: [badge, folderIcon, nameLabel, NSView(), countLabel, chevron])
        line.spacing = Spacing.tight
        line.setCustomSpacing(Spacing.small, after: nameLabel)
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        let indent = WorkspaceSidebarViewController.rowContentIndent
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent - Spacing.tight),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -indent),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SidebarGroupRowView 不支援從 Interface Builder 建立")
    }

    func configure(_ group: SidebarGroup) {
        badge.status = group.hiddenStatus
        // 狀態欄隱藏時不留舊狀態的 tooltip（cell 會重用），滑過去看到的是群組列自己的。
        badge.toolTip = group.hiddenStatus?.spokenName
        nameLabel.stringValue = group.name
        countLabel.stringValue = "\(group.memberCount) 個"
        chevron.image = NSImage(
            systemSymbolName: group.isCollapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)

        let count = "\(group.memberCount) 個 Workspace"
        toolTip = "\(group.name)\n\(count)"
        let waiting = group.waitingCount > 0 ? "\(group.waitingCount) 個在等你" : nil
        let spoken = [group.name, "群組", count, waiting, group.isCollapsed ? "已收合" : "已展開"].compactMap { $0 }
        setAccessibilityLabel(spoken.joined(separator: "，"))
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?() ?? false
    }
}

extension WorkspaceSidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        prepareContextMenu(menu, forRow: tableView.clickedRow)
    }

    /// `menuNeedsUpdate` 先執行，這時 `contextMenuTarget` 已經是這次點到的列。
    func menuWillOpen(_ menu: NSMenu) {
        menuOpenRowID = contextMenuTarget
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpenRowID = nil
    }
}
