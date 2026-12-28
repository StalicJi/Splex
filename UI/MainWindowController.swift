import AppKit

/// Splex 主視窗：左側 Workspace Sidebar、中央 Workspace 內容、右側 Inspector（預設收起）。
///
/// 標題列：左側是 Sidebar 切換，內容欄起點是 App 圖示與名稱，右側是「我的單」（有啟用的來源時）、Git 歷史、
/// 需要注意清單與 Inspector 切換；
/// 分割指令在選單列與窗格標題列。
/// Focus Mode 收起 Sidebar、Inspector 與內容區的標頭和狀態列，只留終端機；結束時還原原本的狀態。
///
/// 所有選單指令都在這裡處理（視窗 delegate 位於 responder chain 上），並轉給 `WorkspaceManager`
/// 或需要確認的 `WorkspaceActions`。UI 只依賴 `TerminalSession` 協定，不接觸終端機引擎。
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, NSToolbarDelegate, NSMenuDelegate,
    GitLabActions {
    static let brandToolbarItem = NSToolbarItem.Identifier("Splex.brand")
    static let tabsToolbarItem = NSToolbarItem.Identifier("Splex.tabs")
    static let usageToolbarItem = NSToolbarItem.Identifier("Splex.usage")
    /// 視窗很窄時 Tab 列至少保留的寬度，再窄就捲動。
    private static let minimumTabStripWidth: CGFloat = 160
    /// 自己建立的 Sidebar 切換鈕：系統的 `.toggleSidebar` 加入工具列後會被改回有背景，沒辦法只顯示 icon。
    static let sidebarToolbarItem = NSToolbarItem.Identifier("Splex.toggleSidebar")
    private static let inspectorToolbarItem = NSToolbarItem.Identifier("Splex.inspector")
    static let gitHistoryToolbarItem = NSToolbarItem.Identifier("Splex.gitHistory")
    static let notificationsToolbarItem = NSToolbarItem.Identifier("Splex.notifications")
    static let gitLabToolbarItem = NSToolbarItem.Identifier("Splex.gitLab")
    /// 右側四顆（我的單、Git 歷史、需要注意、Inspector）包成一組：系統替每個工具列項目至少留 36pt，
    /// 放在同一組裡才排得到中心相距 28pt（使用者 2026-11-22 決定收緊）。四顆仍各自是 `CompactToolbarItem`。
    static let trailingButtonsToolbarItem = NSToolbarItem.Identifier("Splex.trailingButtons")
    private static let trailingButtonIdentifiers = [
        gitLabToolbarItem, gitHistoryToolbarItem, notificationsToolbarItem, inspectorToolbarItem,
    ]

    private let manager: WorkspaceManager
    private var selectedDepartmentID: DepartmentID?
    private var selectedDepartmentConversationID: DepartmentConversationID?
    private var workspaceBeforeDepartmentCover: WorkspaceID?
    /// 任務流程（新任務、審閱、合併）；同一個 Workspace 清單的任務紀錄。
    let tasks: TaskManager
    private let sidebar: WorkspaceSidebarViewController
    private let content: WorkspaceContentViewController
    /// 審閱中任務的意見（只在記憶體）；放在畫面外面，切換 Workspace 再回來不會不見。
    private let reviewComments: ReviewCommentBook
    /// 把意見貼進任務自己的 agent 窗格；貼上前即時重讀 agent 狀態。
    private let feedbackDelivery: ReviewFeedbackDelivery
    /// 正在貼意見的任務（含等使用者確認狀態未知的期間）；這段時間再按「貼到 {agent}」不處理。
    private var tasksPastingFeedback: Set<TaskID> = []
    /// 「複製意見」寫入的剪貼簿；測試換成獨立的，不碰使用者的剪貼簿。
    var feedbackPasteboard: NSPasteboard = .general
    private let inspector: InspectorViewController
    /// 讀取 Claude Code 自己的狀態與對話紀錄：窗格標題列的計數，以及在等你、子代理失敗、回答完成的提示。
    private let agentMonitor: AgentMonitor
    var departmentChannel: DepartmentChannel? { agentMonitor.departmentChannel }

    func departmentPaneStatus(of department: Department) -> AgentPaneStatus {
        agentMonitor.paneStatus(of: department)
    }

    func stopAgentMonitor() { agentMonitor.stop() }
    /// 任務的專案檢查：agent 回答完成時自動執行，合併與 App 結束時停止。
    let taskChecks: TaskCheckCoordinator
    private let sidebarItem: NSSplitViewItem
    private let inspectorItem: NSSplitViewItem
    /// 進入 Focus Mode 前 Sidebar 與 Inspector 是否收起；nil 表示不在 Focus Mode。
    private var stateBeforeFocusMode: (sidebarCollapsed: Bool, inspectorCollapsed: Bool)?
    /// 視窗太窄時自動收起的 Inspector；變寬時再打開。使用者自己收起的不算。
    private var isInspectorAutoHidden = false
    /// Sidebar 收起或展開時，把品牌項目從工具列拿掉或放回。
    private var sidebarCollapseObservation: NSKeyValueObservation?
    private var expandedSidebarWidth = MainWindowController.defaultSidebarWidth
    private var usageFocusBeforeSidebarExpansion: (button: NSView, transition: UUID)?
    /// 上次更新 Dock 時的需要注意數量，用來判斷是否有新的提示。
    private var lastAttentionCount = 0
    /// Git 歷史的工具列項目；開啟中時 icon 換成強調色（沒有背景可以表示按下狀態）。
    private var gitHistoryItem: NSToolbarItem?
    /// 有需要注意的項目時換成強調色，按下去打開跨 Workspace 清單。
    private var notificationsItem: NSToolbarItem?
    /// 兩個來源的狀態；只在設定變更時重設或清掉資料，選單啟用條件問 `content.gitLab`（spec 5.5）。
    private let gitLabBoard: GitLabBoard
    private let gitHubBoard: GitLabBoard
    /// 「我的單」的工具列項目；有啟用的來源才在工具列上，開啟中時 icon 換成強調色。
    private(set) var gitLabItem: NSToolbarItem?
    private var trailingButtons: NSToolbarItemGroup?
    /// 上次處理過的 GitLab 網址、GitLab 與 GitHub 是否啟用；通知是全域的，值真的變了才處理。
    private var handledGitLabURL: URL?
    private var handledGitLabEnabled: Bool
    private var handledGitHubEnabled: Bool
    /// 每 5 分鐘在背景更新兩個來源，清單關著也更新，按鈕的未讀總數才會動。
    private let issueRefresher: IssueAutoRefresher
    private var inspectorIssueLocation: IssueLocation?
    private var inspectorScopeRequest: Task<Void, Never>?
    /// 上一輪審閱中的任務；用來判斷「選取中的任務剛進入審閱」，切到本來就在審閱的 Workspace 不算。
    private var reviewingTaskIDs: Set<TaskID> = []
    private(set) lazy var attentionMenu = AttentionMenu(
        manager: manager, inbox: { [weak self] in self?.makeAttentionInbox() ?? AttentionInbox() })
    private let issueUnreadMenu = IssueUnreadMenu()
    private let usageSource: AgentUsageSource
    private let usageView: AgentUsageStatusView
    private var usageLayoutPending = false
    private let gitHubPreferences: GitHubPreferences
    private let gitHubTokenReader: any GitLabTokenReading
    private lazy var settingsWindowController = SettingsWindowController(
        usageSource: usageSource,
        gitHubPreferences: gitHubPreferences, gitHubTokenReader: gitHubTokenReader)
    private lazy var statusLegendWindowController = StatusLegendWindowController()
    private var workspaceNumberShortcut: NumberKeyShortcut?
    private var tabNumberShortcut: NumberKeyShortcut?
    private var quickJumpPanel: QuickJumpPanel?

    /// `terminalTheme`：終端機主題的顏色；窗格區域跟著背景色，狀態欄位跟著 ANSI 色盤。
    /// `makeGitRepository`：Git 歷史檢視讀取 repo 的方式，測試時換成假的實作。
    /// `agentSources`：讀 Claude Code、Codex 用量與狀態的來源，測試時指向暫存的家目錄。
    /// `usageRefreshInterval`：主視窗的用量重讀間隔，測試可縮短。
    /// `usagePrompt`：膠囊與選單共用的 Claude 用量確認視窗，測試可注入回應。
    /// `inspectProcess`：取 Codex 程序的啟動時間與目錄，測試時換成假的。
    /// `tasks`：任務紀錄；省略時用不存檔的空白紀錄（測試與沒有任務的情境）。
    /// `reviewComments`：審閱意見；測試時傳入以便預先放好意見。
    /// `git`、`makeCheckRunner`：任務檢查讀 worktree 指紋與執行檢查的方式，測試時換成假的。
    /// `logRoot`：檢查 log 的根目錄；測試傳暫存資料夾，任務變動時才不會刪到使用者 Debug 版的 log。
    /// `gitLab`：GitLab 清單的狀態；省略時讀使用者的設定與 Keychain，測試傳入假環境。
    /// `gitHub`：GitHub 清單的狀態；省略時讀使用者的勾選並用 gh 取得登入，測試傳入假環境。
    /// `gitHubPreferences`、`gitHubTokenReader`：設定視窗的 GitHub 組；測試傳入隔離的設定與假 token reader。
    /// `issueRefresher`：「我的單」的背景更新；省略時用 5 分鐘間隔與 5 秒首次延遲（只更新兩個 board）。
    /// `scopeResolver`：「我的單」的範圍判斷；省略時用 git 與 `ssh -G`，測試傳入假探測器。
    /// `issueListDefaults`：「我的單」清單自己的偏好（已關閉收合）；測試傳入隔離的 UserDefaults。
    init(
        manager: WorkspaceManager, agentSources: AgentSources,
        tasks: TaskManager? = nil, terminalTheme: TerminalTheme = TerminalTheme(),
        makeGitRepository: @escaping (String) -> GitRepository = { GitCLIRepository(directory: $0) },
        inspectProcess: @escaping (Int32) -> AgentProcess? = { AgentProcess.inspect(pid: $0) },
        reviewComments: ReviewCommentBook = ReviewCommentBook(),
        git: TaskGit = TaskGitCLI(),
        makeCheckRunner: @escaping () -> TaskCheckRunning = { TaskCheckRunner() },
        logRoot: URL = MainWindowController.checkLogRoot,
        gitLab: GitLabBoard? = nil,
        gitHub: GitLabBoard? = nil,
        scopeResolver: IssueScopeResolver? = nil,
        gitHubPreferences: GitHubPreferences = GitHubPreferences(),
        gitHubTokenReader: any GitLabTokenReading = GitHubTokenReader(),
        issueListDefaults: UserDefaults = .standard,
        readingZoom: ReadingZoom = ReadingZoom(),
        issueRefresher: IssueAutoRefresher? = nil,
        increasesContrast: Bool? = nil,
        usageRefreshInterval: TimeInterval = 30,
        usagePrompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = {
            ClaudeUsageConnectionPrompt.run(connection: $0)
        }
    ) {
        self.manager = manager
        usageSource = agentSources.usage
        usageView = AgentUsageStatusView(
            usageSource: agentSources.usage, refreshInterval: usageRefreshInterval, prompt: usagePrompt)
        self.gitHubPreferences = gitHubPreferences
        self.gitHubTokenReader = gitHubTokenReader
        gitLabBoard = gitLab ?? GitLabBoard(environment: .liveGitLab)
        gitHubBoard = gitHub ?? GitLabBoard(environment: .liveGitHub)
        handledGitLabURL = gitLabBoard.webBaseURL
        handledGitLabEnabled = gitLabBoard.isEnabled
        handledGitHubEnabled = gitHubBoard.isEnabled
        self.issueRefresher = issueRefresher ?? IssueAutoRefresher(boards: [gitLabBoard, gitHubBoard])
        self.tasks = tasks ?? TaskManager(workspaces: manager, git: TaskGitCLI(), document: TaskDocument(), save: { _ in })
        self.reviewComments = reviewComments
        agentMonitor = AgentMonitor(
            manager: manager, activitySource: agentSources.activity, inspectProcess: inspectProcess)
        taskChecks = TaskCheckCoordinator(
            tasks: self.tasks, workspaces: manager, git: git, logRoot: logRoot, makeRunner: makeCheckRunner,
            agentPaneStatus: { [agentMonitor] in agentMonitor.paneStatus(of: $0) },
            tabAgentPaneStatus: { [agentMonitor] in agentMonitor.paneStatus(ofTabAgent: $0) })
        feedbackDelivery = ReviewFeedbackDelivery(workspaces: manager) { [agentMonitor] in
            await agentMonitor.refreshedActivity(for: $0)
        }
        AppearanceMode.current.apply()
        StatusBadge.palette = terminalTheme.palette
        sidebar = WorkspaceSidebarViewController(manager: manager)
        content = WorkspaceContentViewController(
            manager: manager, terminalBackground: terminalTheme.background,
            makeGitRepository: makeGitRepository,
            reviewComments: reviewComments, gitLab: gitLabBoard, gitHub: gitHubBoard,
            scopeResolver: scopeResolver ?? IssueScopeResolver(probe: IssueLocationProbe()),
            issueListDefaults: issueListDefaults, readingZoom: readingZoom)
        inspector = InspectorViewController(manager: manager, agentActivity: { [agentMonitor] in agentMonitor.activity(for: $0) })

        let splitViewController = NSSplitViewController()
        let splitView = ChromeSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitViewController.splitView = splitView
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        // 狀態欄位固定佔 52pt，再窄名稱與 branch 就放不下。
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 360
        // 預設比最窄多 20pt：220pt 時成員名稱（例如「app 重構登入流程」）常被截掉中間。拖窄仍可到 220pt。
        sidebar.view.setFrameSize(NSSize(width: Self.defaultSidebarWidth, height: sidebar.view.frame.height))
        // 比 Inspector（defaultLow + 10）高：一樣高時打開 Inspector 會把 Sidebar 擠回最窄，空間應該從終端機區拿。
        sidebarItem.holdingPriority = .defaultLow + 20
        // 系統的 inspector 項目需要 macOS 14，這裡用一般可收合的項目，預設收起。
        inspectorItem = NSSplitViewItem(viewController: inspector)
        inspectorItem.canCollapse = true
        inspectorItem.minimumThickness = 200
        inspectorItem.maximumThickness = InspectorViewController.preferredWidth
        inspectorItem.holdingPriority = .defaultLow + 10
        inspectorItem.isCollapsed = true
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(NSSplitViewItem(viewController: content))
        splitViewController.addSplitViewItem(inspectorItem)

        let window = ChromeWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
            // 內容延伸到透明標題列底下，分割區與側欄才能一起鋪上標題列底色。
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.contrastOverride = increasesContrast
        window.title = "Splex"
        // 標題列顯示 Sidebar 上方的 Splex 名稱與 Tab，系統標題文字隱藏；
        // window.title 仍是目前的 Workspace，給「視窗」選單與 Mission Control 使用。
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 640, height: 360)
        window.isReleasedWhenClosed = false
        // Splex 的 Tab 由 Workspace 管理，停用系統自動分頁。
        window.tabbingMode = .disallowed
        // 精簡標題列：工具列只有幾個按鈕，用矮一點的標題列把高度留給終端機。
        window.toolbarStyle = .unifiedCompact
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Chrome.titlebar
        window.contentViewController = splitViewController
        // 設定 contentViewController 會把視窗縮成內容的最小尺寸，需重新指定預設大小；
        // 之後若有使用者調整過的大小，setFrameAutosaveName 會還原它。
        window.setContentSize(NSSize(width: 1180, height: 720))
        window.center()
        window.setFrameAutosaveName("SplexMainWindow")
        super.init(window: window)

        window.delegate = self
        window.onWillNarrow = { [weak self] change in self?.updateUsageLayout(widthChange: change) }
        attachSSHSubmenu()
        let toolbar = NSToolbar(identifier: "SplexMainToolbar.\(UUID())")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        content.onTitlebarLayout = { [weak self] in self?.scheduleUsageLayout() }
        usageView.onSegmentPresenceChange = { [weak self] in self?.updateUsageItemPresence() }
        updateUsageItemPresence()
        usageView.startPolling()
        sidebarCollapseObservation = sidebarItem.observe(\.isCollapsed, options: [.prior]) { [weak self] _, change in
            MainActor.assumeIsolated {
                if change.isPrior {
                    self?.prepareUsageForSidebarToggle()
                } else if let self {
                    self.sidebar.departmentList?.setCollapsed(self.sidebarItem.isCollapsed)
                    self.updateBrandVisibility()
                }
            }
        }
        sidebar.onActivateTerminal = { [weak content] in
            guard let content else { return }
            if content.isShowingDepartments {
                content.setDepartmentHistoryVisible(false)
            } else {
                content.focusActiveTerminal(force: true)
            }
        }
        sidebar.onOpenSSH = { [weak self] entryID, workspaceID, mode in self?.openSSH(entryID, in: workspaceID, mode: mode) }
        content.onGitHistoryVisibilityChange = { [weak self] in self?.updateGitHistoryButton() }
        content.onGitLabVisibilityChange = { [weak self] in self?.updateGitLabButton() }
        updateGitLabItemPresence()
        NotificationCenter.default.addObserver(
            self, selector: #selector(issueUnreadDidChange(_:)), name: GitLabBoard.unreadDidChange, object: gitLabBoard)
        NotificationCenter.default.addObserver(
            self, selector: #selector(issueUnreadDidChange(_:)), name: GitLabBoard.unreadDidChange, object: gitHubBoard)
        self.issueRefresher.start()
        for name in [GitLabPreferences.didChange, GitHubPreferences.didChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(issueSourcesDidChange(_:)), name: name, object: nil)
        }
        attentionMenu.onSelect = { [weak self] in self?.reveal($0) }
        attentionMenu.onSelectTask = { [weak self] in self?.revealAttentionTask($0) }
        issueUnreadMenu.onToggleList = { [weak self] in self?.toggleGitLab(nil) }
        issueUnreadMenu.onSelect = { [weak self] in self?.openIssueProject($0) }
        issueUnreadMenu.onMarkAllSeen = { [weak self] in self?.markAllIssuesSeen(nil) }
        inspector.onRevealSession = { [weak self] in self?.reveal($0) }
        inspector.onRevealChecks = { [weak self] in self?.revealInspectorChecks($0) }
        inspector.onRevealDraft = { [weak self] target in
            Task { [weak self] in await self?.revealInspectorDraft(target) }
        }
        inspector.failedCheck = { [weak self] workspaceID in self?.inspectorFailedCheck(in: workspaceID) }
        inspector.readyDrafts = { [weak self] workspace in self?.inspectorDrafts(in: workspace) ?? [] }
        for board in [gitLabBoard, gitHubBoard] {
            board.onReadyDraftsChange = { [weak inspector] in inspector?.reload() }
        }
        manager.onChange = { [weak self] change in self?.handle(change) }
        manager.isTerminalCovered = { [weak content] in content?.isTerminalCovered ?? false }
        connectDepartmentViews()
        content.tasks = self.tasks
        let review = content.review
        review.checks = taskChecks
        review.checkStatus = { [weak self, taskChecks] in self?.checkStatusProvider($0) ?? taskChecks.status(of: $0) }
        review.pendingFeedbackCount = { [weak self] in self?.pendingFeedbackCount(for: $0) ?? 0 }
        review.onEditChecks = { [weak self] in self?.editTaskChecks(nil) }
        sidebar.tasks = self.tasks
        content.onTaskAction = { [weak self] id, action in self?.handleTaskAction(action, for: id) }
        sidebar.onTaskAction = { [weak self] id, action in self?.handleTaskAction(action, for: id) }
        sidebar.unpastedComments = { [reviewComments] in reviewComments.comments(for: $0).count }
        reviewingTaskIDs = currentReviewingTaskIDs()
        self.tasks.onChange = { [weak self] in
            guard let self else { return }
            // 離開審閱（繼續修改、Esc、開 Git 歷史）意見都保留，回到審閱再貼；
            // 任務紀錄消失（丟棄或合併完成）才丟掉它的意見。
            reviewComments.keepOnly(Set(self.tasks.tasks.map(\.id)))
            closeOverlaysIfSelectedTaskEnteredReview()
            taskChecks.tasksDidChange()
            reloadAll()
        }
        taskChecks.onChange = { [weak self] in self?.reloadAll() }
        // 合併、丟棄、重試清理放開 worktree 之前，先停掉這個任務的檢查並等它結束（spec 5.3）。
        self.tasks.onWillReleaseWorktree = { [weak taskChecks] id in await taskChecks?.stopAndWait(id) }
        agentMonitor.onAgentAnswered = { [taskChecks] in taskChecks.agentAnswered(session: $0, agent: $1, workspace: $2) }
        agentMonitor.onAgentWorking = { [taskChecks] in taskChecks.agentStartedTurn(session: $0, agent: $1, workspace: $2) }
        content.onShowInspector = { [weak self] in self?.showInspector() }
        content.agentBadge = { [agentMonitor] in agentMonitor.badge(for: $0) }
        let taskAgentPaneStatus: (TaskModel) -> AgentPaneStatus = { [weak self] in self?.agentPaneStatus(of: $0) ?? .none }
        sidebar.taskAgentPaneStatus = taskAgentPaneStatus
        content.taskAgentPaneStatus = taskAgentPaneStatus
        content.taskWorktreeTabAgents = { [weak self] in self?.worktreeTabAgents(of: $0) ?? .none }
        // Sidebar 不帶經過時間，檢查執行中時才不會每次輪詢都重載清單。
        sidebar.taskCheckSummary = { [weak self] in self?.checkSummary(of: $0, includesElapsed: false) }
        content.taskCheckSummary = { [weak self] in self?.checkSummary(of: $0) }
        agentMonitor.onBadgesChange = { [weak self] in self?.content.reload() }
        // agent 在忙與閒置之間切換不會改變提示或標題列的計數，Sidebar 每一輪都要重算「agent 閒置」；
        // 內容沒變時 Sidebar 不會重載清單。
        agentMonitor.onRefresh = { [weak self] in
            self?.inspector.refreshAgents()
            self?.sidebar.reload()
            self?.content.refreshTaskBar()
            self?.reloadDepartments()
            self?.updateNotificationsButton()
        }
        agentMonitor.start()
        workspaceNumberShortcut = NumberKeyShortcut(window: window, modifier: .command) { [weak self] number in
            self?.selectWorkspace(number: number)
        }
        tabNumberShortcut = NumberKeyShortcut(window: window, modifier: .control) { [weak self] number in
            self?.selectTab(number: number)
        }
        reloadAll()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MainWindowController 不支援從 Interface Builder 建立")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if window != nil { usageView.startPolling() }
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 資料變更

    private func handle(_ change: WorkspaceChange) {
        let closesDepartmentCover = content.isShowingDepartments
            && workspaceBeforeDepartmentCover != manager.selectedWorkspace?.id
        reloadDepartments()
        switch change {
        case .list:
            reloadAll()
        case .content(let id):
            sidebar.reload()
            if id == manager.selectedWorkspace?.id {
                content.reload()
                inspector.reload()
                updateWindowTitle()
            }
        case .attention:
            sidebar.reload()
            content.reloadAttentionMarks()
            inspector.reload()
            updateDockAttention()
        }
        if closesDepartmentCover {
            if sidebar.isTrackingCoveredWorkspaceClick {
                // 滑鼠選取可能接著開始拖曳，等表格確認點擊才移開往來紀錄。
                workspaceBeforeDepartmentCover = manager.selectedWorkspace?.id
            } else {
                content.setDepartmentHistoryVisible(false, restoreFocus: !sidebar.hasWorkspaceListFocus)
            }
        }
    }

    /// Dock 圖示顯示需要注意的數量；Splex 在背景且有新的提示時跳動一次。
    /// 同一個終端機重複響鈴不會增加數量，也就不會一直跳動。
    private func updateDockAttention() {
        let count = manager.attentionCount
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        if count > lastAttentionCount && !NSApp.isActive {
            NSApp.requestUserAttention(.informationalRequest)
        }
        lastAttentionCount = count
        updateNotificationsButton()
    }

    /// 彈出需要注意清單；測試換成記錄用，不真的開選單。參數是選單、位置、位置所屬的 View（nil 代表螢幕座標）。
    var presentAttentionMenu: @MainActor (NSMenu, NSPoint, NSView?) -> Void = { menu, location, view in
        // 等這次點擊處理完才彈出，原因見 `PaneHeaderView.presentMoreMenu` 的呼叫處。
        RunLoop.afterCurrentEvent { menu.popUp(positioning: nil, at: location, in: view) }
    }

    /// 工具列的「需要注意」：點擊時在滑鼠位置彈出；從選單（⌥⌘U）叫出時，工具列項目不一定看得到，
    /// 改貼在內容區右上角，固定、不會跑到游標附近。
    @objc func showAttentionMenu(_ sender: Any?) {
        let menu = attentionMenu.menu
        if sender is NSToolbarItem {
            presentAttentionMenu(menu, NSEvent.mouseLocation, nil)
            return
        }
        guard let window, let contentView = window.contentView else { return }
        // 先填好內容才量得到寬度。
        attentionMenu.menuNeedsUpdate(menu)
        let layoutRect = window.contentLayoutRect
        let point = NSPoint(
            x: layoutRect.maxX - menu.size.width - Spacing.gutter,
            y: layoutRect.maxY - Spacing.small)
        presentAttentionMenu(menu, point, contentView)
    }

    private func updateNotificationsButton() {
        guard let notificationsItem else { return }
        let newCount = manager.attentionCount
        let stillWaitingCount = manager.stillWaitingSessions.count
        let inbox = makeAttentionInbox()
        let highlighted = newCount > 0 || stillWaitingCount > 0 || !inbox.isEmpty
        var counts = ["新的 \(newCount)", "仍在等你 \(stillWaitingCount)"]
        if !inbox.tasks.isEmpty { counts.append("任務 \(inbox.tasks.count)") }
        if !inbox.unreadablePanes.isEmpty { counts.append("讀不到狀態 \(inbox.unreadablePanes.count)") }
        let description = highlighted ? "需要注意（\(counts.joined(separator: "、"))）" : "需要注意"
        guard notificationsItem.toolTip != description else { return }
        notificationsItem.image = Self.toolbarImage(
            symbol: newCount > 0 || !inbox.isEmpty ? "bell.badge" : "bell",
            description: description, isHighlighted: highlighted)
        notificationsItem.toolTip = description
    }

    private func makeAttentionInbox() -> AttentionInbox {
        let workspaces = manager.workspaces
        let workspaceIDs = Set(workspaces.map(\.id))
        let taskInputs = tasks.tasks.compactMap { task -> AttentionInbox.TaskInput? in
            guard workspaceIDs.contains(task.workspaceID), task.state == .working || task.state == .reviewing else {
                return nil
            }
            let status = agentPaneStatus(of: task)
            return AttentionInbox.TaskInput(
                task: task, check: checkStatusProvider(task.id), agentStatus: status,
                hasOpenWorktreeTabAgents: worktreeTabAgents(of: task) != .none)
        }
        let paneInputs = workspaces.flatMap { workspace in
            workspace.tabs.flatMap { tab in
                tab.layout.paneIDs.compactMap { paneID -> AttentionInbox.PaneInput? in
                    guard let sessionID = tab.paneSessions[paneID], let agent = manager.liveSession(sessionID)?.codingAgent,
                          AgentMonitor.monitoredAgents.contains(agent) else { return nil }
                    let pane = AgentPane(pane: paneID, sessionID: sessionID)
                    let status = attentionStatus(of: pane, agent: agent, in: workspace)
                    return AttentionInbox.PaneInput(workspaceID: workspace.id, sessionID: sessionID, agent: agent, status: status)
                }
            }
        }
        return AttentionInbox(tasks: taskInputs, panes: paneInputs)
    }

    private func attentionStatus(of pane: AgentPane, agent: CodingAgent, in workspace: WorkspaceModel) -> AgentPaneStatus {
        let status = AgentPaneStatus.resolve(pane: pane, activity: agentMonitor.activity(for: pane.sessionID))
        guard agent == .codex, status.isUnknown else { return status }

        // 既有查詢用窗格 ID 與 agent 型別定位 Session，再取 AgentMonitor 上一輪記下的讀取原因。
        let location = TaskOrigin(workspaceID: workspace.id, paneID: pane.pane, workspaceName: workspace.name)
        let lookup = TabAgentModel(
            id: TabAgentID(pane.pane.rawValue), paneID: pane.pane, name: workspace.name, agentType: .codex,
            workingDirectory: workspace.workingDirectory, origin: location, createdAt: workspace.createdAt)
        return tabAgentPaneStatus(of: lookup)
    }

    /// 工具列 icon 統一的尺寸，比系統預設小一號。工具列高度由系統固定，這只改變 icon 的視覺大小。
    static let toolbarIconConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)

    /// 工具列 icon；需要強調時（Git 歷史開啟中、有需要注意的終端機）換成強調色，因為工具列項目沒有背景可以表示狀態。
    static func toolbarImage(symbol: String, description: String, isHighlighted: Bool = false) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(toolbarIconConfiguration)
        guard isHighlighted,
              let tinted = image?.withSymbolConfiguration(
                  toolbarIconConfiguration.applying(NSImage.SymbolConfiguration(paletteColors: [TechAccent.color])))
        else { return image }
        // 工具列會把 template 圖示重新上色，強調色要設成非 template 才保得住。
        tinted.isTemplate = false
        return tinted
    }

    /// 檢查輸出的 log 資料夾：`~/Library/Application Support/<bundle id>/check-logs`。
    static var checkLogRoot: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Splex", isDirectory: true)
            .appendingPathComponent("check-logs", isDirectory: true)
    }

    /// 任務 agent 所在窗格的狀態；Sidebar、任務列與控制通道（`AgentStopState`）共用。
    func agentPaneStatus(of task: TaskModel) -> AgentPaneStatus {
        agentMonitor.paneStatus(of: task)
    }

    /// Tab agent 窗格的狀態；控制通道（`AgentStopState`、`AgentSummaries`）用。
    func tabAgentPaneStatus(of tab: TabAgentModel) -> AgentPaneStatus {
        agentMonitor.paneStatus(ofTabAgent: tab)
    }

    /// 任務 agent 與 Tab agent 停下來時最後的回覆；控制通道（`AgentSummaries`）用。
    func taskLastReply(of task: TaskModel) -> String? {
        agentMonitor.lastReply(of: task)
    }

    func tabAgentLastReply(of tab: TabAgentModel) -> String? {
        agentMonitor.lastReply(ofTabAgent: tab)
    }

    /// 任務 worktree 裡還有 agent 在跑的 Tab agent 數量；和 `task status` 的 `reason` 提示同一個條件。
    func activeTabAgentCount(inWorktreeOf task: TaskModel) -> Int {
        manager.tabAgents(under: task.worktreePath).filter { tabAgentPaneStatus(of: $0) != .none }.count
    }

    /// 任務列用：任務 worktree 裡的 Tab agent 是否還開著、有沒有在忙。
    func worktreeTabAgents(of task: TaskModel) -> WorktreeTabAgents {
        .summarize(manager.tabAgents(under: task.worktreePath).map { tabAgentPaneStatus(of: $0) })
    }

    /// 任務的檢查狀態；預設取 `taskChecks`，測試可以換成固定的狀態。
    lazy var checkStatusProvider: (TaskID) -> TaskCheckStatus = { [taskChecks] in taskChecks.status(of: $0) }

    /// 任務列、Sidebar 與合併 sheet 共用的檢查摘要；沒有設定檢查或還沒跑過為 nil。
    func checkSummary(of id: TaskID, includesElapsed: Bool = true) -> TaskCheckSummary? {
        let autoRun = tasks.task(id)
            .flatMap { manager.project(forRepository: $0.repositoryRoot) }?.checkSettings?.runsAutomatically ?? true
        return TaskCheckSummary.make(
            checkStatusProvider(id), taskNamed: { [tasks] in tasks.task($0)?.name }, autoRun: autoRun, now: Date(),
            includesElapsed: includesElapsed)
    }

    /// 立刻安排一輪 AI CLI 狀態讀取（不等下一次定時讀取），處理完這輪結果後非同步呼叫 `completion` 一次。
    /// 沒有 AI 終端機也是如此。控制通道的 `task.wait` 與測試共用。
    func refreshAgents(completion: @escaping () -> Void) {
        agentMonitor.refresh(completion: completion)
    }

    private func reloadAll() {
        reloadDepartments()
        sidebar.reload()
        content.reload()
        inspector.reload()
        updateWindowTitle()
        updateNotificationsButton()
    }

    /// 視窗標題是目前的 Workspace（不顯示在標題列，只用在「視窗」選單與 Mission Control）；
    /// 標題列上看到的是品牌項目的 App 名稱，Workspace 名稱在 Sidebar。
    private func updateWindowTitle() {
        window?.title = manager.selectedWorkspace?.name ?? "Splex"
        window?.subtitle = ""
    }

    // MARK: - 版面：Sidebar、Inspector、Focus Mode

    var isSidebarVisible: Bool { !sidebarItem.isCollapsed }
    var isInspectorVisible: Bool { !inspectorItem.isCollapsed }
    var isFocusModeOn: Bool { stateBeforeFocusMode != nil }

    @objc func toggleInspectorPanel(_ sender: Any?) {
        // 使用者自己按的開關優先：窄視窗下也照開，之後不再自動打開剛被他收起的 Inspector。
        isInspectorAutoHidden = false
        setInspectorCollapsed(isInspectorVisible)
    }

    /// Inspector 開著時終端機區至少要留的寬度；再窄窗格標題列與狀態列就被切到看不懂。
    static let minimumTerminalWidthWithInspector: CGFloat = 480
    static let defaultSidebarWidth: CGFloat = 240

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        // 先縮膠囊再縮視窗，避免 AppKit 暫時把有焦點的按鈕收到溢位選單。
        (sender as? ChromeWindow)?.prepareToNarrow(to: frameSize.width)
        return frameSize
    }

    func windowDidResize(_ notification: Notification) {
        usageFocusBeforeSidebarExpansion = nil
        if let window { quickJumpPanel?.recenter(in: window) }
        updateInspectorForWindowWidth()
        scheduleUsageLayout()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        scheduleUsageLayout()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        scheduleUsageLayout()
    }

    /// 視窗變窄到終端機區放不下時自動收起 Inspector（不動使用者的開關），變寬後再打開。
    /// 比照審閱畫面的簡報面板：寬度不夠時收起，而不是把內容擠到被裁切。Focus Mode 期間不管。
    func updateInspectorForWindowWidth() {
        guard !isFocusModeOn, let window else { return }
        let sidebarWidth = sidebarItem.isCollapsed ? 0 : sidebar.view.frame.width
        let terminalWidth = window.contentLayoutRect.width - sidebarWidth - inspectorItem.minimumThickness
        let isTooNarrow = terminalWidth < Self.minimumTerminalWidthWithInspector
        if isTooNarrow, isInspectorVisible {
            isInspectorAutoHidden = true
            inspectorItem.isCollapsed = true
        } else if !isTooNarrow, isInspectorAutoHidden {
            isInspectorAutoHidden = false
            setInspectorCollapsed(false)
        }
    }

    /// 點窗格標題列的「子代理 N」：打開 Inspector，已經打開時也把作用中窗格的卡片捲出來。
    private func showInspector() {
        if !isInspectorVisible {
            setInspectorCollapsed(false)
        }
        inspector.revealActivePane()
    }

    private func inspectorFailedCheck(in workspaceID: WorkspaceID) -> (TaskID, TaskCheckSummary)? {
        guard let task = tasks.task(forWorkspace: workspaceID), task.state == .working || task.state == .reviewing,
              let check = checkSummary(of: task.id, includesElapsed: false),
              check.category == .failed, !check.isStale else { return nil }
        return (task.id, check)
    }

    private func revealInspectorChecks(_ id: TaskID) {
        guard let workspaceID = manager.selectedWorkspace?.id, inspectorFailedCheck(in: workspaceID)?.0 == id,
              let task = selectedTask, !tasks.isBusy(id) else { return }
        content.setGitLabVisible(false)
        if task.state == .working { tasks.startReview(id) }
        content.setDepartmentHistoryVisible(false)
        content.review.revealChecks()
    }

    private func revealAttentionTask(_ item: AttentionInbox.TaskItem) {
        guard let task = tasks.task(item.taskID), manager.workspace(task.workspaceID) != nil else { return }
        switch item.reason {
        case .failedCheck:
            manager.selectWorkspace(task.workspaceID)
            revealInspectorChecks(task.id)
        case .awaitingReview:
            if let pane = manager.agentPane(running: task.agentType.codingAgent, in: task.workspaceID) {
                reveal(pane.sessionID)
            } else {
                // agent 已結束時，審閱仍可從任務 Workspace 開始。
                jump(to: .workspace(task.workspaceID))
            }
        }
    }

    private func inspectorDrafts(in workspace: WorkspaceModel) -> [GitLabItem] {
        let location = content.issueLocation(for: workspace)
        if inspectorIssueLocation != location {
            inspectorScopeRequest?.cancel()
            inspectorScopeRequest = nil
            inspectorIssueLocation = location
        }
        guard !gitLabBoard.itemsWithReadyDrafts.isEmpty || !gitHubBoard.itemsWithReadyDrafts.isEmpty else { return [] }
        guard let scope = content.gitLab.cachedScope(for: location) else {
            // 快取沒有這個位置時才查 git。同一位置查不到時，等位置變更或「我的單」更新快取。
            if inspectorScopeRequest == nil {
                inspectorScopeRequest = Task { [weak self, gitLab = content.gitLab] in
                    _ = await gitLab.scope(for: location)
                    guard !Task.isCancelled else { return }
                    self?.inspector.reload()
                }
            }
            return []
        }
        guard case .project(let source, let path) = scope else { return [] }
        let board = source == .gitLab ? gitLabBoard : gitHubBoard
        return board.itemsWithReadyDrafts.filter { $0.projectPath.caseInsensitiveCompare(path) == .orderedSame }
    }

    private func revealInspectorDraft(_ target: IssueCommentTarget) async {
        guard let workspace = manager.selectedWorkspace,
              inspectorDrafts(in: workspace).contains(where: { IssueCommentTarget(item: $0) == target }) else { return }
        content.setGitLabVisible(true)
        _ = await content.gitLab.revealIssue(target)
    }

    /// 打開時一律用最寬（`InspectorViewController.preferredWidth`）：拖窄只影響這一次，下次打開又是最寬。
    /// 收起的窗格展開時沿用它目前的寬度，所以展開前先把寬度設回去。
    private func setInspectorCollapsed(_ collapsed: Bool) {
        if !collapsed && inspectorItem.isCollapsed {
            inspector.view.setFrameSize(NSSize(width: InspectorViewController.preferredWidth, height: inspector.view.frame.height))
        }
        inspectorItem.animator().isCollapsed = collapsed
        // 收起時 Inspector 不更新，展開時馬上換成目前的資料（含離開 Focus Mode 還原）。
        if !collapsed {
            inspector.reload()
        }
    }

    /// ⇧⌘L：把焦點移到 Workspace 清單（不用 ⌘0，那是 Ghostty 的重設字型大小）。
    /// 在 Focus Mode 中先離開 Focus Mode，否則之後還原時 Sidebar 又會被收起；
    /// Sidebar 收起時直接展開（不加動畫，才能立即取得焦點）。
    @objc func focusWorkspaceList(_ sender: Any?) {
        if isFocusModeOn {
            toggleFocusMode(nil)
        }
        if sidebarItem.isCollapsed {
            sidebarItem.isCollapsed = false
        }
        sidebar.focusWorkspaceList()
    }

    @objc func toggleSelectedGroup(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id, let projectID = manager.groupID(of: id) else { return }
        manager.setGroupCollapsed(projectID, !manager.isGroupCollapsed(projectID))
    }

    @objc func openFromProject(_ sender: Any?) {
        sidebar.presentProjectsMenu()
    }

    @objc func openFromWorktree(_ sender: Any?) {
        sidebar.presentWorktreesMenu()
    }

    // MARK: - 外觀

    /// 選單項目的 tag 是 `AppearanceMode.allCases` 的索引。
    @objc func selectAppearance(_ sender: NSMenuItem) {
        guard AppearanceMode.allCases.indices.contains(sender.tag) else { return }
        AppearanceMode.select(AppearanceMode.allCases[sender.tag])
    }

    @objc func refreshUsage(_ sender: Any?) {
        guard !AgentUsagePreferences.enabledProviders.isEmpty else { return }
        usageView.refresh()
    }

    @objc func connectClaudeUsage(_ sender: Any?) {
        usageView.connectPressed()
    }

    /// Splex › 設定…（⌘,）：外觀等 App 層級的設定。
    @objc func showSettings(_ sender: Any?) {
        settingsWindowController.showWindow(sender)
    }

    /// 說明 › 狀態與數字說明…：非 modal 的圖例面板。
    @objc func showStatusLegend(_ sender: Any?) {
        statusLegendWindowController.showWindow(sender)
    }

    var settingsWindow: NSWindow? { settingsWindowController.window }

    /// 終端機主題改變時（例如切換淺色／深色後換了主題），窗格背景與狀態色跟著更新。
    func applyTerminalTheme(_ theme: TerminalTheme) {
        StatusBadge.palette = theme.palette
        content.terminalBackground = theme.background
    }

    // MARK: - Git 歷史

    var isGitHistoryVisible: Bool { content.isShowingGitHistory }

    /// ⌥⌘G：中央區塊在終端機與 Git 歷史之間切換；每個 Workspace 各自記住。
    /// 選單（⌥⌘G）與工具列都走這裡。審閱與 Git 歷史互斥，打開 Git 歷史會讓審閱中的任務回到進行中；
    /// 未貼上的意見會保留，所以不用確認。
    /// GitLab 開著時等於「關掉 GitLab，並確保目前 Workspace 的 Git 歷史開著」（spec 4.2）。
    @objc func toggleGitHistory(_ sender: Any?) {
        if content.isShowingDepartments {
            content.setGitHistoryVisible(true)
            content.setDepartmentHistoryVisible(false)
            return
        }
        guard content.isShowingGitLab else {
            content.toggleGitHistory()
            return
        }
        content.setGitLabVisible(false)
        if !content.isShowingGitHistory {
            content.setGitHistoryVisible(true)
        }
    }

    /// 焦點不在 Git 歷史裡時（例如切回 Workspace 後還留在 Sidebar），Esc 不會經過 Git 歷史，
    /// 由視窗這層接住，開著 Git 歷史就一律能回到終端機。
    /// 其他情況交給下一個 responder；NSResponder 在執行期沒有實作 cancelOperation，不能呼叫 super（會閃退）。
    override func cancelOperation(_ sender: Any?) {
        if content.isShowingDepartments {
            content.setDepartmentHistoryVisible(false)
        } else if content.isShowingGitLab {
            content.setGitLabVisible(false)
        } else if content.isShowingGitHistory {
            content.setGitHistoryVisible(false)
        } else {
            nextResponder?.doCommand(by: #selector(cancelOperation(_:)))
        }
    }

    private func updateGitHistoryButton() {
        guard let item = gitHistoryItem else { return }
        // GitLab 蓋住時 Git 歷史看不到，按鈕不呈開啟狀態。
        let isOn = content.isShowingGitHistory && !content.isShowingGitLab && !content.isShowingDepartments
        item.image = Self.toolbarImage(
            symbol: "arrow.triangle.branch", description: isOn ? "Git 歷史（開啟中）" : "Git 歷史", isHighlighted: isOn)
        item.isEnabled = manager.selectedWorkspace != nil
    }

    // MARK: - 我的單

    /// ⌃⌘G：整個視窗共用的開關；兩個來源都沒啟用時不打開（關閉一律可以）。
    @objc func toggleGitLab(_ sender: Any?) {
        guard content.isShowingGitLab || content.gitLab.isAnySourceEnabled else { return }
        content.toggleGitLab()
    }

    @objc func refreshGitLab(_ sender: Any?) {
        guard content.isShowingGitLab else { return }
        content.gitLab.refresh()
    }

    @objc func openGitLabItemInBrowser(_ sender: Any?) {
        guard content.isShowingGitLab else { return }
        content.gitLab.openSelectedInBrowser()
    }

    @objc func copyGitLabLink(_ sender: Any?) {
        guard content.isShowingGitLab else { return }
        content.gitLab.copySelectedLink()
    }

    @objc func copyGitLabPrompt(_ sender: Any?) {
        guard content.isShowingGitLab else { return }
        content.gitLab.copySelectedPrompt()
    }

    @objc func addIssueComment(_ sender: Any?) {
        guard content.isShowingGitLab else { return }
        content.gitLab.focusNewComment()
    }

    @objc func adoptIssueSuggestion(_ sender: Any?) {
        guard content.isShowingGitLab else { return }
        content.gitLab.adoptIssueSuggestion()
    }

    // MARK: - 我的單：分 repo 的未讀選單

    func observeIssueActivity(
        onComment: @escaping @MainActor @Sendable (IssueCommentNotice) -> Void,
        onAssignment: @escaping @MainActor @Sendable (IssueAssignmentNotice) -> Void
    ) {
        for board in [gitLabBoard, gitHubBoard] {
            board.onIssueComment = onComment
            board.onIssueAssignment = onAssignment
            board.isAutoDraftEnabled = { IssueDraftPreferences.isEnabled }
        }
    }

    /// 能對應工作區時打開「我的單」並選取該張單，否則直接打開單據網址。
    func revealIssueComment(_ target: IssueCommentTarget) async {
        let selectedID = manager.selectedWorkspace?.id
        let workspaces = manager.workspaces
        let candidates = [
            workspaces.filter { $0.id == selectedID },
            workspaces.filter { $0.id != selectedID && tasks.task(forWorkspace: $0.id) == nil },
            workspaces.filter { $0.id != selectedID && tasks.task(forWorkspace: $0.id) != nil },
        ].joined()

        for workspace in candidates {
            let location = content.issueLocation(for: workspace)
            guard !location.isSSHPane else { continue }
            let scope: IssueScope
            if let cached = content.gitLab.cachedScope(for: location) {
                scope = cached
            } else {
                scope = await content.gitLab.scope(for: location)
            }
            guard !Task.isCancelled else { return }
            guard case .project(let source, let path) = scope, source == target.source,
                  path.caseInsensitiveCompare(target.projectPath) == .orderedSame,
                  let current = manager.workspace(workspace.id),
                  content.issueLocation(for: current) == location else { continue }
            manager.selectWorkspace(workspace.id)
            content.setGitLabVisible(true)
            if await content.gitLab.revealIssue(target) { return }
            break
        }
        guard !Task.isCancelled, let url = target.webURL else { return }
        content.openGitLabURL(url)
    }

    /// 彈出分 repo 的未讀選單；測試換成記錄用，不真的開選單。參數同 `presentAttentionMenu`。
    var presentIssueProjectsMenu: @MainActor (NSMenu, NSPoint, NSView?) -> Void = { menu, location, view in
        // 等這次點擊處理完才彈出，原因見 `PaneHeaderView.presentMoreMenu` 的呼叫處。
        RunLoop.afterCurrentEvent { menu.popUp(positioning: nil, at: location, in: view) }
    }

    /// 標題列「我的單」按鈕與選單「有未讀的專案…」。選單只用快取的範圍同步建好，不等 git，所以不會卡住、
    /// 也不會連按疊出兩個；還沒判斷過的 Workspace 在背景判斷，項目先寫「判斷中…」。
    /// 滑鼠點按鈕時彈在游標處；鍵盤、VoiceOver 或選單列叫出時貼在內容區右上角。
    @objc func showIssueProjectsMenu(_ sender: Any?) {
        guard content.gitLab.isAnySourceEnabled else { return }
        let menu = issueUnreadMenu.make(entries: issueMenuEntries(resolvingPending: true), isListOpen: content.isShowingGitLab)
        if sender is NSToolbarItem, let event = NSApp.currentEvent, Self.mouseEventTypes.contains(event.type) {
            presentIssueProjectsMenu(menu, NSEvent.mouseLocation, nil)
            return
        }
        guard let window, let contentView = window.contentView else { return }
        let layoutRect = window.contentLayoutRect
        let point = NSPoint(x: layoutRect.maxX - menu.size.width - Spacing.gutter, y: layoutRect.maxY - Spacing.small)
        presentIssueProjectsMenu(menu, point, contentView)
    }

    private static let mouseEventTypes: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]

    /// 兩個來源合併、最近動態新到舊；加總等於標題列紅圈。
    private var unreadIssueProjects: [IssueProjectUnread] {
        IssueProjectUnread.newestFirst(gitLabBoard.unreadProjects + gitHubBoard.unreadProjects)
    }

    /// `resolvingPending`：沒有快取的 Workspace 在背景開始判斷（結果寫進清單共用的快取，下次打開選單就有）。
    private func issueMenuEntries(resolvingPending: Bool) -> [IssueUnreadMenuEntry] {
        let candidates = manager.workspaces.map { workspace in
            let location = content.issueLocation(for: workspace)
            let mapping = issueMapping(for: location)
            if mapping == .pending, resolvingPending {
                Task { [weak self] in _ = await self?.content.gitLab.scope(for: location) }
            }
            return IssueWorkspaceCandidate(
                id: workspace.id, name: workspace.name, isTask: tasks.task(forWorkspace: workspace.id) != nil,
                mapping: mapping)
        }
        return IssueUnreadMenuPlan.entries(
            projects: unreadIssueProjects, workspaces: candidates, selectedWorkspaceID: manager.selectedWorkspace?.id)
    }

    /// SSH 窗格的本機目錄不代表遠端專案（清單切過去只會顯示說明），不對應任何 repo。
    private func issueMapping(for location: IssueLocation) -> IssueWorkspaceCandidate.Mapping {
        guard !location.isSSHPane else { return .unavailable }
        switch content.gitLab.cachedScope(for: location) {
        case .project(let source, let path): return .project(source, path: path)
        case nil: return .pending
        default: return .unavailable
        }
    }

    /// 點了選單裡的 repo：切到對應的 Workspace 並打開清單；沒有對應時在瀏覽器開啟並把那個 repo 標已讀。
    /// 判斷中的項目先等所有 Workspace 判斷完（每個目錄有 5 秒逾時）再決定；目標 Workspace 已被關掉時改走瀏覽器。
    private func openIssueProject(_ entry: IssueUnreadMenuEntry) {
        switch entry.target {
        case .workspace(let id) where manager.workspace(id) != nil:
            manager.selectWorkspace(id)
            content.setGitLabVisible(true)
        case .workspace, .browser:
            openIssueProjectInBrowser(entry.project)
        case .pending:
            Task { [weak self] in await self?.openIssueProjectAfterResolving(entry.project) }
        case .unavailable:
            break
        }
    }

    private func openIssueProjectAfterResolving(_ project: IssueProjectUnread) async {
        let locations = manager.workspaces.map(content.issueLocation(for:)).filter { !$0.isSSHPane }
        for location in locations where content.gitLab.cachedScope(for: location) == nil {
            _ = await content.gitLab.scope(for: location)
        }
        guard let entry = issueMenuEntries(resolvingPending: false).first(where: {
            $0.project.source == project.source && $0.project.matches(path: project.path)
        }) else { return }
        // 判斷失敗（逾時、git 錯誤）不會進快取，仍是判斷中：當成沒有對應。
        if entry.target == .pending {
            openIssueProjectInBrowser(entry.project)
        } else {
            openIssueProject(entry)
        }
    }

    /// 使用者 2026-11-16 決定：在瀏覽器開啟就算看過，那個 repo 的未讀清掉（Splex 不知道網頁上看了什麼）。
    private func openIssueProjectInBrowser(_ project: IssueProjectUnread) {
        guard let url = project.projectURL else { return }
        content.openGitLabURL(url)
        (project.source == .gitLab ? gitLabBoard : gitHubBoard).markSeen(projectPath: project.path)
    }

    /// 兩個來源的未讀一起清掉；清單關著也能用。
    @objc func markAllIssuesSeen(_ sender: Any?) {
        gitLabBoard.markAllSeen()
        gitHubBoard.markAllSeen()
    }

    /// 「顯示已關閉的單」：所有有已關閉單的段一起切換（任何一段收合就全部展開，否則全部收合）。
    @objc func toggleClosedIssues(_ sender: Any?) {
        guard content.isShowingGitLab else { return }
        content.gitLab.toggleAllClosedCollapsed()
    }

    /// 清單或 Git 歷史開著時接下 ⌘F（編輯 › 尋找…），焦點移到它們的搜尋框。主視窗在 responder chain 的最後，
    /// 清單關著、焦點在終端機時由終端機先接，這裡也停用，終端機搜尋的行為不變。
    @objc func startSearch(_ sender: Any?) {
        if content.isShowingGitLab {
            content.gitLab.focusSearchField()
        } else if content.canSearchGitHistory {
            content.searchGitHistory()
        }
    }

    /// GitLab 網址或兩個來源的勾選改變（spec 7）：網址變了 GitLab 整個重設（含已讀紀錄）；取消勾選只清掉
    /// 清單資料，已讀紀錄留著（D3，GitLab 的勾選也比照）。之後兩個來源都關掉就關清單，否則清單開著時用快取的
    /// remote 重算範圍。通知是全域的（object 為 nil），值沒變就不動，避免別處（例如測試的另一份設定）重設這裡的
    /// 清單與已讀紀錄。
    @objc private func issueSourcesDidChange(_ notification: Notification) {
        let url = gitLabBoard.webBaseURL
        let isGitLabEnabled = gitLabBoard.isEnabled
        let isGitHubEnabled = gitHubBoard.isEnabled
        let isGitLabURLChanged = url != handledGitLabURL
        let isGitLabToggled = isGitLabEnabled != handledGitLabEnabled
        let isGitHubChanged = isGitHubEnabled != handledGitHubEnabled
        guard isGitLabURLChanged || isGitLabToggled || isGitHubChanged else { return }
        handledGitLabURL = url
        handledGitLabEnabled = isGitLabEnabled
        handledGitHubEnabled = isGitHubEnabled
        if isGitLabURLChanged {
            gitLabBoard.reset()
        } else if isGitLabToggled, !isGitLabEnabled {
            gitLabBoard.clearData()
        }
        if isGitHubChanged, !isGitHubEnabled { gitHubBoard.clearData() }
        updateGitLabItemPresence()
        guard content.isShowingGitLab else { return }
        if content.gitLab.isAnySourceEnabled {
            content.gitLab.settingsDidChange()
        } else {
            content.setGitLabVisible(false)
        }
    }

    @objc private func issueUnreadDidChange(_ notification: Notification) {
        updateGitLabButton()
    }

    private func updateGitLabButton() {
        let isOn = content.isShowingGitLab
        let unreadTotal = gitLabBoard.unreadTotal + gitHubBoard.unreadTotal
        gitLabItem?.image = IssueListToolbarIcon.image(isOn: isOn, unreadTotal: unreadTotal)
        gitLabItem?.toolTip = IssueUnreadMenuPlan.tooltip(projects: unreadIssueProjects)
        updateGitHistoryButton()
    }

    /// GitLab 有網址或 GitHub 有勾選才放上工具列，位置在右側那組的最前面（Git 歷史左邊）。部署目標低於 macOS 15，
    /// 沒有 `NSToolbarItem.isHidden`，所以改那組的 subitems。
    private func updateGitLabItemPresence() {
        guard let toolbar = window?.toolbar, let group = trailingButtons else { return }
        let isPresent = group.subitems.contains { $0.itemIdentifier == Self.gitLabToolbarItem }
        defer { scheduleUsageLayout() }
        if !content.gitLab.isAnySourceEnabled, isPresent {
            group.subitems.removeAll { $0.itemIdentifier == Self.gitLabToolbarItem }
        } else if content.gitLab.isAnySourceEnabled, !isPresent,
                  let item = gitLabItem ?? self.toolbar(toolbar, itemForItemIdentifier: Self.gitLabToolbarItem,
                                                        willBeInsertedIntoToolbar: true) {
            group.subitems.insert(item, at: 0)
        }
    }

    /// 沒有用量區段時移除整個工具列項目，讓 Tab 列用回這段空間。
    private func updateUsageItemPresence() {
        guard let toolbar = window?.toolbar else { return }
        defer { scheduleUsageLayout() }
        let currentIndex = toolbar.items.firstIndex { $0.itemIdentifier == Self.usageToolbarItem }
        if !usageView.hasSegments {
            currentIndex.map(toolbar.removeItem(at:))
        } else if currentIndex == nil {
            let followingItems = toolbarDefaultItemIdentifiers(toolbar)
                .drop(while: { $0 != Self.usageToolbarItem }).dropFirst()
            let index = toolbar.items.firstIndex { followingItems.contains($0.itemIdentifier) } ?? toolbar.items.count
            toolbar.insertItem(withItemIdentifier: Self.usageToolbarItem, at: index)
        }
    }

    private func prepareUsageForSidebarToggle() {
        usageFocusBeforeSidebarExpansion = nil
        guard sidebarItem.isCollapsed else {
            expandedSidebarWidth = max(sidebarItem.minimumThickness, sidebar.view.bounds.width)
            return
        }
        let tabs = content.titlebarView
        guard let window, let toolbarWindow = tabs.window, let root = window.contentView else { return }
        if let focused = toolbarWindow.firstResponder as? NSView, focused.isDescendant(of: usageView) {
            let transition = UUID()
            usageFocusBeforeSidebarExpansion = (focused, transition)
            let animation = NSAnimationContext.current
            let completion = animation.completionHandler
            animation.completionHandler = { [weak self] in
                completion?()
                RunLoop.afterCurrentEvent { [weak self] in
                    guard let self, self.usageFocusBeforeSidebarExpansion?.transition == transition else { return }
                    self.updateUsageLayout()
                    if self.usageFocusBeforeSidebarExpansion?.transition == transition {
                        // 動畫結束時膠囊可能還在溢位選單，等縮成圓環的寬度排版後再交還焦點。
                        self.content.titlebarView.window?.layoutIfNeeded()
                        self.updateUsageLayout()
                    }
                    if self.usageFocusBeforeSidebarExpansion?.transition == transition {
                        self.usageFocusBeforeSidebarExpansion = nil
                    }
                }
            }
        }
        // 展開 Sidebar 會把工具列的起點向右推。先縮膠囊，讓原按鈕一直留在工具列上。
        let leading = window.convertToScreen(root.convert(root.bounds, to: nil)).minX + expandedSidebarWidth + Spacing.small
        let currentLeading = toolbarWindow.convertToScreen(tabs.convert(tabs.bounds, to: nil)).minX
        updateUsageLayout(widthChange: min(0, currentLeading - leading))
    }

    private func scheduleUsageLayout() {
        guard !usageLayoutPending else { return }
        usageLayoutPending = true
        RunLoop.afterCurrentEvent { [weak self] in
            guard let self else { return }
            self.usageLayoutPending = false
            self.updateUsageLayout()
        }
    }

    private func updateUsageLayout(widthChange: CGFloat = 0) {
        guard usageView.hasSegments else {
            usageFocusBeforeSidebarExpansion = nil
            content.reserveTabWidthForUsage(0)
            return
        }
        let tabs = content.titlebarView
        // 全螢幕工具列會移到另一個視窗，所有項目都用 Tab 列所在的視窗量測。
        guard let toolbarWindow = tabs.window, tabs.bounds.width > 0 else { return }
        let tabsFrame = tabs.convert(tabs.bounds, to: nil)
        let availableWidth: CGFloat
        if usageView.window === toolbarWindow {
            // 工具列已扣除 Sidebar、按鈕和項目間距，加回膠囊的現有寬度即可量出共用空間。
            availableWidth = tabsFrame.width + usageView.bounds.width
        } else {
            let trailing = trailingButtons?.subitems.first?.view
            let trailingStart = trailing.flatMap { view in
                view.window === toolbarWindow ? view.convert(view.bounds, to: nil).minX : nil
            }
            // 溢位時以 Tab 項目與右側按鈕之間的區間估算，再留出加入用量時新增的間距。
            availableWidth = (trailingStart ?? tabsFrame.maxX) - tabsFrame.minX - Spacing.small
        }
        let minimumTabWidth = usageView.fit(in: availableWidth + widthChange - content.minimumTitlebarSearchWidth)
        content.reserveTabWidthForUsage(minimumTabWidth)
        if widthChange == 0, let focused = usageFocusBeforeSidebarExpansion?.button {
            if focused.window === toolbarWindow, toolbarWindow.firstResponder === toolbarWindow {
                // AppKit 重排 Sidebar 的品牌項目時可能暫時把焦點交還給視窗。
                toolbarWindow.makeFirstResponder(focused)
                usageFocusBeforeSidebarExpansion = nil
            } else if let responder = toolbarWindow.firstResponder, responder !== focused, responder !== toolbarWindow {
                usageFocusBeforeSidebarExpansion = nil
            }
        }
    }

    private func currentReviewingTaskIDs() -> Set<TaskID> {
        Set(tasks.tasks.filter { $0.state == .reviewing }.map(\.id))
    }

    /// 選取中 Workspace 的任務剛轉成審閱中就關掉覆蓋畫面，露出審閱。
    /// 比對上一輪審閱中的任務，而不是只看「現在是否審閱中」：切到本來就在審閱的 Workspace 之後，
    /// 任務紀錄因別的原因變動時不能把 GitLab 關掉。
    private func closeOverlaysIfSelectedTaskEnteredReview() {
        let reviewing = currentReviewingTaskIDs()
        defer { reviewingTaskIDs = reviewing }
        guard let workspaceID = manager.selectedWorkspace?.id, let task = tasks.task(forWorkspace: workspaceID),
              reviewing.contains(task.id), !reviewingTaskIDs.contains(task.id) else { return }
        content.setGitLabVisible(false)
        if content.isShowingDepartments {
            content.reload()
            content.setDepartmentHistoryVisible(false)
        }
    }

    /// Git 歷史或審閱蓋住終端機時，作用在終端機上的指令停用：被蓋住的終端機看不到結果，也避免誤關。
    /// 這些 action 開頭也各自擋一次，不經過選單驗證的直接呼叫同樣無效。
    static let terminalActions: Set<Selector> = [
        #selector(newTab(_:)), #selector(closeTab(_:)), #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)),
        #selector(splitRight(_:)), #selector(splitDown(_:)), #selector(focusNextPane(_:)),
        #selector(focusPreviousPane(_:)), #selector(focusPaneInDirection(_:)), #selector(resizePane(_:)),
        #selector(equalizePanes(_:)), #selector(togglePaneZoom(_:)), #selector(closePane(_:)),
        #selector(selectTabByNumber(_:)), #selector(renameTab(_:)),
        #selector(jumpToPreviousPrompt(_:)), #selector(jumpToNextPrompt(_:)),
    ]

    @objc func toggleFocusMode(_ sender: Any?) {
        if let previous = stateBeforeFocusMode {
            stateBeforeFocusMode = nil
            sidebarItem.animator().isCollapsed = previous.sidebarCollapsed
            setInspectorCollapsed(previous.inspectorCollapsed)
            content.isChromeHidden = false
        } else {
            stateBeforeFocusMode = (sidebarItem.isCollapsed, inspectorItem.isCollapsed)
            sidebarItem.animator().isCollapsed = true
            inspectorItem.animator().isCollapsed = true
            content.isChromeHidden = true
        }
        usageView.isInFocusMode = isFocusModeOn
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 工具列

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let identifiers: [NSToolbarItem.Identifier] = [
            Self.brandToolbarItem, Self.sidebarToolbarItem, .sidebarTrackingSeparator, Self.tabsToolbarItem,
            Self.usageToolbarItem, Self.trailingButtonsToolbarItem,
        ]
        return usageView.hasSegments ? identifiers : identifiers.filter { $0 != Self.usageToolbarItem }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case Self.trailingButtonsToolbarItem:
            // 我的單要有啟用的來源才放進來（見 `updateGitLabItemPresence`）。
            let group = NSToolbarItemGroup(itemIdentifier: identifier)
            group.subitems = Self.trailingButtonIdentifiers
                .filter { $0 != Self.gitLabToolbarItem || content.gitLab.isAnySourceEnabled }
                .compactMap { self.toolbar(toolbar, itemForItemIdentifier: $0, willBeInsertedIntoToolbar: flag) }
            group.isBordered = false
            trailingButtons = group
            return group
        case Self.brandToolbarItem:
            // 放在 sidebarTrackingSeparator 之前、Sidebar 切換鈕左邊，就是 Sidebar 上方標題列原本空著的地方，不占 Tab 的空間。
            // 不加邊框，macOS 26 才不會替它畫膠囊形的 glass 背景。
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.view = Self.makeBrandView()
            item.label = "Splex"
            item.isBordered = false
            return item
        case Self.tabsToolbarItem:
            // 放在 sidebarTrackingSeparator 之後，就是系統標題原本的位置（內容欄起點），寬度撐到右側按鈕之前；
            // Sidebar 收起時系統會自動把它排到 Sidebar 切換鈕後面。Tab 搬進標題列，終端機多出原本 Tab 列的高度。
            // 不加邊框，macOS 26 才不會替它畫膠囊形的 glass 背景。
            let item = NSToolbarItem(itemIdentifier: identifier)
            // 搜尋列也在這個項目裡（Tab 列的右端），搜尋時剛好排在 Git 按鈕左邊。
            let strip = content.titlebarView
            strip.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumTabStripWidth).isActive = true
            strip.setContentHuggingPriority(.defaultLow, for: .horizontal)
            item.view = strip
            item.label = "Tab"
            item.isBordered = false
            item.visibilityPriority = .high
            return item
        case Self.usageToolbarItem:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.view = usageView
            item.label = "用量"
            item.isBordered = false
            item.visibilityPriority = .low
            let refresh = NSMenuItem(title: "重新讀取用量", action: #selector(refreshUsage(_:)), keyEquivalent: "")
            refresh.target = self
            item.menuFormRepresentation = refresh
            return item
        case Self.gitHistoryToolbarItem:
            // 右側四顆都用 `CompactToolbarItem`，一顆 28pt，icon 大小與間距才一致。
            let item = CompactToolbarItem(itemIdentifier: identifier)
            item.label = "Git 歷史"
            item.toolTip = "Git 歷史（⌥⌘G）"
            item.action = #selector(toggleGitHistory(_:))
            item.isBordered = false
            // 啟用狀態自己管（沒有 Workspace 時停用），不讓工具列的自動驗證覆蓋。
            item.autovalidates = false
            gitHistoryItem = item
            updateGitHistoryButton()
            return item
        case Self.gitLabToolbarItem:
            let item = CompactToolbarItem(itemIdentifier: identifier)
            item.label = "我的單"
            item.toolTip = "我的單（⌃⌘G）"
            // 按下先彈出依 repo 列出未讀的選單（使用者 2026-11-16 選方案 A）；⌃⌘G 仍直接開關清單。
            item.action = #selector(showIssueProjectsMenu(_:))
            item.isBordered = false
            // 只有啟用了來源才在工具列上，在的時候一律可按。
            item.autovalidates = false
            gitLabItem = item
            updateGitLabButton()
            return item
        case Self.notificationsToolbarItem:
            // 跟 Git、Inspector 一樣用 `CompactToolbarItem`，icon 大小才一致（NSMenuToolbarItem 的 icon 會畫得比較小）；
            // 按下去自己彈出需要注意清單，清單在打開時才依目前的提示重建。
            let item = CompactToolbarItem(itemIdentifier: identifier)
            item.label = "需要注意"
            item.action = #selector(showAttentionMenu(_:))
            item.isBordered = false
            notificationsItem = item
            updateNotificationsButton()
            return item
        case Self.sidebarToolbarItem:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = Self.toolbarImage(symbol: "sidebar.left", description: "Sidebar")
            item.label = "Sidebar"
            item.toolTip = "顯示或隱藏 Sidebar（⌘B）"
            item.action = #selector(NSSplitViewController.toggleSidebar(_:))
            item.isBordered = false
            return item
        case Self.inspectorToolbarItem:
            let item = CompactToolbarItem(itemIdentifier: identifier)
            item.image = Self.toolbarImage(symbol: "sidebar.right", description: "Inspector")
            item.label = "Inspector"
            item.toolTip = "顯示或隱藏 Inspector（⌃⌘I）"
            item.action = #selector(toggleInspectorPanel(_:))
            item.isBordered = false
            return item
        default:
            return nil
        }
    }

    /// App 名稱，用系統標題列字型，跟原本系統畫的視窗標題一樣大。只是識別，不可點選，也沒有背景。
    /// 使用者 2026-11-22 決定拿掉 App 圖示，只留文字。
    private static func makeBrandView() -> NSView {
        let name = NSTextField(labelWithString: "Splex")
        name.font = NSFont.titleBarFont(ofSize: 0)
        name.textColor = .labelColor
        name.setAccessibilityElement(false)

        let brand = NSStackView(views: [name])
        brand.orientation = .horizontal
        brand.alignment = .centerY
        brand.setAccessibilityElement(true)
        brand.setAccessibilityRole(.staticText)
        brand.setAccessibilityLabel("Splex")
        return brand
    }

    /// Sidebar 收起時（包含 Focus Mode）品牌項目會被系統擠到 Tab 前面，拿掉它把空間留給 Tab；展開時放回最前面（切換鈕左邊）。
    /// 部署目標低於 macOS 15，沒有 `NSToolbarItem.isHidden`，所以用移除與插入。
    private func updateBrandVisibility() {
        guard let toolbar = window?.toolbar else { return }
        defer { scheduleUsageLayout() }
        let brandIndex = toolbar.items.firstIndex { $0.itemIdentifier == Self.brandToolbarItem }
        if sidebarItem.isCollapsed {
            brandIndex.map(toolbar.removeItem(at:))
        } else if brandIndex == nil {
            toolbar.insertItem(withItemIdentifier: Self.brandToolbarItem, at: 0)
        }
    }

    // MARK: - 視窗

    /// 關閉主視窗等同結束 App；是否需要確認由 AppDelegate 統一處理。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        usageView.stopPolling()
    }

    // MARK: - 選單指令：Workspace

    /// D3：新增 Workspace、新任務一開始就關掉 GitLab，之後取消 sheet 也不會再打開。
    @objc func newWorkspace(_ sender: Any?) {
        content.setGitLabVisible(false)
        content.setDepartmentHistoryVisible(false)
        guard let window else { return }
        WorkspaceActions.createWorkspace(manager: manager, window: window)
    }

    /// 新任務的 repository 預設為作用中終端機所在的 repo。
    @objc func newTask(_ sender: Any?) {
        content.setGitLabVisible(false)
        content.setDepartmentHistoryVisible(false)
        guard let window else { return }
        let directory = manager.selectedWorkspace.flatMap { manager.currentDirectory(in: $0.id) }
        NewTaskSheet.present(tasks: tasks, workspaces: manager, directory: directory, window: window)
    }

    @objc func renameWorkspace(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        WorkspaceActions.renameWorkspace(id, manager: manager, window: window)
    }

    @objc func editWorkspaceSettings(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        WorkspaceActions.editSettings(id, manager: manager, window: window)
    }

    @objc func closeWorkspace(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        WorkspaceActions.closeWorkspaceSessions(id, manager: manager, window: window)
    }

    // MARK: - 任務

    var isShowingGitHistory: Bool { content.isShowingGitHistory }

    private func handleTaskAction(_ action: TaskBarAction, for id: TaskID) {
        // 合併進行中（squash 已在暫存區）時只能回到終端機；其他操作要等合併 sheet 結束。
        if tasks.isBusy(id), action != .resume, let window {
            inform(on: window, message: "這個任務正在合併", detail: "請先在合併視窗按「合併」或「取消」。")
            return
        }
        switch action {
        case .review:
            tasks.startReview(id)
        case .resume:
            tasks.resumeWork(id)
            content.focusActiveTerminal(force: true)
        case .discard: discardTask(id)
        case .retryCleanup: Task { await tasks.retryCleanup(id) }
        case .merge: confirmMergingWithComments(of: id) { [weak self] in self?.mergeTask(id) }
        case .forget: forgetTask(id)
        case .pasteFeedback: pasteFeedback(for: id)
        }
    }

    // MARK: - 任務選單

    /// 任務選單的動作都作用在目前選取的 Workspace 的任務；不是任務 Workspace 時什麼都不做。
    private var selectedTask: TaskModel? {
        manager.selectedWorkspace.flatMap { tasks.task(forWorkspace: $0.id) }
    }

    private func performOnSelectedTask(_ action: (TaskModel) -> TaskBarAction?) {
        guard let task = selectedTask, let taskAction = action(task) else { return }
        handleTaskAction(taskAction, for: task.id)
    }

    @objc func toggleReview(_ sender: Any?) {
        guard !content.isShowingGitLab else { return }
        performOnSelectedTask { $0.state == .reviewing ? .resume : .review }
    }

    @objc func pasteReviewFeedback(_ sender: Any?) {
        guard !content.isShowingGitLab else { return }
        performOnSelectedTask { _ in .pasteFeedback }
    }
    /// 任務 Workspace 編輯該任務 repository 的 Project；已關聯 Project 的一般 Workspace 編輯那個 Project。
    /// 任務的 repository 路徑原樣傳入，`linkTaskWorkspaces` 以字串比對任務紀錄。
    private var projectSettingsRepositoryRoot: String? {
        if let task = selectedTask { return task.repositoryRoot }
        return manager.selectedWorkspace.flatMap { manager.project($0.projectID)?.rootDirectory }
    }

    @objc func editTaskChecks(_ sender: Any?) {
        guard let window, let root = projectSettingsRepositoryRoot else { return }
        ProjectChecksSheet.present(repositoryRoot: root, on: window, workspaces: manager, tasks: tasks)
    }

    @objc func editWorktreeSetup(_ sender: Any?) {
        guard let window, let root = projectSettingsRepositoryRoot else { return }
        WorktreeSetupSheet.present(repositoryRoot: root, on: window, workspaces: manager, tasks: tasks)
    }

    @objc func toggleTaskCheck(_ sender: Any?) {
        guard let task = selectedTask else { return }
        taskChecks.toggleRun(task.id)
    }

    /// 簡報面板只在審閱畫面；收合狀態記在審閱畫面，同一次 App 執行期間有效。
    @objc func toggleTaskBrief(_ sender: Any?) {
        guard !content.isShowingGitLab, selectedTask?.state == .reviewing else { return }
        content.review.isBriefVisible.toggle()
    }

    @objc func mergeSelectedTask(_ sender: Any?) { performOnSelectedTask { _ in .merge } }
    @objc func retrySelectedTaskCleanup(_ sender: Any?) { performOnSelectedTask { _ in .retryCleanup } }
    @objc func discardSelectedTask(_ sender: Any?) { performOnSelectedTask { _ in .discard } }
    @objc func forgetSelectedTask(_ sender: Any?) { performOnSelectedTask { _ in .forget } }

    /// 選單啟用條件與任務列按鈕相同；合併進行中（busy）時 `handleTaskAction` 只放行「回到終端機」，這裡一致。
    private func isTaskMenuItemEnabled(_ action: Selector?, for task: TaskModel?) -> Bool {
        guard let task else { return false }
        let isBusy = tasks.isBusy(task.id)
        switch action {
        case #selector(toggleReview(_:)):
            switch task.state {
            case .reviewing: return true
            case .working: return !isBusy
            case .missing, .cleanupFailed: return false
            }
        case #selector(pasteReviewFeedback(_:)):
            return task.state == .reviewing && !isBusy && pendingFeedbackCount(for: task.id) > 0
        case #selector(mergeSelectedTask(_:)):
            return task.state == .reviewing && !isBusy
        case #selector(retrySelectedTaskCleanup(_:)):
            if case .cleanupFailed = task.state { return !isBusy }
            return false
        case #selector(forgetSelectedTask(_:)):
            switch task.state {
            case .cleanupFailed, .missing: return !isBusy
            case .working, .reviewing: return false
            }
        case #selector(discardSelectedTask(_:)):
            // 任務列的 ⋯ 選單一律有「丟棄任務…」，選單列跟著一致。
            return !isBusy
        default:
            return false
        }
    }

    // MARK: - 審閱意見

    /// 要貼回 agent 的意見數：程式碼意見＋附上的檢查失敗（spec 8.5）。只用在審閱畫面的「意見 (N)」、
    /// 「貼到 {agent}」與選單的啟用條件、`pasteFeedback` 的 guard；合併前確認、任務列與 Sidebar 只算程式碼意見。
    func pendingFeedbackCount(for id: TaskID) -> Int {
        reviewComments.comments(for: id).count + (taskChecks.failureFeedback(for: id) != nil ? 1 : 0)
    }

    /// 合併會結束任務，是唯一會丟掉未貼上意見的離開方式，所以有意見時先確認；
    /// 其他離開審閱的方式都保留意見，丟棄任務本身已有確認，都不經過這裡。
    ///
    /// 確認後不直接清掉意見：合併可能被擋下、取消或失敗而留在審閱中，
    /// 意見由 `tasks.onChange` 在任務紀錄真的移除（合併完成）時清除。
    private func confirmMergingWithComments(of id: TaskID, then proceed: @escaping @MainActor () -> Void) {
        let count = reviewComments.comments(for: id).count
        guard count > 0, let window, let agentName = tasks.task(id)?.agentType.rawValue else {
            proceed()
            return
        }
        WorkspaceActions.confirm(
            on: window, message: "合併會結束任務，\(count) 則意見還沒貼，要丟掉嗎？",
            detail: "意見還沒貼到 \(agentName)，合併完成後不會保留。", confirmTitle: "丟掉"
        ) { [weak self] in
            // 確認期間任務可能已離開審閱（例如從側邊欄繼續修改），這時不再做原本的動作。
            guard self?.tasks.task(id)?.state == .reviewing else { return }
            proceed()
        }
    }

    private func pasteFeedback(for id: TaskID) {
        guard let window, let task = tasks.task(id), pendingFeedbackCount(for: id) > 0,
              tasksPastingFeedback.insert(id).inserted else { return }
        let prompt = ReviewFeedbackPrompt.make(
            reviewComments.comments(for: id), checkFailure: taskChecks.failureFeedback(for: id))
        Task {
            await deliverFeedback(prompt, to: task, on: window)
            tasksPastingFeedback.remove(id)
        }
    }

    /// 依 agent 的狀態貼上或說明原因；貼上成功才清掉意見並回到終端機，其他情況意見都保留。
    private func deliverFeedback(_ prompt: String, to task: TaskModel, on window: NSWindow) async {
        let agentName = task.agentType.rawValue
        var outcome = await feedbackDelivery.paste(prompt, intoTask: task, allowUnknownStatus: false)
        if outcome == .statusUnknown {
            let confirmed = await ask(
                on: window, message: "無法確認 \(agentName) 是否閒置，仍要貼上？",
                detail: "如果 \(agentName) 正在等你授權或回覆，貼上的文字可能被當成選項按鍵。", confirmTitle: "貼上")
            guard confirmed else { return }
            outcome = await feedbackDelivery.paste(prompt, intoTask: task, allowUnknownStatus: true)
        }
        switch outcome {
        case .pasted:
            reviewComments.clear(task.id)
            taskChecks.didPasteFeedback(for: task.id)
            tasks.resumeWork(task.id)
            content.focusActiveTerminal(force: true)
        case .noAgent:
            let copy = await ask(
                on: window, message: "這個任務沒有執行中的 \(agentName)",
                detail: "可以複製意見，自己貼到 \(agentName)。", confirmTitle: "複製意見")
            if copy {
                feedbackPasteboard.clearContents()
                feedbackPasteboard.setString(prompt, forType: .string)
            }
        case .busy:
            // 只有 claude 讀得到「在等授權」，其他 agent 的忙碌可能就是在等你。
            let message = task.agentType.reportsWaitingForApproval
                ? "\(agentName) 正在工作，等這一輪結束再貼"
                : "\(agentName) 正在工作，或在等你授權（Splex 分不出來），先到終端機看一下"
            inform(on: window, message: message, detail: Self.commentsKeptDetail(agentName: agentName))
        case .waiting(let waitingFor):
            inform(on: window, message: "\(agentName) 在等你：\(AgentActivity.waitingText(waitingFor))，先回到終端機處理",
                   detail: Self.commentsKeptDetail(agentName: agentName))
        case .statusUnknown:
            // allowUnknownStatus 為 true 時不會回傳這個結果。
            break
        }
    }

    private static func commentsKeptDetail(agentName: String) -> String {
        "意見會保留，之後再按「貼到 \(agentName)」。"
    }

    /// 顯示確認 sheet，按下 confirmTitle 時回傳 true。
    private func ask(on window: NSWindow, message: String, detail: String, confirmTitle: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn)
            }
        }
    }

    /// 只移除任務紀錄；branch 與 worktree 資料夾留給使用者手動處理，所以先列出來。
    private func forgetTask(_ id: TaskID) {
        guard let window, let task = tasks.task(id) else { return }
        let detail = [
            "Splex 不再追蹤這個任務，也不會再嘗試清理。如果還在，請手動移除：",
            "・branch \(task.branch)（git branch -D \(task.branch)）",
            "・worktree 資料夾 \(task.worktreePath)（git worktree remove --force 或直接刪除後 git worktree prune）",
        ].joined(separator: "\n")
        WorkspaceActions.confirm(
            on: window, message: "只移除任務「\(task.name)」的紀錄？", detail: detail, confirmTitle: "移除紀錄"
        ) { [weak self] in
            self?.tasks.forget(id)
        }
    }

    /// 合併：先檢查（不寫入），通過才收齊修改並 squash，再由 commit 訊息 sheet 確認後 commit 與清理。
    func mergeTask(_ id: TaskID) {
        guard let window else { return }
        Task { await runMerge(id, window: window) }
    }

    private func runMerge(_ id: TaskID, window: NSWindow) async {
        guard let task = tasks.task(id) else { return }
        do {
            switch try await tasks.checkMerge(id) {
            case .ready:
                break
            case .blocked(let reason):
                inform(on: window, message: "還不能合併「\(task.name)」", detail: reason)
                return
            case .baseBranchMissing(let candidates):
                pickBaseBranch(for: task, candidates: candidates, on: window)
                return
            }
            let message = try await tasks.beginMerge(id)
            let checkLine = TaskMergeSheet.checkLine(
                for: checkSummary(of: id), modifiedFileCount: checkStatusProvider(id).modifiedPaths.count)
            let tabAgentWarning = TaskMergeSheet.tabAgentWarning(count: activeTabAgentCount(inWorktreeOf: task))
            TaskMergeSheet.present(
                task: task, message: message, checkLine: checkLine, tabAgentWarning: tabAgentWarning, on: window, onMerge: { [weak self] message in
                guard let self else { return }
                do {
                    try await tasks.finishMerge(id, message: message)
                } catch TaskManagerError.mergeNotReverted(let detail) {
                    inform(on: window, message: "合併沒有完成，而且無法還原",
                           detail: TaskManager.describe(TaskManagerError.mergeNotReverted(detail)))
                } catch {
                    inform(on: window, message: "合併沒有完成，已還原",
                           detail: "commit 失敗，任務仍在審閱中。\n\(TaskManager.describe(error))")
                }
            }, onCancel: { [weak self] in
                guard let self else { return }
                do {
                    try await tasks.cancelMerge(id)
                } catch {
                    inform(on: window, message: "取消合併時無法還原",
                           detail: TaskManager.describe(TaskManagerError.mergeNotReverted(TaskManager.describe(error))))
                }
            })
        } catch TaskGitError.conflicts(let paths) {
            inform(on: window, message: "和 \(task.baseBranch) 有衝突，已還原合併", detail: [
                "衝突的檔案：\(paths.joined(separator: "、"))",
                "請 \(task.agentType.rawValue) 在任務終端機 rebase 到最新的基底後再合併。",
            ].joined(separator: "\n"))
        } catch {
            inform(on: window, message: "無法合併「\(task.name)」", detail: TaskManager.describe(error))
        }
    }

    /// 基底 branch 已被刪除：改選要合進的 branch 後重新檢查。
    private func pickBaseBranch(for task: TaskModel, candidates: [String], on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "基底 branch \(task.baseBranch) 已不存在"
        alert.informativeText = "選擇要把任務「\(task.name)」合併進哪個 branch。"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26), pullsDown: false)
        popup.addItems(withTitles: candidates)
        alert.accessoryView = popup
        let confirm = alert.addButton(withTitle: "改用這個 branch")
        confirm.isEnabled = !candidates.isEmpty
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let branch = popup.titleOfSelectedItem, let self else { return }
                self.tasks.changeBaseBranch(task.id, to: branch)
                self.mergeTask(task.id)
            }
        }
    }

    private func inform(on window: NSWindow, message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.beginSheetModal(for: window)
    }

    /// 丟棄前確認：列出會刪除的 branch、worktree 與 Workspace。
    func discardTask(_ id: TaskID) {
        guard let window, let task = tasks.task(id) else { return }
        Task {
            let summary = try? await tasks.discardSummary(id)
            let commits = summary.map { "（相對建任務時多了 \($0.commitCount) 個 commit）" } ?? ""
            let uncommitted = summary.map { "（含 \($0.uncommittedCount) 個尚未 commit 的檔案）" } ?? ""
            let sshNote = WorkspaceActions.sshDeletionNote(count: manager.sshConnections(in: task.workspaceID).count)
            let detail = [
                "會刪除：",
                "・branch \(task.branch)\(commits)",
                "・worktree 資料夾 \(task.worktreePath)\(uncommitted)",
                "・這個任務的 Workspace 與其中的終端機",
                sshNote.map { "・\($0)" },
                "無法復原。",
            ].compactMap { $0 }.joined(separator: "\n")
            WorkspaceActions.confirm(
                on: window, message: "要丟棄任務「\(task.name)」嗎？", detail: detail, confirmTitle: "丟棄"
            ) { [weak self] in
                guard let self else { return }
                Task { await self.tasks.discard(id) }
            }
        }
    }

    /// 任務的 Workspace 改走丟棄任務：只刪 Workspace 會留下 worktree 與 branch。
    @objc func deleteWorkspace(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        if let task = tasks.task(forWorkspace: id) {
            discardTask(task.id)
            return
        }
        WorkspaceActions.deleteWorkspace(id, manager: manager, window: window)
    }

    @objc func selectNextWorkspace(_ sender: Any?) {
        manager.selectAdjacentWorkspace(offset: 1)
    }

    @objc func selectPreviousWorkspace(_ sender: Any?) {
        manager.selectAdjacentWorkspace(offset: -1)
    }

    /// 選單項目的 tag 為 1~9。快捷鍵平常由 `NumberKeyShortcut` 先處理，這裡是從選單點選的情況。
    @objc func selectWorkspaceByNumber(_ sender: NSMenuItem) {
        selectWorkspace(number: sender.tag)
    }

    private func selectWorkspace(number: Int) {
        let index = number - 1
        guard manager.hasWorkspace(atIndex: index) else { return }
        manager.selectWorkspace(atIndex: index)
        content.setDepartmentHistoryVisible(false)
        content.focusActiveTerminal(force: true)
    }

    /// 所有跳轉入口共用（spec C4）：⇧⌘U、需要注意清單、系統通知、Inspector 的 AI 窗格卡片。
    /// 要處理的是終端機，所以先切過去並清掉提示，再關掉 GitLab、收起 Git 歷史、讓審閱中的任務回到進行中（意見保留，沒有代價），
    /// 最後才交出焦點：`focusActiveTerminal` 不會把焦點給被蓋住的終端機，順序不能換。
    /// 造訪時間由 `revealSession` 記下。
    func reveal(_ sessionID: SessionID) {
        guard manager.revealSession(sessionID), let workspaceID = manager.selectedWorkspace?.id else { return }
        uncoverAndFocusTerminal(of: workspaceID)
    }

    /// 開啟 SSH 項目（spec 5.3）。和 `reveal` 相同的順序：焦點要進終端機，密碼才打得進去，開著 Git 歷史或審閱時也才看得到結果。
    func openSSH(_ entryID: SSHEntry.ID, in workspaceID: WorkspaceID, mode: SSHOpenMode) {
        guard manager.openSSH(entryID, in: workspaceID, mode: mode) != nil else { return }
        uncoverAndFocusTerminal(of: workspaceID)
    }

    /// 順序不能換：`focusActiveTerminal` 不會把焦點給被蓋住的終端機。
    private func uncoverAndFocusTerminal(of workspaceID: WorkspaceID) {
        content.setDepartmentHistoryVisible(false, restoreFocus: false)
        content.setGitLabVisible(false)
        content.setGitHistoryVisible(false)
        if let task = tasks.task(forWorkspace: workspaceID), task.state == .reviewing {
            tasks.resumeWork(task.id)
        }
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 快速跳轉

    @objc func presentQuickJump(_ sender: Any?) {
        guard let window, quickJumpPanel == nil else { return }
        let panel = QuickJumpPanel(catalog: QuickJumpCatalog(manager: manager)) { [weak self] target in
            guard let self else { return }
            quickJumpPanel = nil
            if let target {
                jump(to: target)
            } else {
                content.focusActiveTerminal(force: true)
            }
        }
        quickJumpPanel = panel
        panel.present(over: window)
    }

    private func jump(to target: QuickJumpTarget) {
        switch target {
        case .workspace(let workspaceID):
            guard manager.workspace(workspaceID) != nil else { return }
            manager.selectWorkspace(workspaceID)
            uncoverAndFocusTerminal(of: workspaceID)
        case .tab(let workspaceID, let tabID):
            guard manager.workspace(workspaceID)?.tabs.contains(where: { $0.id == tabID }) == true else { return }
            manager.selectTab(tabID, in: workspaceID)
            manager.selectWorkspace(workspaceID)
            uncoverAndFocusTerminal(of: workspaceID)
        case .pane(let workspaceID, let paneID):
            guard manager.focusPane(paneID, in: workspaceID) else { return }
            uncoverAndFocusTerminal(of: workspaceID)
        case .ssh(let workspaceID, let entryID):
            openSSH(entryID, in: workspaceID, mode: .jumpOrOpen)
        }
    }

    // MARK: - SSH 選單

    /// 作用中窗格所屬的 SSH 項目；窗格沒有在跑 `ssh` 時是 nil。
    private var activePaneSSHEntry: SSHEntry? {
        guard let workspace = manager.selectedWorkspace, let tab = workspace.selectedTab,
              let sessionID = tab.paneSessions[tab.activePaneID] else { return nil }
        return manager.sshEntries(in: workspace.id).first { $0.sessions.contains(sessionID) }
    }

    func fillSSHMenu(_ menu: NSMenu) {
        let workspaceID = manager.selectedWorkspace?.id
        SSHMenuBuilder.fill(
            menu, workspaceID: workspaceID, entries: workspaceID.map(manager.sshEntries(in:)) ?? [],
            activePaneEntry: activePaneSSHEntry, target: self)
    }

    /// 把「終端機 › SSH 連線」子選單交給這個視窗填內容；子選單在 `MainMenu` 建立，當時還沒有視窗。
    private func attachSSHSubmenu() {
        let terminalMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "終端機" }?.submenu
        terminalMenu?.items.first { $0.submenu?.title == "SSH 連線" }?.submenu?.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fillSSHMenu(menu)
    }

    /// 打字可選的 SSH 選單（`⌥⌘S`）。這個動作不列入 `terminalActions`：開著 Git 歷史或審閱也能用。
    @objc func presentSSHMenu(_ sender: Any?) {
        let menu = NSMenu(title: "SSH 連線")
        fillSSHMenu(menu)
        sidebar.presentSSHMenu(menu)
    }

    @objc func openSSHMenuItem(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? SSHMenuSelection else { return }
        openSSH(selection.entryID, in: selection.workspaceID, mode: selection.mode)
    }

    @objc func saveActivePaneSSH(_ sender: Any?) {
        guard let workspaceID = manager.selectedWorkspace?.id, let entry = activePaneSSHEntry, !entry.isSaved,
              let window else { return }
        do {
            try manager.saveUnsavedSSH(entry.command, in: workspaceID)
        } catch {
            WorkspaceSidebarViewController.saveFailureAlert(for: error).beginSheetModal(for: window)
        }
    }

    @objc func newSSHConnection(_ sender: Any?) {
        guard let workspaceID = manager.selectedWorkspace?.id, let window else { return }
        SSHConnectionSheet.present(workspaceID: workspaceID, editing: nil, manager: manager, window: window)
    }

    @objc func editSSHConnection(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? SSHMenuSelection, case .saved(let id) = selection.entryID,
              let window else { return }
        SSHConnectionSheet.present(
            workspaceID: selection.workspaceID, editing: id, manager: manager, window: window)
    }

    /// 只移除清單項目，不中斷連線中的區塊（spec 5.5），所以不用確認。
    @objc func deleteSSHConnection(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? SSHMenuSelection,
              case .saved(let id) = selection.entryID else { return }
        manager.removeSSHConnection(id, in: selection.workspaceID)
    }

    @objc func jumpToAttention(_ sender: Any?) {
        if let target = manager.nextAttentionTarget() {
            reveal(target)
        }
    }

    @objc func restartStoppedSessions(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.restartStoppedSessions(in: id)
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 選單指令：Tab / Pane

    @objc func jumpToPreviousPrompt(_ sender: Any?) {
        jumpToPrompt(.previousPrompt)
    }

    @objc func jumpToNextPrompt(_ sender: Any?) {
        jumpToPrompt(.nextPrompt)
    }

    private func jumpToPrompt(_ command: TerminalCommand) {
        guard !content.isTerminalCovered, let session = activeTerminalSession,
              session.canPerform(command, selectionBeforeClick: nil) else { return }
        session.perform(command)
    }

    private var activeTerminalSession: TerminalSession? {
        guard let tab = manager.selectedWorkspace?.selectedTab,
              let sessionID = tab.paneSessions[tab.activePaneID] else { return nil }
        return manager.liveSession(sessionID)
    }

    @objc func newTab(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.newTab(in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func closeTab(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let window, let tabID = manager.selectedWorkspace?.selectedTab?.id else { return }
        WorkspaceActions.closeTab(tabID, manager: manager, window: window)
    }

    @objc func renameTab(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let window, let tabID = manager.selectedWorkspace?.selectedTab?.id else { return }
        WorkspaceActions.renameTab(tabID, manager: manager, window: window)
    }

    @objc func selectNextTab(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.selectAdjacentTab(offset: 1, in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func selectPreviousTab(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.selectAdjacentTab(offset: -1, in: id)
        content.focusActiveTerminal(force: true)
    }

    /// 選單項目的 tag 為 1~9。快捷鍵平常由 `NumberKeyShortcut` 先處理，這裡是從選單點選的情況。
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        selectTab(number: sender.tag)
    }

    /// 選單與 ⌃1～9（`NumberKeyShortcut`）共用；終端機被蓋住時不切換 Tab，⌘1～9 切換 Workspace 不受影響。
    private func selectTab(number: Int) {
        guard !content.isTerminalCovered, let id = manager.selectedWorkspace?.id else { return }
        manager.selectTab(atIndex: number - 1, in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func splitRight(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        split(.right)
    }

    @objc func splitDown(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        split(.down)
    }

    @objc func focusNextPane(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        focusPane(.next)
    }

    @objc func focusPreviousPane(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        focusPane(.previous)
    }

    /// 選單項目的 tag 為 `PaneDirection.allCases` 的索引。
    @objc func focusPaneInDirection(_ sender: NSMenuItem) {
        guard !content.isTerminalCovered else { return }
        guard let direction = Self.direction(fromTag: sender.tag) else { return }
        focusPane(.direction(direction))
    }

    /// 選單項目的 tag 為 `PaneDirection.allCases` 的索引；每次移動與 Ghostty 預設 keybind 相同的 10 點。
    @objc func resizePane(_ sender: NSMenuItem) {
        guard !content.isTerminalCovered else { return }
        guard let id = manager.selectedWorkspace?.id, let direction = Self.direction(fromTag: sender.tag) else { return }
        manager.resizeSplit(direction, by: 10, in: content.terminalAreaBounds, workspaceID: id)
    }

    @objc func equalizePanes(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.equalizeSplits(in: id)
    }

    @objc func togglePaneZoom(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.toggleZoom(in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func closePane(_ sender: Any?) {
        guard !content.isTerminalCovered else { return }
        guard let window, let pane = manager.selectedWorkspace?.selectedTab?.activePaneID else { return }
        WorkspaceActions.closePane(pane, manager: manager, window: window)
    }

    private func split(_ placement: SplitPlacement) {
        guard let workspace = manager.selectedWorkspace, let pane = workspace.selectedTab?.activePaneID else { return }
        manager.split(pane, placement: placement, in: workspace.id)
        content.focusActiveTerminal(force: true)
    }

    private static func direction(fromTag tag: Int) -> PaneDirection? {
        PaneDirection.allCases.indices.contains(tag) ? PaneDirection.allCases[tag] : nil
    }

    private func focusPane(_ target: PaneFocusTarget) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.focusAdjacentPane(target, in: id)
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 選單啟用狀態

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(performDepartmentMenuAction(_:)) {
            return validateDepartmentMenuItem(menuItem)
        }
        let workspace = manager.selectedWorkspace
        let tab = workspace?.selectedTab
        if content.isTerminalCovered, let action = menuItem.action, Self.terminalActions.contains(action) {
            return false
        }
        // 「我的單」蓋住審閱畫面時，只看得到清單；審閱專用的動作不能在看不見的情況下被選單觸發。
        if (content.isShowingGitLab || content.isShowingDepartments), let action = menuItem.action,
           [#selector(toggleReview(_:)), #selector(pasteReviewFeedback(_:)), #selector(toggleTaskBrief(_:))].contains(action) {
            return false
        }
        switch menuItem.action {
        case #selector(refreshUsage(_:)):
            return !AgentUsagePreferences.enabledProviders.isEmpty
        case #selector(connectClaudeUsage(_:)):
            return usageView.canOfferConnection
        case #selector(toggleReview(_:)), #selector(pasteReviewFeedback(_:)), #selector(mergeSelectedTask(_:)),
             #selector(retrySelectedTaskCleanup(_:)), #selector(discardSelectedTask(_:)),
             #selector(forgetSelectedTask(_:)):
            let task = selectedTask
            if menuItem.action == #selector(toggleReview(_:)) {
                menuItem.title = task?.state == .reviewing ? "回到終端機" : "審閱變更"
            }
            return isTaskMenuItemEnabled(menuItem.action, for: task)
        case #selector(editTaskChecks(_:)), #selector(editWorktreeSetup(_:)):
            return projectSettingsRepositoryRoot != nil
        case #selector(toggleTaskCheck(_:)):
            let task = selectedTask
            menuItem.title = task.map { taskChecks.isRunningOrQueued($0.id) } == true ? "停止檢查" : "執行檢查"
            return task.map { taskChecks.canToggleRun($0.id) } ?? false
        case #selector(toggleTaskBrief(_:)):
            let isReviewing = selectedTask?.state == .reviewing
            menuItem.state = isReviewing && content.review.isBriefVisible ? .on : .off
            return isReviewing
        case #selector(renameWorkspace(_:)), #selector(deleteWorkspace(_:)), #selector(newTab(_:)),
             #selector(editWorkspaceSettings(_:)), #selector(openFromWorktree(_:)):
            return workspace != nil
        case #selector(presentSSHMenu(_:)):
            return workspace != nil
        case #selector(toggleSelectedGroup(_:)):
            return workspace.flatMap { manager.groupID(of: $0.id) } != nil
        case #selector(closeWorkspace(_:)):
            return workspace.map { manager.runningSessionCount(in: $0.id) > 0 } ?? false
        case #selector(selectNextWorkspace(_:)), #selector(selectPreviousWorkspace(_:)):
            return manager.workspaces.count > 1
        case #selector(selectWorkspaceByNumber(_:)):
            return manager.hasWorkspace(atIndex: menuItem.tag - 1)
        case #selector(jumpToAttention(_:)):
            return manager.nextAttentionTarget() != nil
        case #selector(restartStoppedSessions(_:)):
            return workspace.map { workspace in
                workspace.tabs.contains { $0.paneSessions.values.contains { manager.liveSession($0) == nil } }
            } ?? false
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)):
            return (workspace?.tabs.count ?? 0) > 1
        case #selector(selectTabByNumber(_:)):
            return workspace?.tabs.indices.contains(menuItem.tag - 1) ?? false
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)), #selector(focusPaneInDirection(_:)),
             #selector(resizePane(_:)), #selector(equalizePanes(_:)):
            return (tab?.layout.paneIDs.count ?? 0) > 1
        case #selector(toggleInspectorPanel(_:)):
            menuItem.state = isInspectorVisible ? .on : .off
            return !isFocusModeOn
        case #selector(selectAppearance(_:)):
            menuItem.state = AppearanceMode.allCases.indices.contains(menuItem.tag)
                && AppearanceMode.allCases[menuItem.tag] == AppearanceMode.current ? .on : .off
            return true
        case #selector(toggleGitHistory(_:)):
            menuItem.state = content.isShowingGitHistory && !content.isShowingGitLab && !content.isShowingDepartments ? .on : .off
            return workspace != nil
        // 「我的單」的項目只問清單：看的是目前範圍的來源，不是固定的 GitLab（spec 5.5）。
        case #selector(toggleGitLab(_:)):
            menuItem.state = content.isShowingGitLab ? .on : .off
            return content.isShowingGitLab || content.gitLab.isAnySourceEnabled
        case #selector(showIssueProjectsMenu(_:)):
            return content.gitLab.isAnySourceEnabled
        case #selector(refreshGitLab(_:)):
            return content.gitLab.canRefresh
        case #selector(markAllIssuesSeen(_:)):
            return gitLabBoard.unreadTotal + gitHubBoard.unreadTotal > 0
        case #selector(toggleClosedIssues(_:)):
            menuItem.state = content.gitLab.areAllClosedExpanded ? .on : .off
            // 搜尋中已關閉的單一律展開，切換看不出效果。
            return content.isShowingGitLab && !content.gitLab.isSearching
        case #selector(addIssueComment(_:)):
            return content.isShowingGitLab && content.gitLab.canAddComment
        case #selector(adoptIssueSuggestion(_:)):
            return content.isShowingGitLab && content.gitLab.canAdoptIssueSuggestion
        case #selector(startSearch(_:)):
            return content.isShowingGitLab || content.canSearchGitHistory
        case #selector(openGitLabItemInBrowser(_:)), #selector(copyGitLabLink(_:)), #selector(copyGitLabPrompt(_:)):
            return content.isShowingGitLab && content.gitLab.selectedItem != nil
        case #selector(toggleFocusMode(_:)):
            menuItem.state = isFocusModeOn ? .on : .off
            return true
        case #selector(togglePaneZoom(_:)):
            menuItem.state = tab?.zoomedPaneID != nil ? .on : .off
            return (tab?.layout.paneIDs.count ?? 0) > 1
        case #selector(closeTab(_:)), #selector(closePane(_:)), #selector(renameTab(_:)):
            return tab != nil
        case #selector(jumpToPreviousPrompt(_:)):
            return activeTerminalSession?.canPerform(.previousPrompt, selectionBeforeClick: nil) == true
        case #selector(jumpToNextPrompt(_:)):
            return activeTerminalSession?.canPerform(.nextPrompt, selectionBeforeClick: nil) == true
        case #selector(splitRight(_:)), #selector(splitDown(_:)):
            return tab.flatMap { $0.paneSessions[$0.activePaneID] }.map { manager.liveSession($0) != nil } ?? false
        default:
            return true
        }
    }
}

extension MainWindowController {
    private var selectedDepartmentConversation: DepartmentConversation? {
        manager.departments?.conversations.first { $0.id == selectedDepartmentConversationID }
    }

    private var eligibleDepartmentWorkspaces: [WorkspaceModel] {
        let used = Set(manager.departments?.departments.map(\.workspaceID) ?? [])
        return manager.workspaces.filter { !used.contains($0.id) && tasks.task(forWorkspace: $0.id) == nil }
    }

    private func connectDepartmentViews() {
        guard let center = manager.departments, let history = content.departmentHistory else { return }
        let action: (DepartmentAction, DepartmentActionContext) -> Void = { [weak self] in self?.performDepartment($0, context: $1) }
        sidebar.departmentList?.onAction = action
        sidebar.departmentList?.onSelect = { [weak self] item in
            self?.showDepartment(item.department.id, conversationID: item.activity?.conversationID)
        }
        departmentChannel?.onTurnChange = { [weak self] in self?.reloadDepartmentCards() }
        sidebar.onWorkspaceClick = { [weak content] in
            guard content?.isShowingDepartments == true else { return nil }
            return { [weak content] in
                guard let content, !content.isShowingGitLab else { return }
                content.setDepartmentHistoryVisible(false, restoreFocus: false)
                content.focusUncoveredContent()
            }
        }
        inspector.departmentInspector?.onAction = action
        history.onAction = action
        history.onSend = { [weak center] id, recipient, text in
            _ = try center?.send(in: id, from: .user, to: recipient, kind: .interjection, body: text)
        }
        history.tabs.onSelect = { [weak self] in self?.selectDepartmentConversation(DepartmentConversationID($0.rawValue)) }
        history.tabs.onClose = { [weak self] in
            self?.performDepartment(.end, context: .conversation(DepartmentConversationID($0.rawValue)))
        }
        history.tabs.onOpenAddMenu = { [weak self] in self?.showRecentDepartmentConversations(at: $0) }
        content.onDepartmentVisibilityChange = { [weak self] in
            guard let self else { return }
            workspaceBeforeDepartmentCover = content.isShowingDepartments ? manager.selectedWorkspace?.id : nil
            inspector.showDepartmentInspector(content.isShowingDepartments)
            reloadDepartments()
            updateGitHistoryButton()
        }
        center.onChange = { [weak self] in self?.reloadDepartments() }
    }

    private func showDepartment(_ id: DepartmentID, conversationID: DepartmentConversationID? = nil) {
        guard let center = manager.departments else { return }
        selectedDepartmentID = id
        let relevant = center.conversations.filter { $0.includes(id) }
        selectedDepartmentConversationID = conversationID ?? relevant.filter { $0.state != .ended }.reversed()
            .max(by: { $0.createdAt < $1.createdAt })?.id ?? relevant.last?.id
        content.setDepartmentHistoryVisible(true)
        reloadDepartments()
    }

    private func selectDepartmentConversation(_ id: DepartmentConversationID) {
        guard manager.departments?.conversations.contains(where: { $0.id == id }) == true else { return }
        selectedDepartmentConversationID = id
        content.setDepartmentHistoryVisible(true)
        reloadDepartments()
    }

    private func reloadDepartments() {
        guard let center = manager.departments, let history = content.departmentHistory else { return }
        history.reconcileDeliveryFeedback(in: center.conversations)
        let active = center.conversations.filter { $0.state != .ended }
        let ids = Set(center.departments.map(\.id))
        if let id = selectedDepartmentID, !ids.contains(id) { selectedDepartmentID = nil }
        if let id = selectedDepartmentConversationID, !center.conversations.contains(where: { $0.id == id }) {
            selectedDepartmentConversationID = nil
        }
        if content.isShowingDepartments, selectedDepartmentConversationID == nil {
            selectedDepartmentConversationID = active.first { thread in
                selectedDepartmentID.map { thread.includes($0) } ?? true
            }?.id
        }
        let conversation = selectedDepartmentConversation
        if let conversation, selectedDepartmentID.map({ conversation.includes($0) }) != true {
            selectedDepartmentID = conversation.participants.first { ids.contains($0.id) }?.id
        }
        let selected = selectedDepartmentID
        let allPaused = center.isAllPaused
        reloadDepartmentCards()
        guard content.isShowingDepartments else { return }
        let displayed = active + [conversation].compactMap { $0 }.filter { $0.state == .ended }
        let tabs = displayed.map { thread in
            let status: StatusIndicator
            if thread.state == .ended {
                status = SessionStatus.exited.indicator
            } else if thread.isPaused(allPaused: allPaused) {
                status = DepartmentViews.pause
            } else if thread.messages.contains(where: \.needsUserDecision) || thread.departmentMessageCount > 0 {
                status = SessionStatus.running.indicator
            } else {
                status = SessionStatus.idle.indicator
            }
            return TabStripView.Item(id: TabID(thread.id.rawValue), title: thread.topic, status: nil,
                                     indicator: status, canClose: thread.state != .ended)
        }
        history.tabs.update(items: tabs, selectedID: conversation.map { TabID($0.id.rawValue) })
        let reachable = Set(center.departments.compactMap { record in
            departmentChannel?.pane(for: record) == nil ? nil : record.id
        })
        history.configure(conversation, allPaused: allPaused, count: center.departments.count,
                          pending: center.pendingDecisionCount(), blocked: draftBlockedDepartmentDeliveries(),
                          visiblePanes: reachable, canAddDepartment: canCreateDepartment)
        let department = center.departments.first { $0.id == selected }
        let workspace = department.flatMap { manager.workspace($0.workspaceID) }
        let pane = department.flatMap { departmentChannel?.pane(for: $0) }
        let tabTitle = pane.flatMap { target in
            workspace.flatMap { ws in
                ws.tabs.firstIndex { $0.paneSessions.values.contains(target.sessionID) }.map { index in
                    "\(index + 1) \(manager.tabTitle(ws.tabs[index], in: ws))"
                }
            }
        }
        inspector.departmentInspector?.configure(
            conversation: conversation, allPaused: allPaused, department: department,
            workspace: workspace?.name ?? "—",
            tab: tabTitle ?? "—",
            canReveal: pane != nil)
    }

    private func reloadDepartmentCards() {
        guard let center = manager.departments else { return }
        let allPaused = center.isAllPaused
        let departments = center.departments
        let conversations = center.conversations
        let rows = departments.map { department in
            let running = departmentPaneStatus(of: department)
            let activity = DepartmentActivity.primary(
                for: department.id, conversations: conversations, departments: departments,
                turn: departmentChannel?.activeTurn(for: department), allPaused: allPaused)
            let pending = center.pendingDecisionCount(for: department.id)
            let summary: String
            if pending > 0 {
                summary = "\(pending) 件等你"
            } else if running == .none {
                summary = "沒有執行"
            } else if let activity, activity.hasMessages || running == .busy {
                summary = "來回 \(activity.messageCount)/\(activity.messageLimit)"
            } else if running.isUnknown {
                summary = "狀態未知"
            } else {
                summary = running == .busy ? "執行中" : "閒置"
            }
            let indicator: StatusIndicator
            if allPaused || activity?.isPaused == true {
                indicator = DepartmentViews.pause
            } else if pending > 0 {
                indicator = SessionStatus.waiting.indicator
            } else {
                indicator = switch running {
                case .none: SessionStatus.exited.indicator
                case .waiting: SessionStatus.waiting.indicator
                case .busy: SessionStatus.running.indicator
                case .idle: SessionStatus.idle.indicator
                case .unknown: .init(token: "UNKNOWN", symbolName: "questionmark.circle", spokenName: "狀態未知", tone: .exited)
                }
            }
            return DepartmentSidebarItem(department: department, indicator: indicator, summary: summary,
                                         pending: pending > 0, activity: activity)
        }
        sidebar.departmentList?.configure(rows, selected: content.isShowingDepartments ? selectedDepartmentID : nil,
                                          allPaused: allPaused, canAdd: canCreateDepartment)
    }

    private var canCreateDepartment: Bool {
        guard let center = manager.departments else { return false }
        return center.departments.count < 8 && !eligibleDepartmentWorkspaces.isEmpty && departmentChannel != nil
    }

    private func draftBlockedDepartmentDeliveries() -> Set<DepartmentDeliveryAddress> {
        guard let center = manager.departments, let channel = departmentChannel else { return [] }
        return Set(center.departments.compactMap { department in
            guard let pane = channel.pane(for: department), manager.departmentHasDraft(in: pane.sessionID) else { return nil }
            return center.nextWaitingAddress(for: department.id)
        })
    }

    private func departmentActionContext(
        _ context: DepartmentActionContext, on center: DepartmentCenter
    ) -> (department: Department?, conversation: DepartmentConversation?, message: DepartmentMessage?) {
        var departmentID = content.isShowingDepartments ? selectedDepartmentID : nil
        var conversation = content.isShowingDepartments ? selectedDepartmentConversation : nil
        var message: DepartmentMessage?
        switch context {
        case .selection:
            if !content.isShowingDepartments, let id = manager.selectedWorkspace?.id {
                departmentID = center.departments.first { $0.workspaceID == id }?.id
            }
            message = conversation?.messages.last(where: \.needsUserDecision)
        case .department(let id):
            departmentID = id
        case .conversation(let id):
            conversation = center.conversations.first { $0.id == id }
        case .message(let id, let messageID):
            conversation = center.conversations.first { $0.id == id }
            message = conversation?.messages.first { $0.id == messageID }
        case .delivery(let address):
            conversation = center.conversations.first { $0.id == address.conversationID }
            message = conversation?.messages.first { $0.id == address.messageID }
        }
        return (center.departments.first { $0.id == departmentID }, conversation, message)
    }

    private func departmentDelivery(
        for action: DepartmentAction, context: DepartmentActionContext, conversation: DepartmentConversation?
    ) -> DepartmentDeliveryAddress? {
        if case .delivery(let address) = context { return address }
        guard let conversation else { return nil }
        if action == .sendNow {
            let blocked = draftBlockedDepartmentDeliveries()
            for message in conversation.messages {
                for person in conversation.participants {
                    let address = DepartmentDeliveryAddress(conversationID: conversation.id, messageID: message.id, recipientID: person.id)
                    if blocked.contains(address) { return address }
                }
            }
        } else {
            for message in conversation.messages {
                if let person = conversation.participants.first(where: { message.deliveryState(for: $0.id) == .unconfirmed }) {
                    return .init(conversationID: conversation.id, messageID: message.id, recipientID: person.id)
                }
            }
        }
        return nil
    }

    private func validateDepartmentMenuItem(_ item: NSMenuItem) -> Bool {
        guard let center = manager.departments, let action = DepartmentAction(rawValue: item.tag) else { return false }
        let context = item.representedObject as? DepartmentActionContext ?? .selection
        let (department, conversation, message) = departmentActionContext(context, on: center)
        let open = conversation != nil && conversation?.state != .ended
        switch action {
        case .show:
            item.title = content.isShowingDepartments ? "關閉往來紀錄" : action.title
            return true
        case .newDepartment: return canCreateDepartment
        case .newConversation: return center.departments.count >= 2
        case .togglePause:
            item.title = open && conversation?.isPaused(allPaused: center.isAllPaused) == true ? "繼續" : action.title
            item.toolTip = center.isAllPaused ? "請先按「全部繼續」" : nil
            return open && !center.isAllPaused
        case .toggleAll:
            item.title = center.isAllPaused ? "全部繼續" : action.title
            return !center.departments.isEmpty
        case .interject, .end: return open
        case .goToTerminal: return department.flatMap { departmentChannel?.pane(for: $0) } != nil
        case .edit, .remove: return department != nil
        case .openTab:
            guard let department, let channel = departmentChannel else { return false }
            return channel.pane(for: department) == nil && manager.launchingDepartmentDirectory(department) == nil
        case .reply, .handled: return open && message?.needsUserDecision == true
        case .retry, .assumeDelivered, .sendNow:
            item.title = action.title
            item.representedObject = DepartmentActionContext.selection
            guard open || action == .assumeDelivered,
                  let address = departmentDelivery(for: action, context: context, conversation: conversation),
                  let person = conversation?.participants.first(where: { $0.id == address.recipientID }) else { return false }
            item.title = "\(action.title)給 \(person.name)"
            item.representedObject = DepartmentDeliveryMenuChoice(address: address)
            return true
        case .newMessages: return content.isShowingDepartments && content.departmentHistory?.hasNewMessages == true
        case .recentConversations: return !center.conversations.isEmpty
        }
    }

    @objc func performDepartmentMenuAction(_ item: NSMenuItem) {
        guard let action = DepartmentAction(rawValue: item.tag) else { return }
        if action.addressesDelivery, let choice = item.representedObject as? DepartmentDeliveryMenuChoice {
            performDepartment(action, context: .delivery(choice.address))
            return
        }
        guard validateDepartmentMenuItem(item) else { return }
        let address = (item.representedObject as? DepartmentDeliveryMenuChoice)?.address
        let context = address.map(DepartmentActionContext.delivery)
            ?? (item.representedObject as? DepartmentActionContext ?? .selection)
        performDepartment(action, context: context)
    }

    private func performDepartment(_ action: DepartmentAction, context: DepartmentActionContext) {
        guard let center = manager.departments else { return }
        let (department, conversation, message) = departmentActionContext(context, on: center)
        do {
            switch action {
            case .show:
                if content.isShowingDepartments {
                    content.setDepartmentHistoryVisible(false)
                } else if let id = selectedDepartmentConversationID ?? center.conversations.first(where: { $0.state != .ended })?.id {
                    selectDepartmentConversation(id)
                } else {
                    content.setDepartmentHistoryVisible(true)
                }
            case .newDepartment:
                guard canCreateDepartment else { return }
                presentDepartmentSheet(.create(eligibleDepartmentWorkspaces.map(departmentWorkspaceChoice)))
            case .newConversation:
                guard center.departments.count >= 2 else { return }
                presentDepartmentSheet(.conversation(center.departments))
            case .togglePause:
                guard let conversation, !center.isAllPaused else { return }
                if conversation.isPaused(allPaused: false) {
                    try center.resumeConversation(conversation.id)
                } else {
                    try center.pauseConversation(conversation.id)
                }
            case .toggleAll:
                try center.setAllPaused(!center.isAllPaused)
            case .interject:
                content.departmentHistory?.focusComposer()
            case .goToTerminal:
                guard let department, let pane = departmentChannel?.pane(for: department) else { return }
                reveal(pane.sessionID)
            case .edit:
                if let department { presentDepartmentSheet(.edit(department)) }
            case .openTab:
                if let department { try departmentChannel?.openTab(for: department.id) }
            case .end:
                guard let conversation, conversation.state != .ended else { return }
                confirmDepartmentAction("結束「\(conversation.topic)」？", detail: "往來紀錄會保留。", button: "結束對話") { [weak self] in
                    guard let self else { return }
                    let wasSelected = selectedDepartmentConversationID == conversation.id
                    if wasSelected {
                        selectedDepartmentConversationID = center.conversations.first {
                            $0.id != conversation.id && $0.state != .ended
                        }?.id
                    }
                    do {
                        try center.endConversation(conversation.id)
                    } catch {
                        if wasSelected { selectedDepartmentConversationID = conversation.id }
                        throw error
                    }
                    if wasSelected, let id = selectedDepartmentConversationID { selectDepartmentConversation(id) }
                }
            case .remove:
                guard let department else { return }
                confirmDepartmentAction("移除「\(department.name)」？",
                                        detail: "這個部門的對話會結束，往來紀錄會保留，終端機不會關閉。", button: "移除部門") {
                    try center.removeDepartment(department.id)
                }
            case .reply:
                guard let message, case .department(let id) = message.sender else { return }
                content.departmentHistory?.focusComposer(recipient: id)
            case .handled:
                if let conversation, let message { try center.markHandled(message.id, in: conversation.id) }
            case .retry, .assumeDelivered:
                if let address = departmentDelivery(for: action, context: context, conversation: conversation) {
                    try center.resolveUnconfirmedDelivery(address, resolution: action == .retry ? .retry : .assumeDelivered)
                }
            case .sendNow:
                guard let channel = departmentChannel,
                      let address = departmentDelivery(for: action, context: context, conversation: conversation),
                      draftBlockedDepartmentDeliveries().contains(address) else { return }
                content.departmentHistory?.clearFeedback(in: address.conversationID)
                Task { [weak self] in
                    if await !channel.sendImmediately(address),
                       let conversation = center.conversations.first(where: { $0.id == address.conversationID }) {
                        self?.content.departmentHistory?.showFeedback(for: address, in: conversation)
                    }
                }
            case .newMessages:
                content.departmentHistory?.revealNewest()
            case .recentConversations:
                showRecentDepartmentConversations(at: content.departmentHistory?.tabs, includeNew: false)
            }
        } catch {
            showDepartmentError(error)
        }
    }

    private func showRecentDepartmentConversations(at anchor: NSView?, includeNew: Bool = true) {
        guard let window else { return }
        let menu = departmentConversationMenu(includeNew: includeNew)
        let view = anchor?.isHiddenOrHasHiddenAncestor == false ? anchor : window.contentView
        guard let view else { return }
        RunLoop.afterCurrentEvent {
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: view.bounds.minY), in: view)
        }
    }

    func departmentConversationMenu(includeNew: Bool) -> NSMenu {
        let menu = NSMenu()
        if includeNew { menu.addItem(DepartmentAction.newConversation.menuItem()) }
        let conversations = manager.departments?.conversations ?? []
        let recent = conversations.filter { $0.state == .ended }.suffix(10).reversed()
        let open = conversations.filter { $0.state != .ended }.reversed()
        let groups = includeNew ? [Array(recent)] : [Array(open), Array(recent)]
        for group in groups where !group.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for conversation in group {
                menu.addItem(departmentConversationMenuItem(conversation))
            }
        }
        return menu
    }

    private func departmentConversationMenuItem(_ conversation: DepartmentConversation) -> NSMenuItem {
        let item = NSMenuItem(title: conversation.topic, action: #selector(selectConversationFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = conversation.id
        item.toolTip = conversation.participants.map(\.name).joined(separator: "、")
        return item
    }

    @objc private func selectConversationFromMenu(_ item: NSMenuItem) {
        if let id = item.representedObject as? DepartmentConversationID { selectDepartmentConversation(id) }
    }

    private func departmentWorkspaceChoice(_ workspace: WorkspaceModel) -> DepartmentSheet.WorkspaceChoice {
        let panes = workspace.tabs.enumerated().flatMap { tabIndex, tab in
            let paneIDs = tab.layout.paneIDs
            return paneIDs.enumerated().compactMap { paneIndex, pane -> DepartmentSheet.WorkspaceChoice.Pane? in
                guard let id = tab.paneSessions[pane], manager.liveSession(id)?.codingAgent == .claude else { return nil }
                let number = paneIDs.count > 1 ? "\(tabIndex + 1).\(paneIndex + 1)" : "\(tabIndex + 1)"
                return .init(id: pane, title: "\(number) \(manager.paneName(of: id))")
            }
        }
        return .init(workspace: workspace, project: manager.project(workspace.projectID)?.name ?? workspace.name, panes: panes)
    }

    private func presentDepartmentSheet(_ mode: DepartmentSheet.Mode) {
        guard let window, window.attachedSheet == nil, let center = manager.departments else { return }
        DepartmentSheet(mode: mode, center: center, validatePane: { [weak self] pane, workspace in
            guard let channel = self?.departmentChannel else { throw DepartmentLaunchError.missingControlService }
            try channel.validateAdoption(of: pane, in: workspace)
        }, submit: { [weak self] submission in
            guard let self else { throw DepartmentLaunchError.missingDepartment }
            switch submission {
            case .create(var draft):
                guard let channel = departmentChannel else { throw DepartmentLaunchError.missingControlService }
                guard eligibleDepartmentWorkspaces.contains(where: { $0.id == draft.workspaceID }) else {
                    throw DepartmentLaunchError.missingDepartment
                }
                let pane = draft.paneID
                draft.paneID = nil
                let department = try center.createDepartment(draft)
                do {
                    if let pane { try await channel.adoptPane(pane, for: department.id) }
                    else { try channel.openTab(for: department.id) }
                } catch {
                    if center.departments.contains(where: { $0.id == department.id }) {
                        try center.removeDepartment(department.id)
                    }
                    throw error
                }
                showDepartment(department.id)
            case .edit(let id, let name, let duty):
                try center.updateDepartment(id, name: name, duty: duty)
            case .conversation(let topic, let first, let second, let recipient, let body):
                let id = try center.startConversation(topic: topic, between: first, and: second, firstRecipient: recipient, body: body)
                selectDepartmentConversation(id)
            }
        }).present(in: window)
    }

    private func confirmDepartmentAction(_ title: String, detail: String, button: String, action: @escaping () throws -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            do { try action() } catch { self?.showDepartmentError(error) }
        }
    }

    private func showDepartmentError(_ error: Error) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = error.localizedDescription
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window)
    }
}
