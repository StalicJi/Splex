import AppKit

/// 中央內容區：終端機區域與底部狀態列，Tab 列與搜尋列由這裡管理但放在標題列。只顯示目前選取的 Workspace。
///
/// 終端機是畫面主角，所以沒有獨立標頭，
/// 狀態列像 tmux／vim 的分段狀態列：左邊是作用中終端機的狀態欄位與標題，右邊以細線分隔 branch、目錄與動作。
/// Focus Mode 時隱藏狀態列，只有一個 Tab 時也隱藏 Tab 列。
///
/// Git 歷史檢視（每個 Workspace 各自記住是否開啟，只存在記憶體）蓋在終端機與狀態列上面，標題列的 Tab 同時隱藏；
/// 終端機區域本身不隱藏也不改變大小，裡面執行中的程式不會收到 resize。
///
/// 「我的單」是整個視窗共用的開關，蓋住任務列與底下的一切（spec 4.2）；開著時底下的 Git 歷史、審閱狀態都不動。
@MainActor
final class WorkspaceContentViewController: NSViewController {
    private let manager: WorkspaceManager

    private let statusBadge = StatusBadge()
    private let statusTerminalLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "已放大窗格（⇧⌘↩ 還原）")
    private let branchIcon = NSImageView()
    private let branchLabel = Typography.dataLabel()
    private lazy var branchGroup = NSStackView(views: [branchIcon, branchLabel])
    private let pathLabel = Typography.dataLabel()
    private let statusSegments = NSStackView()
    private lazy var restartAllButton = NSButton(
        title: "重新啟動已結束的終端機", target: self, action: #selector(restartStoppedSessions))
    private var statusBar = NSView()
    private let tabStrip = TabStripView()
    /// 作用中窗格的捲動緩衝搜尋列，在標題列 Tab 列的右端；只在那個窗格搜尋中時出現。
    let searchBar = TerminalSearchBar()
    var onTitlebarLayout: (() -> Void)?
    private lazy var tabWidthForUsage: NSLayoutConstraint = {
        let constraint = tabStrip.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        constraint.priority = .init(49)
        return constraint
    }()
    /// 標題列的內容：左邊 Tab 列撐滿剩下的寬度，右邊搜尋列。
    private lazy var titlebarContent: TitlebarContentView = {
        // 平常寬度為 0；Tab 列隱藏（Git 歷史蓋住、Focus Mode 只有一個 Tab）時由它撐開，搜尋列才會留在右端。
        let spacer = NSView()
        let preferNoSpacer = spacer.widthAnchor.constraint(equalToConstant: 0)
        preferNoSpacer.priority = .init(3)
        NSLayoutConstraint.activate([preferNoSpacer, spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)])
        let stack = TitlebarContentView(views: [tabStrip, spacer, searchBar])
        stack.onLayout = { [weak self] in self?.onTitlebarLayout?() }
        tabWidthForUsage.isActive = true
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.alignment = .centerY
        stack.spacing = 0
        stack.setCustomSpacing(Spacing.small, after: spacer)
        // 寬度由工具列決定，stack 不要縮成內容的寬度。
        stack.setHuggingPriority(.init(1), for: .horizontal)
        return stack
    }()
    private let statusBarSeparator = WorkspaceContentViewController.separator()
    private let terminalArea = TerminalAreaView()
    lazy var fileLinkOpener = TerminalLinkOpener.system { [weak self] in self?.view.window }
    private var filePaneOccluded = false
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyStateButton = NSButton(title: "", target: self, action: #selector(emptyStateAction))

    private let branches = GitBranchCache()

    private let gitHistory: GitHistoryViewController
    /// 終端機與狀態列；Git 歷史或審閱畫面開著時隱藏。它用 constraint 固定而不在 stack 裡，隱藏不會改變大小，
    /// 終端機不會收到 resize；隱藏後終端機的滑鼠追蹤也停止，游標不會在 Git 畫面上變成輸入用的 I 形。
    private var terminalChrome: NSView?
    /// 目前開著 Git 歷史檢視的 Workspace。
    private var gitHistoryWorkspaces: Set<WorkspaceID> = []
    /// Git 歷史檢視目前載入的是哪個 Workspace；換 Workspace 或重新開啟時才重新讀取。
    private var gitHistoryLoadedWorkspaceID: WorkspaceID?

    /// Git 歷史檢視開啟或關閉（包含切換 Workspace 造成的變化）時呼叫，讓工具列更新按鈕狀態。
    var onGitHistoryVisibilityChange: (() -> Void)?

    /// 窗格標題列的子代理計數（來自 `AgentMonitor`）；預設沒有。
    var agentBadge: (SessionID) -> AgentBadge? = { _ in nil }

    /// 任務紀錄；Workspace 是任務時在終端機上方顯示任務列。
    weak var tasks: TaskManager?
    /// 任務列上的動作，交給主視窗處理。
    var botTaskStatus: ((TaskID) -> String?)?
    var onTaskAction: ((TaskID, TaskBarAction) -> Void)?
    /// 點窗格標題列的子代理計數：請主視窗打開 Inspector。
    var onShowInspector: (() -> Void)?
    /// 任務 Workspace 裡 agent 的狀態（和 Sidebar 讀同一個來源），給任務列判斷下一步。
    var taskAgentPaneStatus: (TaskModel) -> AgentPaneStatus = { _ in .none }
    /// 任務 worktree 裡的 Tab agent 是否還開著、有沒有在忙。
    var taskWorktreeTabAgents: (TaskModel) -> WorktreeTabAgents = { _ in .none }
    /// 任務的檢查狀態摘要，顯示在任務列；沒有就不顯示。
    var taskCheckSummary: (TaskID) -> TaskCheckSummary? = { _ in nil }
    private let taskBar = TaskBarView()
    private var taskBarTaskID: TaskID?
    /// 任務審閱中時蓋在終端機上，與 Git 歷史互斥；主視窗接上檢查與簡報面板的動作。
    let review: TaskReviewViewController
    /// 審閱意見；任務列在進行中寫出還沒貼的意見數。
    private let reviewComments: ReviewCommentBook
    /// 審閱畫面目前載入的任務；離開審閱或換任務時才重新讀取。
    private var reviewLoadedTaskID: TaskID?
    /// 上次告訴 manager 的覆蓋狀態；只在改變時通知，避免每次重繪都重算提示。
    private var reportedTerminalCovered = false

    private let gitLabBoard: GitLabBoard
    private let gitHubBoard: GitLabBoard
    private let scopeResolver: IssueScopeResolver
    private let issueListDefaults: UserDefaults
    /// 「我的單」檢視；在瀏覽器開啟時經過 `openGitLabURL`。範圍判斷用的設定直接問兩個 board 的環境
    /// （GitLab 的網頁網址就是設定的 GitLab 網址），測試注入假環境時不會讀到使用者的設定。
    private(set) lazy var gitLab = GitLabViewController(
        gitLabBoard: gitLabBoard, gitHubBoard: gitHubBoard, resolver: scopeResolver,
        settings: { [gitLabBoard, gitHubBoard] in
            IssueScopeSettings(
                gitLabBaseURL: gitLabBoard.isEnabled ? gitLabBoard.webBaseURL : nil,
                isGitHubEnabled: gitHubBoard.isEnabled)
        },
        openURL: { [weak self] url in self?.openGitLabURL(url) },
        openSettings: { NSApp.sendAction(#selector(MainWindowController.showSettings(_:)), to: nil, from: nil) },
        openWorkspaceSettings: { [weak self] in
            (self?.view.window?.windowController as? MainWindowController)?.editWorkspaceSettings(nil)
        },
        defaults: issueListDefaults)
    /// 在瀏覽器開啟 GitLab 單據；測試換成記錄用，不真的開瀏覽器。
    var openGitLabURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// GitLab 清單是否開著；整個視窗共用，切換 Workspace 不影響。
    private(set) var isShowingGitLab = false
    /// GitLab 清單開啟或關閉時呼叫，讓工具列更新按鈕狀態。
    var onGitLabVisibilityChange: (() -> Void)?
    private(set) var isShowingBotChat = false
    var onBotChatCoveredByGitLab: (() -> Void)?
    var hasWindowCover: Bool { isShowingGitLab || isShowingBotChat }
    private weak var botChat: BotChatView?
    private var flexibleColumnSize: [NSLayoutConstraint] = []
    private var frozenColumnSize: [NSLayoutConstraint] = []
    /// 任務列加上終端機、Git 歷史、審閱那一欄；視窗共用的檢視開著時整欄隱藏。
    private var column: NSView?

    init(
        manager: WorkspaceManager, terminalBackground: NSColor? = nil,
        makeGitRepository: @escaping (String) -> GitRepository = { GitCLIRepository(directory: $0) },
        reviewComments: ReviewCommentBook, gitLab: GitLabBoard, gitHub: GitLabBoard, scopeResolver: IssueScopeResolver,
        issueListDefaults: UserDefaults = .standard
    ) {
        self.manager = manager
        gitLabBoard = gitLab
        gitHubBoard = gitHub
        self.scopeResolver = scopeResolver
        self.issueListDefaults = issueListDefaults
        gitHistory = GitHistoryViewController(makeRepository: makeGitRepository)
        review = TaskReviewViewController(comments: reviewComments)
        self.reviewComments = reviewComments
        super.init(nibName: nil, bundle: nil)
        terminalArea.paneBackground = terminalBackground
        branches.onUpdate = { [weak self] in self?.reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceContentViewController 不支援從 Interface Builder 建立")
    }

    /// 終端機主題的背景色，窗格卡片與已結束的窗格跟著它；nil 表示沿用系統顏色。
    var terminalBackground: NSColor? {
        get { terminalArea.paneBackground }
        set { terminalArea.paneBackground = newValue }
    }

    /// Tab 列。
    var tabStripView: NSView { tabStrip }

    /// Tab 列加搜尋列；由主視窗放進標題列的工具列項目，內容與顯示規則仍由這裡管理。
    var titlebarView: NSView { titlebarContent }

    var minimumTitlebarSearchWidth: CGFloat {
        searchBar.isHidden ? 0 : TerminalSearchBar.minimumWidth + Spacing.small
    }

    func reserveTabWidthForUsage(_ width: CGFloat) {
        let minimumWidth = searchBar.isHidden ? 0 : TabStripView.minimumWidthForSelectedTab
        let reservedWidth = max(width, minimumWidth)
        if tabWidthForUsage.constant != reservedWidth { tabWidthForUsage.constant = reservedWidth }
    }

    /// Focus Mode：隱藏狀態列；只有一個 Tab 時也隱藏 Tab 列。
    var isChromeHidden = false {
        didSet {
            guard isChromeHidden != oldValue else { return }
            reload()
        }
    }

    override func loadView() {
        statusBar = makeStatusBar()

        emptyStateLabel.alignment = .center
        emptyStateLabel.textColor = .secondaryLabelColor
        emptyStateButton.bezelStyle = .rounded
        let emptyState = NSStackView(views: [emptyStateLabel, emptyStateButton])
        emptyState.orientation = .vertical
        emptyState.spacing = Spacing.small
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        terminalArea.addSubview(emptyState)

        // Tab 列放在標題列（見 `tabStripView`），內容區從終端機開始。
        let root = NSStackView(views: [terminalArea, statusBarSeparator, statusBar])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .width
        root.setHuggingPriority(.defaultLow, for: .vertical)
        terminalArea.setContentHuggingPriority(.defaultLow, for: .vertical)
        root.translatesAutoresizingMaskIntoConstraints = false

        // 終端機、Git 歷史與審閱畫面疊在同一塊區域，一次只顯示一個；任務列在它們上方，三者都看得到。
        let area = NSView()
        area.addSubview(root)
        terminalChrome = root
        addChild(gitHistory)
        let gitHistoryView = gitHistory.view
        gitHistoryView.isHidden = true
        gitHistoryView.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(gitHistoryView)
        gitHistory.onClose = { [weak self] in self?.setGitHistoryVisible(false) }
        addChild(review)
        let reviewView = review.view
        reviewView.isHidden = true
        reviewView.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(reviewView)
        review.onAction = { [weak self] action in
            guard let self, let id = reviewLoadedTaskID else { return }
            onTaskAction?(id, action)
        }
        for overlay in [root, gitHistoryView, reviewView] {
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: area.topAnchor),
                overlay.leadingAnchor.constraint(equalTo: area.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: area.trailingAnchor),
                overlay.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            ])
        }

        // 視窗內容延伸到標題列底下，NSStackView 不會自己避開，
        // 所以上緣貼齊 safe area，任務列與終端機才不會被工具列蓋住。任務列隱藏時 stack 會收起它的空間。
        taskBar.isHidden = true
        taskBar.onAction = { [weak self] action in
            guard let self, let id = taskBarTaskID else { return }
            onTaskAction?(id, action)
        }
        let column = NSStackView(views: [taskBar, area])
        column.orientation = .vertical
        column.spacing = 0
        column.alignment = .width
        area.setContentHuggingPriority(.defaultLow, for: .vertical)
        column.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(column)
        flexibleColumnSize = [
            column.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(flexibleColumnSize)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            column.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            // alignment = .width 只讓排列的 View 彼此等寬；任務列隱藏時 area 沒有寬度約束，
            // 會縮成最小寬度靠右，所以兩者都明確撐滿 column。
            taskBar.widthAnchor.constraint(equalTo: column.widthAnchor),
            area.widthAnchor.constraint(equalTo: column.widthAnchor),
            emptyState.centerXAnchor.constraint(equalTo: terminalArea.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: terminalArea.centerYAnchor),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: terminalArea.widthAnchor, constant: -Spacing.section * 2),
        ])
        // GitLab 清單和 column 疊在同一個位置，開著時 column 整欄隱藏（連任務列一起蓋住）。
        addChild(gitLab)
        let gitLabView = gitLab.view
        gitLabView.isHidden = true
        gitLabView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(gitLabView)
        NSLayoutConstraint.activate([
            gitLabView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            gitLabView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            gitLabView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            gitLabView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        gitLab.onClose = { [weak self] in self?.setGitLabVisible(false) }
        self.column = column
        view = container

        tabStrip.onSelect = { [weak self] tabID in
            guard let self, let workspaceID = self.manager.selectedWorkspace?.id else { return }
            self.manager.selectTab(tabID, in: workspaceID)
            self.focusActiveTerminal(force: true)
        }
        tabStrip.onClose = { [weak self] tabID in
            guard let self, let window = self.view.window else { return }
            WorkspaceActions.closeTab(tabID, manager: self.manager, window: window)
        }
        tabStrip.onRename = { [weak self] tabID in
            guard let self, let window = self.view.window else { return }
            WorkspaceActions.renameTab(tabID, manager: self.manager, window: window)
        }
        tabStrip.onNewTab = { [weak self] in
            guard let self, let workspaceID = self.manager.selectedWorkspace?.id else { return }
            self.manager.newTab(in: workspaceID)
        }
        terminalArea.onDividerDrag = { [weak self] path, ratio in
            guard let self, let workspace = self.manager.selectedWorkspace, let tab = workspace.selectedTab else { return }
            self.manager.setSplitRatio(ratio, at: path, tab: tab.id, in: workspace.id)
        }
        terminalArea.onFilePaneResize = { [weak self] width in
            guard let self, let id = manager.selectedWorkspace?.id else { return }
            manager.setFilePaneWidth(width, in: id)
        }
        terminalArea.onRestartPane = { [weak self] pane in
            guard let self, let workspaceID = self.manager.selectedWorkspace?.id else { return }
            self.manager.restartSession(in: pane, workspaceID: workspaceID)
            self.focusActiveTerminal(force: true)
        }
        terminalArea.onPaneAction = { [weak self] pane, action in
            self?.perform(action, on: pane)
        }
        terminalArea.dropHandler = self
        tabStrip.dropHandler = self
    }

    /// 窗格標題列的操作，作用在按下的那個窗格，不一定是作用中的窗格。
    private func perform(_ action: PaneHeaderAction, on pane: PaneID) {
        guard let workspaceID = manager.selectedWorkspace?.id else { return }
        switch action {
        case .activate:
            manager.setActivePane(pane, in: workspaceID)
        case .splitRight:
            manager.split(pane, placement: .right, in: workspaceID)
        case .splitDown:
            manager.split(pane, placement: .down, in: workspaceID)
        case .toggleZoom:
            // 放大的對象是作用中窗格，所以先切到這個窗格。
            manager.setActivePane(pane, in: workspaceID)
            manager.toggleZoom(in: workspaceID)
        case .close:
            guard let window = view.window else { return }
            WorkspaceActions.closePane(pane, manager: manager, window: window)
        case .showSubagents:
            manager.setActivePane(pane, in: workspaceID)
            onShowInspector?()
        }
        focusActiveTerminal(force: true)
    }

    // MARK: - 重繪

    func reload() {
        reportIssueLocation()
        if isShowingBotChat {
            if let workspace = manager.selectedWorkspace { reloadTabStrip(for: workspace) }
            searchBar.bind(to: nil)
            updateFilePane()
            reportCoverageChange()
            return
        }
        reloadGitHistory()
        guard let workspace = manager.selectedWorkspace else {
            updateFilePane()
            showEmptyState(message: "還沒有任何 Workspace。", buttonTitle: "新增 Workspace…")
            setChrome(tabStripVisible: false, statusBarVisible: false)
            reloadTaskBar(for: nil)
            reloadReview(for: nil)
            searchBar.bind(to: nil)
            reportCoverageChange()
            return
        }
        let tab = workspace.selectedTab
        reloadTaskBar(for: workspace)
        reloadReview(for: workspace)
        reloadStatusBar(for: workspace, activeTab: tab)
        reloadTabStrip(for: workspace)
        updateFilePane()

        if let tab {
            hideEmptyState()
            terminalArea.display(
                layout: tab.visibleLayout, panes: paneContents(of: tab, in: workspace),
                headers: isChromeHidden ? [:] : paneHeaders(of: tab, in: workspace), activePane: tab.activePaneID,
                isLive: { [manager] in manager.liveSession($0) != nil })
        } else {
            showEmptyState(message: "這個 Workspace 沒有開啟的終端機。", buttonTitle: "開啟終端機")
        }
        // 終端機被蓋住時看不到搜尋結果，搜尋列一起收起；搜尋狀態留在窗格裡，露出來時照原樣顯示。
        bindTerminalSearch(for: tab)
        reportCoverageChange()
        focusActiveTerminal(force: false)
    }

    /// 讓作用中的終端機取得鍵盤焦點。
    /// force 為 false 時，只在目前焦點本來就在終端機上（或沒有焦點）時移動，避免打斷 Sidebar 的鍵盤操作。
    /// 終端機被蓋住時不交焦點：使用者看不到它，打的字會送進看不見的程式（例如 claude 的授權提示）。
    func focusActiveTerminal(force: Bool) {
        guard !isTerminalCovered else { return }
        guard let window = view.window else { return }
        let focusedView = window.firstResponder as? NSView
        let focusIsInTerminalArea = focusedView?.isDescendant(of: terminalArea) ?? true
        if !force, filePaneHasKeyboardFocus { return }
        if manager.selectedWorkspace?.selectedTab?.filePaneFocused == true, let file = terminalArea.filePaneView {
            guard !file.containsKeyboardFocus,
                  force || focusIsInTerminalArea || window.firstResponder === window else { return }
            window.makeFirstResponder(file.text)
            return
        }
        guard let terminalView = terminalArea.activeTerminalView,
              let target = terminalArea.activeTerminalFocusView else { return }
        // 焦點已在這個終端機裡，或在標題列它的搜尋框裡，就不動，避免搶走輸入框的焦點。
        // 搜尋列只綁定作用中窗格，換窗格時會先交出焦點，所以焦點在搜尋列就代表在作用中窗格的搜尋框。
        guard focusedView?.isDescendant(of: terminalView) != true, focusedView?.isDescendant(of: searchBar) != true
        else { return }
        if force || focusIsInTerminalArea || window.firstResponder === window {
            window.makeFirstResponder(target)
        }
    }

    var isFilePaneFocused: Bool {
        !isTerminalCovered && (filePaneHasKeyboardFocus || manager.selectedWorkspace?.selectedTab?.filePaneFocused == true)
    }

    private var filePaneHasKeyboardFocus: Bool {
        guard !isTerminalCovered, let file = terminalArea.filePaneView, !file.isHidden else { return false }
        return file.containsKeyboardFocus
    }

    func synchronizeFilePaneFocus() {
        guard manager.selectedWorkspace?.selectedTab?.filePaneFocused == false, filePaneHasKeyboardFocus else { return }
        activateFilePane()
    }

    func searchFilePane(_ action: NSTextFinder.Action) {
        guard isFilePaneFocused else { return }
        terminalArea.filePaneView?.text.find(action)
    }

    func setFilePaneOccluded(_ occluded: Bool) {
        guard filePaneOccluded != occluded else { return }
        filePaneOccluded = occluded
        updateFilePane()
    }

    private func bindTerminalSearch(for tab: TerminalTabModel?) {
        searchBar.bind(to: isTerminalCovered || tab?.filePaneFocused == true ? nil : activeSession(of: tab)?.searchTarget)
    }

    private func updateFilePane() {
        if isShowingBotChat {
            // Bot 對話開著時保留被蓋住的內容區版面。
            terminalArea.filePaneView?.stop()
            return
        }
        let tab = manager.selectedWorkspace?.selectedTab
        let state = tab?.zoomedPaneID == nil ? tab?.filePane : nil
        terminalArea.setFilePane(
            state, tabID: tab?.id, focused: tab?.filePaneFocused == true,
            contents: tab.map { manager.contents(ofFilePaneIn: $0.id) } ?? FilePaneContents(),
            observe: !isTerminalCovered && !filePaneOccluded,
            makeView: makeFilePane)
    }

    private func makeFilePane() -> FilePaneView {
        let file = FilePaneView()
        file.reader = manager.filePaneReader
        file.onSnapshot = { [weak manager] snapshot, tab, path in manager?.updateFilePane(snapshot, in: tab, path: path) }
        file.onSaveViewport = { [weak manager] origin, tab, path in manager?.saveFilePaneViewport(origin, in: tab, path: path) }
        file.onActivate = { [weak self] in self?.activateFilePane() }
        file.header.onActivate = { [weak self] in
            self?.activateFilePane()
            self?.focusActiveTerminal(force: true)
        }
        file.header.onMode = { [weak self] mode in
            guard let self, let id = manager.selectedWorkspace?.id else { return }
            activateFilePane()
            manager.setFilePaneMode(mode, in: id)
            focusActiveTerminal(force: true)
        }
        file.header.onZoom = { [weak self] in
            guard let self, let id = manager.selectedWorkspace?.id else { return }
            activateFilePane()
            manager.toggleZoom(in: id)
            focusActiveTerminal(force: true)
        }
        file.header.onClose = { [weak self] in
            guard let self, let id = manager.selectedWorkspace?.id else { return }
            manager.closeFilePane(in: id)
            focusActiveTerminal(force: true)
        }
        file.openExternally = { [weak self] in self?.openCurrentFileExternally() }
        file.header.onOpenExternally = file.openExternally
        file.onFollowLink = { [weak self] url in self?.followFilePaneLink(url) }
        return file
    }

    private func activateFilePane() {
        guard !isTerminalCovered, let id = manager.selectedWorkspace?.id,
              manager.selectedWorkspace?.selectedTab?.zoomedPaneID == nil else { return }
        manager.focusFilePane(in: id)
    }

    private func openCurrentFileExternally() {
        guard let state = manager.selectedWorkspace?.selectedTab?.filePane else { return }
        activateFilePane()
        focusActiveTerminal(force: true)
        fileLinkOpener.handle(TerminalLink(text: state.url.absoluteString, source: .osc8))
    }

    private func followFilePaneLink(_ url: URL) {
        guard let tab = manager.selectedWorkspace?.selectedTab, let state = tab.filePane else { return }
        switch FilePaneLink(url, document: state.url) {
        case .ignore: break
        case .system(let link): fileLinkOpener.handle(link)
        case .preview(let link):
            manager.openFilePaneLink(link, in: tab.id) { [weak self] in self?.fileLinkOpener.handle($0) }
        }
    }

    /// 只更新 Tab 列、狀態列與窗格標題列的狀態，不重新排版終端機，也不移動焦點。
    ///
    /// claude 等你／忙碌切換不會改變子代理計數，不會走 `reload()`；
    /// 但狀態（WAIT／RUN）要在各處同步變，所以這裡要一起更新。
    func reloadAttentionMarks() {
        guard let workspace = manager.selectedWorkspace else { return }
        reloadTabStrip(for: workspace)
        guard !isShowingBotChat, let tab = workspace.selectedTab else { return }
        reloadStatusBar(for: workspace, activeTab: tab)
        if !isChromeHidden {
            terminalArea.refreshHeaders(paneHeaders(of: tab, in: workspace), activePane: tab.activePaneID)
        }
    }

    /// 目前選取的 Workspace 的終端機被 GitLab 清單、Git 歷史或審閱畫面蓋住；選單、焦點與「正在看」都以它為準。
    var isTerminalCovered: Bool {
        if hasWindowCover { return true }
        guard let workspaceID = manager.selectedWorkspace?.id else { return false }
        return gitHistoryWorkspaces.contains(workspaceID) || tasks?.task(forWorkspace: workspaceID)?.state == .reviewing
    }

    /// 蓋住或露出終端機（開關 Git 歷史、進出審閱、切到狀態不同的 Workspace）時請 manager 重算提示，
    /// 重新露出來的作用中終端機的提示當場算看過。
    private func reportCoverageChange() {
        let covered = isTerminalCovered
        guard covered != reportedTerminalCovered else { return }
        reportedTerminalCovered = covered
        manager.terminalCoverageDidChange()
    }

    /// 終端機區域的大小，調整分隔線時用來把點數換算成比例。
    var terminalAreaBounds: CGRect { terminalArea.terminalBounds }

    // MARK: - Git 歷史

    /// 目前選取的 Workspace 是否開著 Git 歷史檢視。
    var isShowingGitHistory: Bool {
        manager.selectedWorkspace.map { gitHistoryWorkspaces.contains($0.id) } ?? false
    }

    func toggleGitHistory() {
        setGitHistoryVisible(!isShowingGitHistory)
    }

    /// Git 歷史看得到（沒有被我的單蓋住），⌘F 由它的輸入框接。
    var canSearchGitHistory: Bool { isShowingGitHistory && !hasWindowCover }

    func searchGitHistory() {
        gitHistory.beginSearch()
    }

    /// 開啟時每次都重新讀取 repo；關閉時取消進行中的查詢並把焦點還給終端機。
    func setGitHistoryVisible(_ visible: Bool) {
        guard let workspaceID = manager.selectedWorkspace?.id, visible != isShowingGitHistory else { return }
        if visible {
            // 審閱與 Git 歷史互斥：開 Git 歷史時任務回到進行中。
            // 先記下 Git 歷史再離開審閱，終端機從頭到尾都被蓋住，中間不會有一刻被當成露出來而清掉提示。
            gitHistoryWorkspaces.insert(workspaceID)
            if let task = tasks?.task(forWorkspace: workspaceID), task.state == .reviewing {
                tasks?.resumeWork(task.id)
            }
        } else {
            gitHistoryWorkspaces.remove(workspaceID)
        }
        reload()
        if visible, !hasWindowCover {
            gitHistory.focusCommitList()
        } else {
            focusActiveTerminal(force: true)
        }
    }

    private func reloadGitHistory() {
        let workspace = manager.selectedWorkspace
        let visible = isShowingGitHistory
        // GitLab 開著時底下一律隱藏，底下按鈕的快捷鍵（⌘R、⌥⌘B）才不會先吃到按鍵。
        gitHistory.view.isHidden = !visible || isShowingGitLab
        terminalChrome?.isHidden = visible || isShowingGitLab
        if visible, let workspace, gitHistoryLoadedWorkspaceID != workspace.id {
            gitHistoryLoadedWorkspaceID = workspace.id
            // 跟狀態列與 Sidebar 的 branch 一樣讀作用中終端機所在的目錄；cd 進哪個 repo 就看哪個 repo。
            gitHistory.show(directory: activeDirectory(in: workspace, tab: workspace.selectedTab))
            // 從 Sidebar 用鍵盤切換 Workspace 時不搶焦點，跟終端機的規則一樣；GitLab 開著時也不搶。
            if !isShowingGitLab, let window = view.window,
               (window.firstResponder as? NSView)?.isDescendant(of: terminalArea) ?? true {
                gitHistory.focusCommitList()
            }
        } else if !visible, gitHistoryLoadedWorkspaceID != nil {
            gitHistoryLoadedWorkspaceID = nil
            gitHistory.cancelRequests()
        }
        onGitHistoryVisibilityChange?()
    }

    // MARK: - GitLab

    func toggleGitLab() {
        setGitLabVisible(!isShowingGitLab)
    }

    /// 開啟時重新讀取清單並把焦點移到清單；關閉時取消進行中的請求，焦點還給露出來的畫面。
    func setGitLabVisible(_ visible: Bool) {
        guard visible != isShowingGitLab else { return }
        isShowingGitLab = visible
        if visible && isShowingBotChat { onBotChatCoveredByGitLab?() }
        gitLab.view.isHidden = !visible
        column?.isHidden = hasWindowCover
        reload()
        reportCoverageChange()
        if visible {
            gitLab.open()
            gitLab.focusList()
        } else {
            gitLab.close()
            if !hasWindowCover { focusUncoveredContent() }
        }
        onGitLabVisibilityChange?()
    }

    func showBotChat(_ chat: BotChatView) {
        guard !isShowingBotChat, let column else { return }
        view.layoutSubtreeIfNeeded()
        if botChat == nil {
            BotUI.embed(chat, in: view, safeTop: true)
            botChat = chat
        }
        // Inspector 展開或視窗縮放時，保留終端機原本的寬高，露出來才重新排版。
        frozenColumnSize = [
            column.widthAnchor.constraint(equalToConstant: column.bounds.width),
            column.heightAnchor.constraint(equalToConstant: column.bounds.height),
        ]
        NSLayoutConstraint.deactivate(flexibleColumnSize)
        NSLayoutConstraint.activate(frozenColumnSize)
        isShowingBotChat = true
        chat.isHidden = false
        column.isHidden = true
        setGitLabVisible(false)
        reload()
    }

    func hideBotChat(restoreFocus: Bool = true) {
        guard isShowingBotChat else { return }
        isShowingBotChat = false
        if let chat = botChat, let window = view.window,
           let responder = window.firstResponder as? NSView, responder.isDescendant(of: chat) {
            window.makeFirstResponder(nil)
        }
        botChat?.isHidden = true
        NSLayoutConstraint.deactivate(frozenColumnSize)
        frozenColumnSize.removeAll()
        NSLayoutConstraint.activate(flexibleColumnSize)
        column?.isHidden = hasWindowCover
        reload()
        if restoreFocus && !hasWindowCover { focusUncoveredContent() }
    }

    /// 關掉 GitLab 後焦點不能留在隱藏的清單上：底下是審閱或 Git 歷史就交給它，否則交給作用中終端機。
    private func focusUncoveredContent() {
        if !review.view.isHidden {
            review.focus()
        } else if !gitHistory.view.isHidden {
            gitHistory.focusCommitList()
        } else {
            focusActiveTerminal(force: true)
        }
    }

    // MARK: - 狀態列

    /// 左側：作用中終端機的狀態欄位與標題。右側：放大提示、branch、目錄、重新啟動按鈕，以細線分段。
    private func makeStatusBar() -> NSView {
        branchIcon.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
        branchIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
        branchIcon.contentTintColor = .secondaryLabelColor
        branchIcon.setAccessibilityElement(false)
        branchGroup.spacing = Spacing.hairline
        branchGroup.setAccessibilityElement(true)
        branchGroup.setAccessibilityRole(.staticText)

        statusTerminalLabel.font = Typography.text
        statusTerminalLabel.textColor = .labelColor
        statusTerminalLabel.lineBreakMode = .byTruncatingTail
        zoomLabel.font = Typography.text
        zoomLabel.textColor = .secondaryLabelColor
        branchLabel.lineBreakMode = .byTruncatingTail
        // 視窗變窄時依序讓出空間：目錄 → 終端機標題 → branch。
        pathLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        statusTerminalLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 無邊框文字按鈕，高度與文字相同；有邊框的按鈕會把狀態列撐高。
        restartAllButton.isBordered = false
        restartAllButton.font = Typography.text
        restartAllButton.contentTintColor = TechAccent.text

        // 狀態欄位的符號有 4pt 內距，往左移同樣距離，讓符號對齊 12pt 的內容起點。
        let leading = NSStackView(views: [statusBadge, statusTerminalLabel])
        leading.spacing = Spacing.tight
        statusSegments.spacing = Spacing.small
        let bar = ChromeStatusBar(views: [leading, NSView(), statusSegments])
        bar.spacing = Spacing.small
        bar.edgeInsets = NSEdgeInsets(
            top: 0, left: Spacing.gutter - Spacing.tight, bottom: 0, right: Spacing.gutter)
        // 固定高度：狀態列內容變動（例如出現重新啟動按鈕）時，終端機不會跟著重新調整大小。
        bar.heightAnchor.constraint(equalToConstant: Self.statusBarHeight).isActive = true
        return bar
    }

    private static let statusBarHeight: CGFloat = 24

    private static func separator() -> NSView {
        let rule = ChromeRuleView()
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return rule
    }

    /// 任務審閱中就顯示審閱畫面：終端機只是隱藏（不 resize，agent 繼續執行）；審閱優先，Git 歷史跟著關閉。
    private func reloadReview(for workspace: WorkspaceModel?) {
        let task = workspace.flatMap { tasks?.task(forWorkspace: $0.id) }
        let isReviewing = task?.state == .reviewing
        if isReviewing, let workspace, gitHistoryWorkspaces.contains(workspace.id) {
            gitHistoryWorkspaces.remove(workspace.id)
            reloadGitHistory()
        }
        // GitLab 開著時審閱畫面也隱藏：「貼到 {agent}」的 ⌘↩ 不能在看不到的地方把意見送出去。
        review.view.isHidden = !isReviewing || isShowingGitLab
        terminalChrome?.isHidden = isShowingGitHistory || isReviewing || isShowingGitLab
        if isReviewing, let task, let tasks, reviewLoadedTaskID != task.id {
            reviewLoadedTaskID = task.id
            review.load(task, from: tasks)
            // 切到正在審閱的 Workspace 時，GitLab 開著就不搶焦點。
            if !isShowingGitLab { review.focus() }
        } else if isReviewing {
            review.refreshBrief()
        } else if !isReviewing, reviewLoadedTaskID != nil {
            reviewLoadedTaskID = nil
            review.cancelRequests()
        }
    }

    /// Focus Mode 時與 Tab 列一樣隱藏；但審閱畫面在 Focus Mode 照樣顯示，審閱中要留著任務列，
    /// 生命週期按鈕（繼續修改、合併…）才不會從畫面上消失。
    private func reloadTaskBar(for workspace: WorkspaceModel?) {
        guard let workspace, let task = tasks?.task(forWorkspace: workspace.id),
              !isChromeHidden || task.state == .reviewing else {
            taskBar.isHidden = true
            taskBarTaskID = nil
            return
        }
        taskBarTaskID = task.id
        taskBar.update(task, context: TaskBarContext(
            unpastedComments: reviewComments.comments(for: task.id).count, agentStatus: taskAgentPaneStatus(task),
            checkSummary: taskCheckSummary(task.id), worktreeTabAgents: taskWorktreeTabAgents(task),
            botStatus: botTaskStatus?(task.id)))
        taskBar.isHidden = false
    }

    /// agent 的狀態每一輪都可能變，只更新任務列（與審閱中簡報面板的經過時間），不動終端機排版與焦點。
    func refreshTaskBar() {
        guard !isShowingBotChat else { return }
        reloadTaskBar(for: manager.selectedWorkspace)
        if reviewLoadedTaskID != nil { review.refreshBrief() }
    }

    private func setChrome(tabStripVisible: Bool, statusBarVisible: Bool) {
        tabStrip.isHidden = !tabStripVisible
        guard !isShowingBotChat else { return }
        statusBar.isHidden = !statusBarVisible
        statusBarSeparator.isHidden = !statusBarVisible
    }

    private func reloadStatusBar(for workspace: WorkspaceModel, activeTab: TerminalTabModel?) {
        let activeSession = activeTab.flatMap { $0.paneSessions[$0.activePaneID] }
        let status = activeSession.map { manager.status(of: $0, in: workspace.id) }
        statusBadge.status = status
        let title = activeTab.map { manager.tabTitle($0, in: workspace) } ?? ""
        statusTerminalLabel.stringValue = title
        statusTerminalLabel.setAccessibilityLabel(status.map { "\(title)，\($0.spokenName)" })

        let directory = activeDirectory(in: workspace, tab: activeTab)
        let branch = branches.branch(for: directory)
        branchLabel.stringValue = branch ?? ""
        branchGroup.setAccessibilityLabel(branch.map { "Branch：\($0)" })
        // ssh 窗格的本機目錄與 Branch 不代表遠端，改顯示連線目標。
        let sshDestination = activeSession.flatMap { manager.liveSession($0) }?.sshCommand?.destination
        let path = sshDestination.map { "SSH \($0)" } ?? (directory as NSString).abbreviatingWithTildeInPath
        pathLabel.stringValue = path
        pathLabel.toolTip = path
        let hasStoppedSessions = workspace.tabs.contains { tab in
            tab.paneSessions.values.contains { manager.liveSession($0) == nil }
        }

        var segments: [NSView] = []
        if activeTab?.zoomedPaneID != nil || activeTab?.isFilePaneZoomed == true { segments.append(zoomLabel) }
        if branch != nil, sshDestination == nil { segments.append(branchGroup) }
        segments.append(pathLabel)
        if hasStoppedSessions { segments.append(restartAllButton) }
        setStatusSegments(segments)
    }

    /// 區段之間放細分隔線；內容沒變時不重建，避免狀態列在每次重繪時閃動。
    private func setStatusSegments(_ segments: [NSView]) {
        let current = statusSegments.arrangedSubviews.filter { !($0 is ChromeRuleView) }
        guard current != segments else { return }
        statusSegments.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, segment) in segments.enumerated() {
            if index > 0 { statusSegments.addArrangedSubview(Rule.vertical()) }
            statusSegments.addArrangedSubview(segment)
        }
    }

    private func reloadTabStrip(for workspace: WorkspaceModel) {
        // 一律顯示，方便看出目前的 Tab 並用 ＋ 新增；Focus Mode 下只有一個 Tab 時才隱藏。
        // Git 歷史或審閱畫面蓋住終端機時一起隱藏，Tab 在標題列不會被它們蓋住，要自己收起來。
        setChrome(
            tabStripVisible: !(isChromeHidden && workspace.tabs.count < 2) && !isTerminalCovered,
            statusBarVisible: !isChromeHidden)
        let items = workspace.tabs.map { tab in
            TabStripView.Item(
                id: tab.id, title: manager.tabTitle(tab, in: workspace),
                status: manager.status(of: tab, in: workspace.id))
        }
        tabStrip.update(items: items, selectedID: workspace.selectedTab?.id)
    }

    // MARK: - 私有輔助

    private func activeSession(of tab: TerminalTabModel?) -> TerminalSession? {
        tab.flatMap { $0.paneSessions[$0.activePaneID] }.flatMap(manager.liveSession)
    }

    private func paneContents(of tab: TerminalTabModel, in workspace: WorkspaceModel) -> [PaneID: PaneContent] {
        tab.paneSessions.mapValues { sessionID in
            if let session = manager.liveSession(sessionID) {
                return .live(sessionID, session)
            }
            return .stopped(workspace.sessions[sessionID])
        }
    }

    private func paneHeaders(of tab: TerminalTabModel, in workspace: WorkspaceModel) -> [PaneID: PaneHeader] {
        let canZoom = tab.canZoomPane
        let agents = codingAgents(of: tab)
        shownCodingAgents = agents
        return tab.paneSessions.reduce(into: [:]) { headers, entry in
            let (pane, sessionID) = entry
            let live = manager.liveSession(sessionID)
            let title = manager.terminalTitle(for: sessionID, in: workspace)
            headers[pane] = PaneHeader(
                title: agents[pane]?.headerTitle(from: title) ?? title,
                status: manager.status(of: sessionID, in: workspace.id),
                codingAgent: agents[pane],
                agentBadge: agents[pane].map(AgentMonitor.monitoredAgents.contains) == true ? agentBadge(sessionID) : nil,
                sshDestination: live?.sshCommand?.destination,
                directory: (directory(of: sessionID, in: workspace) as NSString).abbreviatingWithTildeInPath,
                isZoomed: tab.zoomedPaneID == pane,
                canZoom: canZoom)
        }
    }

    // MARK: - AI CLI 偵測

    /// 標題列目前顯示的 AI icon，用來判斷補查時是否需要重繪。
    private var shownCodingAgents: [PaneID: CodingAgent] = [:]
    private var codingAgentRefreshTimer: Timer?
    private static let codingAgentRefreshInterval: TimeInterval = 2

    private func codingAgents(of tab: TerminalTabModel) -> [PaneID: CodingAgent] {
        tab.paneSessions.compactMapValues { manager.liveSession($0)?.codingAgent }
    }

    /// AI CLI 通常會一直更新終端機標題，標題變更時就會重繪；
    /// 但從 AI 回到 Shell、或啟動後還沒改標題時不一定有事件，所以定時補查，只在結果改變時才重繪。
    func refreshCodingAgents() {
        guard !isChromeHidden, let tab = manager.selectedWorkspace?.selectedTab,
              codingAgents(of: tab) != shownCodingAgents
        else { return }
        reload()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard codingAgentRefreshTimer == nil else { return }
        let timer = Timer(timeInterval: Self.codingAgentRefreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCodingAgents() }
        }
        timer.tolerance = Self.codingAgentRefreshInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        codingAgentRefreshTimer = timer
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        codingAgentRefreshTimer?.invalidate()
        codingAgentRefreshTimer = nil
    }

    /// 「我的單」跟著作用中終端機的位置（spec 5.5）；相同的位置清單會略過，關著時只記下不判斷。
    /// ssh 窗格（連上了，或剛送出 ssh 還沒連上）的本機目錄不代表遠端的專案。
    private func reportIssueLocation() {
        guard let workspace = manager.selectedWorkspace else {
            gitLab.setLocation(IssueLocation(directory: nil, isSSHPane: false))
            return
        }
        gitLab.setLocation(issueLocation(for: workspace))
    }

    /// 某個 Workspace 在「我的單」眼中的位置：選取 Tab 的作用中窗格目錄，以及它是不是 SSH 窗格。
    /// 清單與標題列選單共用這個規則，選單說對到哪個 Workspace，切過去清單看到的就是同一個 repo。
    func issueLocation(for workspace: WorkspaceModel) -> IssueLocation {
        let tab = workspace.selectedTab
        let sessionID = tab.flatMap { $0.paneSessions[$0.activePaneID] }
        let isSSHPane = sessionID.map { manager.liveSession($0)?.sshCommand != nil || manager.launchedSSH[$0] != nil }
        return IssueLocation(directory: activeDirectory(in: workspace, tab: tab), isSSHPane: isSSHPane ?? false)
    }

    private func activeDirectory(in workspace: WorkspaceModel, tab: TerminalTabModel?) -> String {
        guard let tab, let sessionID = tab.paneSessions[tab.activePaneID] else { return workspace.workingDirectory }
        return directory(of: sessionID, in: workspace)
    }

    private func directory(of sessionID: SessionID, in workspace: WorkspaceModel) -> String {
        manager.liveSession(sessionID)?.workingDirectory
            ?? workspace.sessions[sessionID]?.lastWorkingDirectory
            ?? workspace.workingDirectory
    }

    private func showEmptyState(message: String, buttonTitle: String) {
        emptyStateLabel.stringValue = message
        emptyStateButton.title = buttonTitle
        emptyStateLabel.superview?.isHidden = false
        terminalArea.display(layout: nil, panes: [:], activePane: nil, isLive: { [manager] in
            manager.liveSession($0) != nil
        })
    }

    private func hideEmptyState() {
        emptyStateLabel.superview?.isHidden = true
    }

    @objc private func restartStoppedSessions() {
        guard let workspaceID = manager.selectedWorkspace?.id else { return }
        manager.restartStoppedSessions(in: workspaceID)
        focusActiveTerminal(force: true)
    }

    @objc private func emptyStateAction() {
        guard let window = view.window else { return }
        if let workspaceID = manager.selectedWorkspace?.id {
            manager.newTab(in: workspaceID)
            focusActiveTerminal(force: true)
        } else {
            WorkspaceActions.createWorkspace(manager: manager, window: window) { [weak self] in
                self?.focusActiveTerminal(force: true)
            }
        }
    }
}

// MARK: - 拖曳終端機到窗格旁或 Tab 列

extension WorkspaceContentViewController: TerminalDropHandling {
    func canDrop(_ transfer: TerminalTransfer, at destination: TerminalDropDestination) -> Bool {
        guard let workspaceID = manager.selectedWorkspace?.id else { return false }
        return manager.canMove(transfer, to: destination, in: workspaceID)
    }

    func drop(_ transfer: TerminalTransfer, at destination: TerminalDropDestination) -> Bool {
        guard let workspaceID = manager.selectedWorkspace?.id,
              manager.move(transfer, to: destination, in: workspaceID) else { return false }
        focusActiveTerminal(force: true)
        return true
    }
}

@MainActor
private final class TitlebarContentView: NSStackView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}
