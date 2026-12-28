import AppKit

/// 左側 Workspace 清單。
///
/// - 點選或方向鍵切換 Workspace，按 Return 把焦點交回終端機。
/// - 右鍵選單：重新命名、關閉（結束終端機）、刪除。
/// - 清單順序固定，不因狀態改變重新排序，⌘1~9 的對應才不會跑掉。
/// - 每列像一行終端機 prompt：固定欄位的狀態符號（黃色實心＝WAIT、綠色實心＝RUN、空心＝IDLE）、名稱、⌘N；
///   第二行是 branch（不在 Git repository 時是目錄），需要注意或 claude 仍在等你時改為通知內容，順序見 `detail(for:)`。
/// - 同一個 Project 有 2 個以上成員時自動成群（`SidebarLayout`）：群組列點一下展開或收合，不是選取列；
///   收合時整組收起，群組列顯示整組的狀態。群組前後靠留白分開（算在列高裡，`SidebarTableRowView`）。
/// - 每個 Workspace 列底下是它的 SSH 項目（`SidebarSSHRowView`）：點一下開啟或跳到連線中的窗格，也不是選取列。
/// - 選取卡片包住選取的 Workspace 和它的 SSH 列；選取的成員被收起來時畫在群組列上（表格沒有選取列）。
///   換選取只更新列框，不重載表格。
/// - 從 Project 或目前 repository 的 Git worktree 開啟 Workspace（已有就切換過去）的選單由這裡產生，
///   入口是選單指令 ⇧⌘O / ⌥⌘O，在視窗中央彈出；⇧⌘L 把鍵盤焦點移到清單。
@MainActor
final class WorkspaceSidebarViewController: NSViewController {
    var onActivateTerminal: (() -> Void)?
    var onWorkspaceClick: (() -> (() -> Void)?)?
    var presentTransferError: @MainActor (Error, NSWindow) -> Void = WorkspaceSidebarViewController.showTransferError
    private(set) lazy var departmentList: DepartmentSidebarView? = manager.departments.map { _ in DepartmentSidebarView() }
    /// 點 SSH 列、或選單的「連線」「再開一個區塊」，交給主視窗開啟（spec 5.3）。
    var onOpenSSH: ((SSHEntry.ID, WorkspaceID, SSHOpenMode) -> Void)?

    private let manager: WorkspaceManager
    private let tableView = SidebarTableView()
    private var rows: [Row] = []
    /// 產生 `rows` 的那一份版面；拖放要用它算放置點，不能重算（重算可能和畫面上的列不一致）。
    private var entries: [SidebarEntry] = []
    /// 每一列上下的留白，和 `entries`、`rows` 一一對應。
    private var rowGaps: [SidebarRowGaps] = []
    /// 選取卡片在每一列畫的那一段，和 `entries`、`rows` 一一對應。
    private var cardSegments: [SidebarCardSegment?] = []
    /// 正在拖的項目；用識別值記，拖曳途中列會變動，列號會失效。拖曳結束就清掉。
    private var draggingItem: SidebarDrag?
    private var isApplyingSelection = false
    /// 這次滑鼠按下時點到的列；用識別值記，點擊過程中列可能變動。連點的第二下以後是 nil。
    private var pressedRowID: RowID?
    private var lastSelectedWorkspaceID: WorkspaceID?
    /// 上次判斷提示列高度時的表格寬度。
    private var measuredTableWidth: CGFloat = 0
    /// Sidebar 內容的左側起點：列內容比 source list 的 16pt 再內縮 4pt，選取卡片裡的左右留白才寬鬆；
    /// 標題對齊到同一條線。
    static let contentLeading: CGFloat = 20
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
        /// `tally` 只在收合時有內容：全部成員的終端機計數（展開時成員各自顯示）。
        case group(SidebarGroup, tally: StatusTally)
        case ssh(SidebarSSHRow)

        var id: RowID {
            switch self {
            case .workspace(let row): .workspace(row.id)
            case .group(let group, _): .group(group.projectID)
            case .ssh(let row): .ssh(row.workspaceID, row.entry.id)
            }
        }
    }

    fileprivate struct WorkspaceRow: Equatable {
        let id: WorkspaceID
        let name: String
        /// nil 表示沒有終端機。
        let status: SessionStatus?
        /// 狀態欄位只顯示最優先的一個，計數補上各有幾個在等、在跑。
        let tally: StatusTally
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
        tableView.backgroundColor = .clear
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
            guard let self else { return nil }
            pressedRowID = clickCount == 1 && rows.indices.contains(row) ? rows[row].id : nil
            return workspaceID(atRow: row)
        }
        tableView.onWorkspaceClick = { [weak self] in self?.onWorkspaceClick?() }
        // 拖曳列可以調整 Workspace 順序，拖曳時其他列讓出空位標示放開後的位置；
        // 窗格標題列或 Tab 拖到某一列上，則是把終端機搬到那個 Workspace。
        tableView.registerForDraggedTypes([Self.rowDragType, TerminalTransfer.pasteboardType])
        tableView.draggingDestinationFeedbackStyle = .gap
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.onReturn = { [weak self] in self?.onActivateTerminal?() }
        tableView.onHorizontalArrow = { [weak self] isExpanding in self?.setSelectedGroupCollapsed(!isExpanding) ?? false }
        tableView.onVerticalArrow = { [weak self] isDown in self?.moveFromHiddenSelection(down: isDown) ?? false }
        tableView.onFocusChange = { [weak self] in self?.refreshCards() }
        tableView.setAccessibilityLabel("Workspace 清單")

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        tableView.trackClipView(scrollView.contentView)
        scrollView.hasVerticalScroller = true
        // 系統設定為「一律顯示捲軸」時，Workspace 沒超出版面也會留一條捲軸軌道；只在需要捲動時才顯示。
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        // 沿 responder chain 交給 `MainWindowController.newWorkspace(_:)`，和 ⌘N 一樣先關掉蓋住的檢視。
        let addButton = NSButton(
            image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Workspace") ?? NSImage(),
            target: nil, action: #selector(MainWindowController.newWorkspace(_:)))
        Self.styleSectionAddButton(addButton, hint: "新增 Workspace（⌘N）")
        let headerRow = Self.makeSectionHeader("WORKSPACES", addButton: addButton)

        orphanedTaskArea.orientation = .vertical
        orphanedTaskArea.alignment = .leading
        orphanedTaskArea.spacing = Spacing.tight
        orphanedTaskArea.edgeInsets = NSEdgeInsets(
            top: Spacing.small, left: Self.contentLeading, bottom: Spacing.small, right: Self.contentLeading)
        orphanedTaskArea.isHidden = true
        let sections: [NSView] = [departmentList].compactMap { $0 } + [headerRow, scrollView, orphanedTaskArea]
        let root = NSStackView(views: sections)
        root.orientation = .vertical
        root.alignment = .width
        root.spacing = 0
        // 垂直 NSStackView 的 .width 只讓子 View 彼此等寬，不保證撐滿；明確讓每一段與 Sidebar 同寬，
        // 否則較窄的一段會縮成內容寬度並被推到右側。
        for section in root.arrangedSubviews {
            section.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        // 多出的高度交給 Workspace 清單，其他段維持內容高度。
        scrollView.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        if departmentList != nil {
            let workspaceRoom = scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: tableView.rowHeight * 3)
            workspaceRoom.priority = .windowSizeStayPut - 5
            workspaceRoom.isActive = true
        }
        root.translatesAutoresizingMaskIntoConstraints = false

        // Sidebar 是全高的，會延伸到工具列與紅綠燈底下，上緣貼齊 safe area 避開它們。
        let container = ChromePanelView()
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
        // sessionStatuses(ofWorkspace:) 每次都會讀程序 argv，一輪只算一次，狀態欄位和計數共用這一份。
        // workspaces.json 被手動編輯或合併出重複的 WorkspaceID 時取第一筆，不能在啟動時當掉。
        let sessionStatuses = Dictionary(
            manager.workspaces.map { ($0.id, manager.sessionStatuses(ofWorkspace: $0.id)) },
            uniquingKeysWith: { first, _ in first })
        let statuses = sessionStatuses.mapValues { SessionStatus.summary(of: $0) }
        entries = makeEntries(statuses: statuses)
        // 留白只看列的排列；排列沒變時 `rows` 也相等、表格不重載，舊的列高與列框仍然正確。
        rowGaps = SidebarLayout.gaps(for: entries)
        // 重載之前就算好，重載時建立的列框才拿到這一輪的卡片。
        cardSegments = SidebarLayout.cardSegments(for: entries, selected: manager.selectedWorkspace?.id)
        let newRows = makeRows(entries: entries, sessionStatuses: sessionStatuses)
        let isReloading = newRows != rows
        if isReloading {
            rows = newRows
            // 列變動時表格留著舊的選取列號，可能發出選取事件；這不是使用者切換 Workspace。
            isApplyingSelection = true
            tableView.reloadData()
            isApplyingSelection = false
        }
        applySelection()
        reloadOrphanedTasks()
    }

    private func makeEntries(statuses: [WorkspaceID: SessionStatus?]) -> [SidebarEntry] {
        SidebarLayout.entries(
            workspaces: manager.workspaces, projects: manager.document.projects,
            collapsed: manager.document.collapsedProjectIDs ?? [],
            status: { statuses[$0] ?? nil }, sshEntries: { manager.sshEntries(in: $0) })
    }

    private func makeRows(entries: [SidebarEntry], sessionStatuses: [WorkspaceID: [SessionStatus]]) -> [Row] {
        entries.compactMap { entry in
            switch entry {
            case .group(let group):
                let memberStatuses = group.isCollapsed ? group.members.flatMap { sessionStatuses[$0] ?? [] } : []
                return .group(group, tally: StatusTally(memberStatuses))
            case .workspace(let id, let group, let shortcut):
                guard let workspace = manager.workspace(id) else { return nil }
                let statuses = sessionStatuses[id] ?? []
                return .workspace(WorkspaceRow(
                    id: id,
                    name: workspace.name,
                    status: SessionStatus.summary(of: statuses),
                    tally: StatusTally(statuses),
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
        case .group(let group, _):
            manager.setGroupCollapsed(group.projectID, !manager.isGroupCollapsed(group.projectID))
        case .ssh(let ssh):
            onOpenSSH?(ssh.entry.id, ssh.workspaceID, .jumpOrOpen)
        case .workspace:
            break
        }
    }

    /// `clickedRow` 是按下時的列號，放開時列可能已經變動：狀態重載可能讓 SSH 列出現或消失、群組展開或收合，
    /// 舊列號就指到別列（例如下面的群組列）。所以要核對還是不是按下的那一列。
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

    // MARK: - Projects／Worktrees 選單（⇧⌘O／⌥⌘O）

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
    var hasWorkspaceListFocus: Bool { view.window?.firstResponder === tableView }
    var isTrackingCoveredWorkspaceClick: Bool { tableView.isTrackingCoveredWorkspaceClick }

    static func styleSectionAddButton(_ button: NSButton, hint: String) {
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.toolTip = hint
        button.contentTintColor = .secondaryLabelColor
    }

    static func makeSectionHeader(_ title: String, addButton: NSButton, actions: [NSButton] = []) -> NSStackView {
        let heading = Typography.sectionHeaderMono(title)
        let row = NSStackView(views: [heading, NSView()] + actions + [addButton])
        if !actions.isEmpty {
            row.spacing = Spacing.tight
            heading.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: contentLeading, bottom: 0, right: Spacing.small)
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return row
    }

    func focusWorkspaceList() {
        view.window?.makeFirstResponder(tableView)
    }

    /// 選單列的「從 Project 開啟」（⇧⌘O）；在視窗中央彈出，Sidebar 收起時也一樣。
    func presentProjectsMenu() {
        presentAtWindowCenter(makeProjectsMenu())
    }

    /// 選單列的「從 Worktree 開啟」（⌥⌘O）。`git worktree list` 會啟動子程序，在背景執行完再於視窗中央顯示選單。
    func presentWorktreesMenu() {
        guard let id = manager.selectedWorkspace?.id, let directory = manager.currentDirectory(in: id) else {
            presentAtWindowCenter(makeWorktreesMenu([]))
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let worktrees = GitWorktree.list(at: directory)
            await MainActor.run {
                RunLoop.afterCurrentEvent {
                    guard let self else { return }
                    self.presentAtWindowCenter(self.makeWorktreesMenu(worktrees))
                }
            }
        }
    }

    /// 彈出選單；測試換成記錄用，不真的開選單。
    var popUpMenu: (NSMenu, NSPoint, NSView) -> Void = { menu, location, view in
        menu.popUp(positioning: nil, at: location, in: view)
    }

    private func presentAtWindowCenter(_ menu: NSMenu) {
        guard let contentView = view.window?.contentView else { return }
        let center = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        popUpMenu(menu, center, contentView)
    }

    /// SSH 選單：Sidebar 顯示時貼在選取卡片下方；收起（例如 Focus Mode）或卡片不在畫面上時在視窗中央。
    func presentSSHMenu(_ menu: NSMenu) {
        if let anchor = sshMenuAnchor {
            popUpMenu(menu, anchor, tableView)
        } else {
            presentAtWindowCenter(menu)
        }
    }

    /// SSH 選單貼的位置（表格座標）：選取卡片最下面一列的卡片下緣（扣掉下方留白）。選取的 Workspace 有 SSH 列時是
    /// 最後一條 SSH 列，選單才不會蓋住它自己的 SSH 列；選取被收進收合的群組時是群組列（表格這時沒有選取列）。
    /// nil 表示改在視窗中央；那一列被捲出畫面時貼過去看不到，也改在中央。
    var sshMenuAnchor: NSPoint? {
        guard let row = cardSegments.lastIndex(where: { $0 != nil }), row < tableView.numberOfRows,
              tableView.window != nil, !tableView.isHiddenOrHasHiddenAncestor
        else { return nil }
        let rowRect = tableView.rect(ofRow: row)
        guard tableView.visibleRect.contains(rowRect) else { return nil }
        return NSPoint(x: rowRect.minX, y: rowRect.maxY - gaps(atRow: row).bottomHeight)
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
    ///    （1、2 由 `attentionLine(in:)` 組好，多窗格時前面帶窗格名稱）
    /// 3. 任務 Workspace：「任務 · <狀態>」，agent 閒置時加「 · {agent} 閒置」，有未貼的意見時加「 · 意見 N」
    /// 4. branch
    /// 5. 目錄
    private func detail(for workspace: WorkspaceModel) -> Detail {
        let task = tasks?.task(forWorkspace: workspace.id)
        let check = task.flatMap { taskCheckSummary?($0.id) }.flatMap { $0.showsInSidebar ? $0 : nil }
        if let line = manager.attentionLine(in: workspace.id) {
            return .notice(line, check: check)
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

    /// 選取的成員被收起來時表格沒有選取列（群組列不是選取列），卡片畫在群組列上。
    private func applySelection() {
        let selectedID = manager.selectedWorkspace?.id
        let isNewSelection = selectedID != lastSelectedWorkspaceID
        lastSelectedWorkspaceID = selectedID
        refreshCards()
        if let selectedID, let row = rows.firstIndex(where: { $0.id == .workspace(selectedID) }) {
            if tableView.selectedRow != row {
                isApplyingSelection = true
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                isApplyingSelection = false
            }
        } else {
            tableView.deselectAll(nil)
        }
        // 只有選取換了才捲動。重載與列號改變不代表使用者要看選取列（別列的狀態更新、成員轉 WAIT、點群組列展開），
        // 這時捲動會把游標下的群組列捲走。捲到卡片所在的列：跳到收合群組裡的成員時是群組列。
        if isNewSelection, let cardRow = cardSegments.firstIndex(where: { $0 != nil }) {
            tableView.scrollRowToVisible(cardRow)
        }
    }

    /// 卡片、焦點外框與群組列的語音只改看得到的列框與 cell，不重載表格（Sidebar 曾因重載閃爍）。
    private func refreshCards() {
        let isFocused = tableView.hasKeyboardFocus
        if let first = cardSegments.firstIndex(where: { $0 != nil }),
           let last = cardSegments.lastIndex(where: { $0 != nil }) {
            let outlineLimit: CGFloat
            if case .group = rows[first] { outlineLimit = SidebarGroupRowView.cardEndInset }
            else { outlineLimit = 3 }
            tableView.selectedCard = (
                first...last,
                NSEdgeInsets(top: gaps(atRow: first).topHeight + cardEndInset(atRow: first),
                             left: SidebarTableRowView.cardSideInset,
                             bottom: gaps(atRow: last).bottomHeight + cardEndInset(atRow: last),
                             right: SidebarTableRowView.cardSideInset),
                outlineLimit)
        } else {
            tableView.selectedCard = nil
        }
        tableView.enumerateAvailableRowViews { rowView, row in
            guard let rowView = rowView as? SidebarTableRowView else { return }
            rowView.cardSegment = cardSegment(atRow: row)
            rowView.isCardFocused = isFocused
            (rowView.view(atColumn: 0) as? SidebarGroupRowView)?.containsSelectedWorkspace = cardSegment(atRow: row) != nil
        }
    }

    private func cardSegment(atRow row: Int) -> SidebarCardSegment? {
        cardSegments.indices.contains(row) ? cardSegments[row] : nil
    }

    private func gaps(atRow row: Int) -> SidebarRowGaps {
        rowGaps.indices.contains(row) ? rowGaps[row] : SidebarRowGaps()
    }

    /// 選取被收進收合的群組時（表格沒有選取列），↑／↓ 從群組列的位置出發，移到上方或下方最近的可見 Workspace；
    /// 那個方向沒有 Workspace 就不動，免得表格從頭或尾選起。選取看得到時回傳 false，交給表格照常移動。
    private func moveFromHiddenSelection(down: Bool) -> Bool {
        guard tableView.selectedRow < 0, let groupRow = cardSegments.firstIndex(where: { $0 != nil }),
              rows.indices.contains(groupRow), case .group = rows[groupRow]
        else { return false }
        let candidates = down ? Array(groupRow + 1 ..< rows.count) : Array((0 ..< groupRow).reversed())
        if let id = candidates.lazy.compactMap({ self.workspaceID(atRow: $0) }).first {
            manager.selectWorkspace(id)
        }
        return true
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

    private static func showTransferError(_ error: Error, on window: NSWindow) {
        if let block = error as? DepartmentTransferBlock {
            departmentTransferAlert(for: block).beginSheetModal(for: window)
        } else {
            WorkspaceActions.presentError(error, window: window)
        }
    }

    static func departmentTransferAlert(for block: DepartmentTransferBlock) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(block.departmentName) 不能移到「\(block.workspaceName)」"
        switch block.reason {
        case .taskWorkspace:
            alert.informativeText = "這是任務的 Workspace，不能放部門。"
        case .occupied(let name):
            alert.informativeText = "這個 Workspace 已有部門 \(name)。一個 Workspace 只能有一個部門。"
        }
        alert.addButton(withTitle: "好")
        return alert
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
    /// 群組前後的留白算在列高裡，由列框把內容放在留白以外。
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return tableView.rowHeight }
        let gaps = gaps(atRow: row)
        return contentHeight(of: rows[row], in: tableView) + gaps.topHeight + gaps.bottomHeight
    }

    private func contentHeight(of row: Row, in tableView: NSTableView) -> CGFloat {
        switch row {
        case .group:
            Self.groupRowHeight
        case .ssh:
            Self.sshRowHeight
        case .workspace(let workspace):
            Self.needsTwoLines(workspace.detail, tableWidth: tableView.bounds.width)
                ? Self.noticeRowHeight : tableView.rowHeight
        }
    }

    /// 提示一行放得下時用一般列高，放不下才加高換兩行；不然只有一行的提示（「子代理失敗：lint」）下面會空一大塊。
    /// 寬度是估的（source list 左右各內縮約 16pt，再扣列內縮、提示圖示、檢查符號），多扣 8pt 保守一點：
    /// 估錯時寧可多留一行，也不要把兩行的字塞進一行高的列被切掉。
    fileprivate static func needsTwoLines(_ detail: Detail, tableWidth: CGFloat) -> Bool {
        guard case .notice(let text, let check) = detail else { return false }
        let iconWidth: CGFloat = 12
        let checkWidth: CGFloat = check == nil ? 0 : 10 + Spacing.small
        let available = tableWidth - 2 * 16 - 2 * rowContentIndent - iconWidth - Spacing.tight - checkWidth - 8
        let textWidth = (text as NSString).size(withAttributes: [.font: Typography.text]).width
        return textWidth > available
    }

    /// Sidebar 拖寬拖窄時，提示列要重新判斷一行還是兩行。
    override func viewDidLayout() {
        super.viewDidLayout()
        let width = tableView.bounds.width
        guard abs(width - measuredTableWidth) > 0.5 else { return }
        measuredTableWidth = width
        let noticeRows = IndexSet(rows.indices.filter { index in
            if case .workspace(let workspace) = rows[index], case .notice = workspace.detail { true } else { false }
        })
        if !noticeRows.isEmpty { tableView.noteHeightOfRows(withIndexesChanged: noticeRows) }
    }

    fileprivate static let noticeRowHeight: CGFloat = 74
    fileprivate static let groupRowHeight: CGFloat = 32
    fileprivate static let sshRowHeight: CGFloat = 24

    private func cardEndInset(atRow row: Int) -> CGFloat {
        switch rows[row] {
        case .workspace: Spacing.tight
        case .group: SidebarGroupRowView.cardEndInset
        case .ssh: 0
        }
    }

    /// 群組列和 SSH 列不是選取列，但也會畫卡片：SSH 列是選取卡片的中段、下段，群組列在選取的成員被收起來時畫卡片。
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView: SidebarTableRowView
        switch rows.indices.contains(row) ? rows[row] : nil {
        case .workspace?:
            rowView = WorkspaceTableRowView()
        case .group?:
            rowView = SidebarTableRowView()
        case .ssh?, nil:
            rowView = SidebarTableRowView()
        }
        if rows.indices.contains(row) { rowView.cardEndInset = cardEndInset(atRow: row) }
        rowView.gaps = gaps(atRow: row)
        rowView.cardSegment = cardSegment(atRow: row)
        rowView.isCardFocused = self.tableView.hasKeyboardFocus
        return rowView
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        workspaceID(atRow: row) != nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .group(let group, let tally):
            let identifier = NSUserInterfaceItemIdentifier("SidebarGroupRow")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SidebarGroupRowView
                ?? SidebarGroupRowView(identifier: identifier)
            cell.configure(group, tally: tally)
            cell.containsSelectedWorkspace = cardSegment(atRow: row) != nil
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
            cell.configure(current)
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

    /// 群組列拖的是整組（收合的群組沒有成員列，成員只能在展開時於群組內拖，規格 4.1）；
    /// SSH 列跟著所屬的 Workspace，自己不能拖。
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        draggingItem = nil
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .ssh:
            return nil
        case .group(let group, _):
            draggingItem = .group(group.projectID)
        case .workspace(let workspace):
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
            guard let target = transferTarget(proposedRow: row) else { return false }
            do {
                guard try manager.transfer(transfer, to: target.workspaceID) else { return false }
            } catch {
                if let window = view.window { presentTransferError(error, window) }
                return false
            }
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
final class SidebarTableView: NSTableView {
    private let selectionHalo = AccentHaloView()
    private var contrastOverride: Bool?
    var increasesContrast: Bool {
        get { contrastOverride ?? chromeIncreasesContrast }
        set {
            contrastOverride = newValue
            updateSelectionHalo()
        }
    }
    var selectedCard: (rows: ClosedRange<Int>, insets: NSEdgeInsets, outlineLimit: CGFloat)? {
        didSet { updateSelectionHalo() }
    }

    func trackClipView(_ clip: NSClipView) {
        // 只在捲動區邊界裁切；表格本身的高度不一定包含最後一列後方的空白。
        clipsToBounds = false
        addSubview(selectionHalo, positioned: .below, relativeTo: nil)
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipDidScroll),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    override func layout() {
        super.layout()
        updateSelectionHalo()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionHalo()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSelectionHalo()
    }

    @objc private func clipDidScroll() {
        updateSelectionHalo()
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        updateSelectionHalo()
    }

    /// 選取卡片的效果畫在列框下方。一張完整形狀跨過所有 SSH 段，裁切只發生在卡片內的底色與細框。
    private func updateSelectionHalo() {
        guard let selectedCard, selectedCard.rows.upperBound < numberOfRows else {
            selectionHalo.isHidden = true
            return
        }
        let insets = selectedCard.insets
        let rows = rect(ofRow: selectedCard.rows.lowerBound).union(rect(ofRow: selectedCard.rows.upperBound))
        let card = NSRect(x: rows.minX + insets.left, y: rows.minY + insets.top,
                          width: rows.width - insets.left - insets.right,
                          height: rows.height - insets.top - insets.bottom)
        let clip = enclosingScrollView.map { convert($0.contentView.bounds, from: $0.contentView) } ?? visibleRect
        let clearance = max(0, min(card.minY - clip.minY, clip.maxY - card.maxY))
        let style = AccentHaloView.CardStyle.sidebar(visibleClearance: clearance,
                                                    outlineClearance: min(clearance, selectedCard.outlineLimit))
        if subviews.first !== selectionHalo { addSubview(selectionHalo, positioned: .below, relativeTo: nil) }
        selectionHalo.apply(card: card, cornerRadius: SidebarTableRowView.cornerRadius, in: clip, style: style,
                            appearance: effectiveAppearance, increasesContrast: increasesContrast)
    }

    /// 卡片已標示選單目標，再畫系統外框會出現雙框。這是 AppKit 未公開的方法；
    /// 若未來 macOS 不再呼叫它，唯一影響是系統外框會再次出現。
    @objc(drawContextMenuHighlightForRow:)
    private func drawContextMenuHighlight(forRow row: Int) {
        if (0..<numberOfRows).contains(row),
           let view = rowView(atRow: row, makeIfNecessary: false) as? SidebarTableRowView,
           view.isShowingCard { return }

        let selector = #selector(drawContextMenuHighlight(forRow:))
        guard let method = class_getInstanceMethod(NSTableView.self, selector) else { return }
        typealias Draw = @convention(c) (NSTableView, Selector, Int) -> Void
        unsafeBitCast(method_getImplementation(method), to: Draw.self)(self, selector, row)
    }

    var onReturn: (() -> Void)?
    /// ←（false 代表收合）與 →（true 代表展開）；回傳 false 表示沒處理，照表格原本的行為。
    var onHorizontalArrow: ((_ isExpanding: Bool) -> Bool)?
    /// ↑（false）與 ↓（true）；回傳 false 表示沒處理，照表格原本的行為。
    var onVerticalArrow: ((_ isDown: Bool) -> Bool)?
    /// 按下滑鼠時游標下的列與連點次數，在 AppKit 開始追蹤這次點擊之前回報。
    var onMouseDown: ((_ row: Int, _ clickCount: Int) -> WorkspaceID?)?
    var onWorkspaceClick: (() -> (() -> Void)?)?
    private(set) var isTrackingCoveredWorkspaceClick = false
    private var didBeginDrag = false
    private var lastCoveredClick: (workspace: WorkspaceID, finish: () -> Void)?
    /// 鍵盤焦點改變：成為或不再是 first responder、視窗成為或不再是 key window。
    var onFocusChange: (() -> Void)?
    /// `becomeFirstResponder` 執行時視窗還沒把 first responder 換過來，所以自己記。
    private var isFirstResponder = false

    /// 清單有鍵盤焦點，選取卡片的細框加粗。不靠列框的 `isEmphasized`：AppKit 不保證替非選取列設定它，
    /// 卡片的 SSH 段與群組列（選取被收起來時）會和 Workspace 段不一致。
    var hasKeyboardFocus: Bool { isFirstResponder && window?.isKeyWindow == true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFirstResponder = true
            onFocusChange?()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            isFirstResponder = false
            onFocusChange?()
        }
        return resigned
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let newWindow {
                center.addObserver(self, selector: #selector(windowKeyStateDidChange), name: name, object: newWindow)
            }
        }
    }

    @objc private func windowKeyStateDidChange(_ notification: Notification) {
        onFocusChange?()
    }

    /// 群組前後的留白算在列高裡，`row(at:)` 會落在留白所屬的那一列，但留白不屬於任何項目：
    /// 點在留白不交給表格，不切換選取，也不觸發那一列的動作（例如未連線的 SSH 項目開始連線、群組收合）。
    override func mouseDown(with event: NSEvent) {
        let previousClick = lastCoveredClick
        lastCoveredClick = nil
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if row >= 0, let rowView = rowView(atRow: row, makeIfNecessary: false) as? SidebarTableRowView,
           rowView.isInGap(convert(point, to: rowView)) {
            return
        }
        let workspace = onMouseDown?(row, event.clickCount)
        var finish: (() -> Void)?
        if let workspace, event.clickCount <= 2 {
            finish = onWorkspaceClick?()
            if event.clickCount == 2, previousClick?.workspace == workspace {
                finish = finish ?? previousClick?.finish
            }
        }
        isTrackingCoveredWorkspaceClick = finish != nil
        didBeginDrag = false
        super.mouseDown(with: event)
        isTrackingCoveredWorkspaceClick = false
        guard !didBeginDrag, let workspace, let finish else { return }
        if event.clickCount == 1 { lastCoveredClick = (workspace, finish) }
        finish()
    }

    override func beginDraggingSession(
        with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource
    ) -> NSDraggingSession {
        didBeginDrag = true
        return super.beginDraggingSession(with: items, event: event, source: source)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else if event.keyCode == 123 || event.keyCode == 124,
                  onHorizontalArrow?(event.keyCode == 124) == true {
            return
        } else if event.keyCode == 125 || event.keyCode == 126,
                  onVerticalArrow?(event.keyCode == 125) == true {
            return
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Sidebar 的一列，像一行終端機 prompt：
///
///     ● Splex                    ⌘3        ● splex · agent       ⌘1
///       ⎇ main                     3         💬 Claude 需要你的許可才能執行
///                                              git push
///
/// 狀態欄位固定寬度，名稱與第二行從同一條線開始，視線可以由上往下掃過所有狀態。
/// 同時有好幾個終端機在等或在跑時，⌘ 編號前面多一組計數（例如黃「● 2」綠「● 1」，見 `StatusTally`）。
/// 需要注意時第二行改為通知內容，從狀態欄位的左緣開始、用滿整列寬度、最多兩行，不顯示數量。
/// 狀態欄位的符號對齊 Sidebar 的內容起點。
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
    /// 第一行 ⌘ 編號前面的狀態計數；狀態欄位只看得到最優先的一個，同時有在跑和在等時由它補上。
    private let tallyView = StatusTallyView()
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

        let firstLine = NSStackView(views: [badge, nameLabel, NSView(), tallyView, shortcutLabel])
        firstLine.spacing = Spacing.tight
        firstLine.setCustomSpacing(Spacing.small, after: nameLabel)
        // 計數和 ⌘ 編號是兩件事，多留一點距離，免得把編號看成另一個數量。
        firstLine.setCustomSpacing(Spacing.small, after: tallyView)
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
        if let firstLine { tallyView.fit(alongside: nameLabel, in: firstLine) }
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

    fileprivate func configure(_ row: WorkspaceSidebarViewController.WorkspaceRow) {
        badge.status = row.status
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
        tallyView.show(row.tally)
        applyFonts()
        applyColors()

        let tally = row.tally.spokenText.map { "，\($0)" } ?? ""
        let status = (row.status.map { "，\($0.spokenName)" } ?? "，沒有終端機") + tally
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
