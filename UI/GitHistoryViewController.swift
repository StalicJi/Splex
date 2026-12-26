import AppKit

/// 唯讀的 Git 歷史檢視，排成三張跟終端機窗格同樣子的卡片（`GitPaneCard`），彼此與邊緣留 8pt 間隙：
/// 左邊 `git log` 是依日期分組的 commit 日誌，右上 `commit <hash>` 是摘要，右下是「變更／檔案樹」分頁。
/// 日誌卡片與右側之間的間隙可以左右拖曳；日誌欄可以整欄收合（⌥⌘B），收合狀態記在 UserDefaults。
///
/// 不 checkout、不 commit，本機分支與工作目錄都不動。日誌卡片的標題列就是輸入框（`GitRefField`），打分支名稱或 commit 編號直接跳過去，
/// 下方展開 `GitBranchPicker`；入口有點標題列、清單有焦點時按 `b`、⌘F，點 commit 上的分支名稱也能切換。
/// 每次 `show(directory:)` 與按重新整理（⌘R）都重新讀取：先顯示本機現況，同時在背景 `git fetch` 跟遠端同步，
/// 同步完分支有變才再讀一次；連不上時留著本機資料，在日誌上方提示。不做自動輪詢，避免在背景跟 agent 搶 git 資源。
/// 按 Esc 交給 `onClose` 回到終端機。
@MainActor
final class GitHistoryViewController: NSViewController {
    var onClose: (() -> Void)?

    static let pageSize = 500
    /// 點擊 parent 但它還沒載入時，最多再往下載入這麼多筆。
    static let parentSearchLimit = 2_000
    /// 跳到還沒載入的 commit 時每次多讀一點；已經知道它在這個分支裡，不設上限。
    private static let jumpPageSize = 5_000
    /// 打字停這麼久才查 commit 編號。
    private static let searchDelay: UInt64 = 120_000_000
    /// 偏好的寬度；這條 constraint 的優先權低於 Sidebar 的保持優先權（見 `loadView`），視窗窄時日誌先讓位。
    static let defaultLogWidth: CGFloat = 440
    private static let minimumLogWidth: CGFloat = 240
    private static let minimumReviewWidth: CGFloat = 320
    private static let logCollapsedDefaultsKey = "SplexGitLogCollapsed"

    private let makeRepository: (String) -> GitRepository

    private var repository: GitRepository?
    private var refs: GitRefs?
    /// 目前檢視的 ref，給 `git log` 使用；預設 HEAD。
    private(set) var selectedRef = "HEAD"
    private var hasMoreCommits = false
    private var isLoadingMore = false
    private let recentRefs: GitRecentRefs

    /// 標題列的輸入框與它下方的清單。
    let refField = GitRefField()
    let branchPicker = GitBranchPicker()
    private var directory = ""
    private var commitSearch = GitCommitSearch.none
    /// 查詢還沒回來就按了 Return：找到第一個 commit 就跳過去。
    private var jumpsWhenFound = false
    /// 正在往下載入、要找的 commit。
    private var pendingJump: String?
    /// 已經選到、但下面還沒載入足夠內容可以捲到最上面的 commit；下一批載入後再捲一次。
    private var pendingTop: String?
    private lazy var refreshButton = GitPaneCard.iconButton(
        "arrow.clockwise", label: "重新整理", shortcut: "⌘R", target: self, action: #selector(refresh))
    private lazy var closeButton = GitPaneCard.iconButton(
        "xmark", label: "回到終端機", shortcut: "Esc", target: self, action: #selector(close))
    private lazy var logToggleButton = GitPaneCard.iconButton(
        "sidebar.left", label: "收合日誌欄", shortcut: "⌥⌘B", target: self, action: #selector(toggleLogCollapsed))
    private let commitList = GitCommitListView()
    private let listMessage = NSTextField(labelWithString: "")
    private let summary = GitCommitSummaryView()
    private let detailTabs = GitTabBar(titles: ["變更", "檔案樹"])
    private let detailContainer = NSView()
    private let changes = GitChangesPane()
    private let fileTree = GitFileTreePane()
    private var logCard: GitPaneCard?
    private var commitCard: GitPaneCard?
    /// 日誌卡片與右側卡片之間可拖曳的間隙；日誌欄寬度由 `logWidthConstraint` 控制。
    private let divider = GitDividerView()
    private var logWidthConstraint: NSLayoutConstraint?
    /// 收合時啟用：日誌欄寬度為 0（required，蓋過其他寬度 constraint）。
    private var logCollapsedConstraint: NSLayoutConstraint?
    private var dividerWidthConstraint: NSLayoutConstraint?
    private(set) var isLogCollapsed = UserDefaults.standard.bool(forKey: GitHistoryViewController.logCollapsedDefaultsKey)
    private let content = NSView()
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyStateButton = NSButton(title: "回到終端機", target: self, action: #selector(close))

    private var detailPanes: [NSView] { [changes.view, fileTree.view] }

    private let refsRequest = LatestRequest()
    private let logRequest = LatestRequest()
    private let searchRequest = LatestRequest()
    private let detailRequest = LatestRequest()
    private let fetchRequest = LatestRequest()
    /// 背景同步還在跑；這時按重新整理只重讀本機，不重複發出。
    private var isFetching = false
    /// 日誌上方的一列提示：連不上遠端時才出現。
    private let syncNotice = GitSyncNoticeView()

    init(
        makeRepository: @escaping (String) -> GitRepository = { GitCLIRepository(directory: $0) },
        recentRefs: GitRecentRefs = GitRecentRefs()
    ) {
        self.makeRepository = makeRepository
        self.recentRefs = recentRefs
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitHistoryViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        configureHeaderControls()
        listMessage.textColor = .secondaryLabelColor
        listMessage.alignment = .center
        listMessage.translatesAutoresizingMaskIntoConstraints = false
        commitList.scrollView.addSubview(listMessage)

        let logCard = GitPaneCard(
            title: "", leading: [refField], trailing: [refreshButton], content: makeLogContent())
        logCard.setAccessibilityLabel("git log")
        let commitCard = GitPaneCard(
            title: "commit", prefix: [logToggleButton], trailing: summary.headerButtons + [closeButton], content: summary.view)
        let changesCard = GitPaneCard(
            title: "", leading: [detailTabs], trailing: [changes.accessoryView], content: makeDetailContainer())
        changesCard.setAccessibilityLabel("變更")
        self.logCard = logCard
        self.commitCard = commitCard

        divider.onDrag = { [weak self] deltaX in self?.moveDivider(by: deltaX) }
        let gap = PaneCard.gap
        addChild(branchPicker)
        branchPicker.view.isHidden = true
        branchPicker.view.translatesAutoresizingMaskIntoConstraints = false
        logCard.addSubview(branchPicker.view)
        NSLayoutConstraint.activate([
            // 輸入框佔滿標題列剩下的寬度；中間的 spacer 兩側各有一個 stack 間距。
            refField.trailingAnchor.constraint(equalTo: refreshButton.leadingAnchor, constant: -Spacing.small * 2),
            refField.heightAnchor.constraint(equalToConstant: GitPaneCard.headerHeight),
            branchPicker.view.topAnchor.constraint(equalTo: logCard.header.bottomAnchor),
            branchPicker.view.leadingAnchor.constraint(equalTo: logCard.leadingAnchor),
            branchPicker.view.trailingAnchor.constraint(equalTo: logCard.trailingAnchor),
            branchPicker.view.bottomAnchor.constraint(lessThanOrEqualTo: logCard.bottomAnchor),
        ])
        // 大區塊都用明確的 constraint 排版：NSStackView 的對齊不會把內容拉滿，巢狀分割時會被壓成一小條。
        for subview in [logCard, divider, commitCard, changesCard] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(subview)
        }
        // 寬度相關的優先權都低於視窗維持大小的 500，Git 畫面不會把主視窗撐大（曾經多撐出 16pt）。
        // 偏好寬度只有 260，低於 Sidebar 的保持優先權（270）：Git 畫面沒顯示時也在排版，曾把 Sidebar 從 240 擠成 226。
        // 視窗太窄時日誌欄先縮（最小寬度 495），審閱區的最小寬度（495）一樣保留。
        let logWidth = logCard.widthAnchor.constraint(equalToConstant: Self.defaultLogWidth)
        logWidth.priority = .defaultLow + 10
        logWidthConstraint = logWidth
        logCollapsedConstraint = logCard.widthAnchor.constraint(equalToConstant: 0)
        let dividerWidth = divider.widthAnchor.constraint(equalToConstant: GitDividerView.thickness)
        dividerWidthConstraint = dividerWidth
        // 卡片內容的高度由內容決定（commit 摘要）；被拉高時不能用高 hugging 把視窗縮矮。
        summary.view.setHuggingPriority(.defaultHigh, for: .vertical)
        NSLayoutConstraint.activate([
            logCard.topAnchor.constraint(equalTo: content.topAnchor, constant: gap),
            logCard.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: gap),
            logCard.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -gap),
            logCard.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumLogWidth)
                .withPriority(.windowSizeStayPut - 5),
            logWidth,
            divider.topAnchor.constraint(equalTo: content.topAnchor, constant: gap),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -gap),
            divider.leadingAnchor.constraint(equalTo: logCard.trailingAnchor),
            dividerWidth,
            commitCard.topAnchor.constraint(equalTo: content.topAnchor, constant: gap),
            commitCard.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            commitCard.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -gap),
            commitCard.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumReviewWidth)
                .withPriority(.windowSizeStayPut - 5),
            changesCard.topAnchor.constraint(equalTo: commitCard.bottomAnchor, constant: gap),
            changesCard.leadingAnchor.constraint(equalTo: commitCard.leadingAnchor),
            changesCard.trailingAnchor.constraint(equalTo: commitCard.trailingAnchor),
            changesCard.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -gap),
        ])

        emptyStateLabel.alignment = .center
        emptyStateLabel.textColor = .secondaryLabelColor
        emptyStateButton.bezelStyle = .rounded
        let emptyState = NSStackView(views: [emptyStateLabel, emptyStateButton])
        emptyState.orientation = .vertical
        emptyState.spacing = Spacing.small
        emptyState.isHidden = true

        let container = OpaqueBackgroundView()
        for subview in [content, emptyState] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -Spacing.section * 2),
            listMessage.centerXAnchor.constraint(equalTo: commitList.scrollView.centerXAnchor),
            listMessage.centerYAnchor.constraint(equalTo: commitList.scrollView.centerYAnchor),
        ])
        view = container

        commitList.onSelect = { [weak self] commit in self?.loadDetail(of: commit) }
        commitList.onNeedsMore = { [weak self] in self?.loadMoreCommits() }
        commitList.onSelectRef = { [weak self] decoration in self?.viewRef(decoration) }
        commitList.onOpenBranchPicker = { [weak self] in self?.beginSearch() }
        summary.onSelectParent = { [weak self] sha in self?.jump(toCommit: sha) }
        summary.onSelectRef = { [weak self] decoration in self?.viewRef(decoration) }
        applyLogCollapsed()
        updateBranchControls()
    }

    private func configureHeaderControls() {
        refField.onBegin = { [weak self] in self?.beginSearch() }
        refField.onChange = { [weak self] _ in self?.searchTextChanged() }
        refField.onMove = { [weak self] step in self?.branchPicker.moveSelection(by: step) }
        refField.onSubmit = { [weak self] in self?.submitSearch() }
        refField.onCancel = { [weak self] in
            self?.endSearch()
            self?.focusCommitList()
        }
        refField.onLoseFocus = { [weak self] in self?.endSearch() }
        branchPicker.onChoose = { [weak self] item in self?.choose(item) }
        refreshButton.keyEquivalent = "r"
        refreshButton.keyEquivalentModifierMask = .command
        logToggleButton.keyEquivalent = "b"
        logToggleButton.keyEquivalentModifierMask = [.command, .option]
    }

    /// 日誌卡片的內容：同步提示在上（平時隱藏、不佔高度），commit 清單佔滿其餘空間。
    private func makeLogContent() -> NSView {
        let scroll = commitList.scrollView
        let wrapper = NSView()
        for subview in [syncNotice, scroll] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            syncNotice.topAnchor.constraint(equalTo: wrapper.topAnchor),
            syncNotice.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            syncNotice.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: syncNotice.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
        ])
        return wrapper
    }

    private func applyFileListBackground(in view: NSView) {
        if let scroll = view as? NSScrollView, let outline = scroll.documentView as? NSOutlineView {
            outline.backgroundColor = MainWindowSurface.gitFileList
            scroll.backgroundColor = MainWindowSurface.gitFileList
            return
        }
        view.subviews.forEach { applyFileListBackground(in: $0) }
    }

    /// 「變更」與「檔案樹」兩個分頁都貼滿容器，切換時只改 isHidden；不用 NSTabView，它的 autoresizing 會和外層的排版衝突。
    private func makeDetailContainer() -> NSView {
        detailTabs.onSelect = { [weak self] index in self?.selectDetailTab(index) }
        detailTabs.setAccessibilityLabel("Commit 詳情分頁")
        for (index, pane) in detailPanes.enumerated() {
            applyFileListBackground(in: pane)
            pane.translatesAutoresizingMaskIntoConstraints = false
            pane.isHidden = index != 0
            detailContainer.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: detailContainer.topAnchor),
                pane.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
                pane.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
            ])
        }
        let separator = Self.separator()
        let wrapper = NSView()
        for subview in [separator, detailContainer] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: wrapper.topAnchor),
            separator.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: separator.bottomAnchor),
            detailContainer.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
        ])
        return wrapper
    }

    // MARK: - 收合日誌欄

    @objc func toggleLogCollapsed() {
        isLogCollapsed.toggle()
        UserDefaults.standard.set(isLogCollapsed, forKey: Self.logCollapsedDefaultsKey)
        applyLogCollapsed()
        if !isLogCollapsed { focusCommitList() }
    }

    /// 收合時日誌卡片與間隙寬度歸零並隱藏；展開時回到收合前的寬度（寬度 constraint 一直保留著）。
    /// 收合按鈕在 commit 卡片標題列的最左邊，收合後仍然看得到。
    private func applyLogCollapsed() {
        // 傳統捲軸（系統「顯示捲軸」為自動又接著滑鼠、或設成永遠）會在 clip view 右側保留捲軸寬度，
        // 這條 autoresizing constraint 是 required，日誌欄寬度壓不到 0（曾留下 17pt 空白）；收合時先拿掉捲軸。
        commitList.scrollView.hasVerticalScroller = !isLogCollapsed
        logCollapsedConstraint?.isActive = isLogCollapsed
        dividerWidthConstraint?.constant = isLogCollapsed ? 0 : GitDividerView.thickness
        commitList.scrollView.isHidden = isLogCollapsed
        logCard?.isHidden = isLogCollapsed
        divider.isHidden = isLogCollapsed
        logToggleButton.contentTintColor = isLogCollapsed ? .secondaryLabelColor : .labelColor
        let title = isLogCollapsed ? "展開日誌欄（⌥⌘B）" : "收合日誌欄（⌥⌘B）"
        logToggleButton.toolTip = title
        logToggleButton.setAccessibilityLabel(title)
    }

    /// 拖曳間隙調整日誌欄寬度，限制在兩邊的最小寬度之間。
    private func moveDivider(by deltaX: CGFloat) {
        guard let logWidthConstraint, let logCard else { return }
        let total = content.bounds.width - GitDividerView.thickness - PaneCard.gap * 2
        guard total > Self.minimumLogWidth + Self.minimumReviewWidth else { return }
        logWidthConstraint.constant = min(max(logCard.frame.width + deltaX, Self.minimumLogWidth),
                                          total - Self.minimumReviewWidth)
    }

    /// 進入 Git 模式或切換到另一個 Workspace 時呼叫：重新讀取 repo、回到 HEAD 的歷史。
    func show(directory: String) {
        _ = view  // loadViewIfNeeded() 需要 macOS 14。
        endSearch()
        repository = makeRepository(directory)
        selectedRef = "HEAD"
        refs = nil
        self.directory = directory
        updateBranchControls()
        reload(keepingSelection: nil)
        // 換了 repo：上一個 repo 的同步與提示都作廢。
        cancelFetch()
        syncNotice.show(nil)
        fetchRemotes()
    }

    /// 離開 Git 模式時取消所有進行中的查詢與背景同步。
    func cancelRequests() {
        cancelQueries()
        cancelFetch()
    }

    private func cancelFetch() {
        fetchRequest.cancel()
        isFetching = false
    }

    /// 取消讀取本機資料的查詢；背景同步不受影響。
    private func cancelQueries() {
        refsRequest.cancel()
        logRequest.cancel()
        detailRequest.cancel()
        searchRequest.cancel()
        isLoadingMore = false
        pendingJump = nil
        pendingTop = nil
        updateBranchControls()
    }

    /// 測試用：目前選取的 commit。
    var selectedCommit: GitCommit? { commitList.selectedCommit }

    /// 讓 commit 清單取得鍵盤焦點，進入 Git 模式後可以直接用上下鍵瀏覽。
    func focusCommitList() {
        guard !isLogCollapsed else { return }
        view.window?.makeFirstResponder(commitList.table)
    }

    // MARK: - 讀取

    @objc private func refresh() {
        reload(keepingSelection: commitList.selectedCommit?.sha)
        fetchRemotes()
    }

    /// 在背景跟遠端同步，完成後分支有變（遠端分支前進、新增、刪除，或本機分支落後數不同）才重讀；
    /// 沒變就不動畫面，不打斷正在看的內容。失敗時留著本機資料，只顯示提示。
    private func fetchRemotes() {
        guard let repository, !isFetching else { return }
        isFetching = true
        fetchRequest.start({
            try await repository.fetch()
            return try await repository.refs()
        }) { [weak self] result in
            guard let self else { return }
            self.isFetching = false
            switch result {
            case .success(let refs):
                self.syncNotice.show(nil)
                guard refs != self.refs else { return }
                // 重讀會取消進行中的查詢；正在往下找的 commit 留著，讀完接著找。
                let jump = self.pendingJump
                self.reload(keepingSelection: self.commitList.selectedCommit?.sha)
                self.pendingJump = jump
                self.updateBranchControls()
            case .failure(let error):
                // 不是 repo、找不到 git 時整頁已經顯示原因。
                guard case .commandFailed(let stderr) = error as? GitError else { return }
                self.syncNotice.show(stderr)
            }
        }
    }

    private func reload(keepingSelection sha: String?) {
        guard let repository else { return }
        cancelQueries()
        showContent()
        setListMessage("讀取中…")
        refsRequest.start({ try await repository.refs() }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let refs):
                self.refs = refs
                // 重新整理時保留原本檢視的分支、tag 或 commit；分支已被刪除就回到 HEAD。
                if self.selectedRef.hasPrefix("refs/"), !self.selectedRef.hasPrefix("refs/tags/"),
                   !refs.branches.contains(where: { $0.refName == self.selectedRef }) {
                    self.selectedRef = "HEAD"
                }
                self.directory = refs.topLevel
                self.updateBranchControls()
                if self.refField.isEditing { self.searchTextChanged() }
                self.loadCommits(keepingSelection: sha)
            case .failure(let error):
                self.showEmptyState(GitStyle.message(for: error))
            }
        }
    }

    private func loadCommits(keepingSelection sha: String?) {
        guard let repository else { return }
        if selectedRef == "HEAD", case .unborn = refs?.head {
            commitList.setCommits([])
            showDetailMessage("")
            setListMessage("這個分支還沒有 commit。")
            return
        }
        let ref = selectedRef
        hasMoreCommits = false
        // 換掉進行中的分頁請求，它的完成通知不會再來。
        isLoadingMore = false
        logRequest.start({ try await repository.log(ref: ref, skip: 0, limit: Self.pageSize) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let commits):
                self.hasMoreCommits = commits.count == Self.pageSize
                self.commitList.setCommits(commits)
                self.setListMessage(commits.isEmpty ? "這個分支還沒有 commit。" : nil)
                if self.continuePendingJump() { return }
                if let sha, self.commitList.select(sha: sha) { return }
                if commits.isEmpty {
                    self.showDetailMessage("")
                } else {
                    self.commitList.select(sha: commits[0].sha)
                }
            case .failure(let error):
                self.commitList.setCommits([])
                self.setListMessage(GitStyle.message(for: error))
                self.showDetailMessage("")
                self.cancelPendingJump()
            }
        }
    }

    /// 分頁載入：捲到接近底部時呼叫；`completion` 回傳是否成功載入新的一批。
    private func loadMoreCommits(completion: ((Bool) -> Void)? = nil) {
        guard let repository, hasMoreCommits, !isLoadingMore else {
            completion?(false)
            return
        }
        isLoadingMore = true
        let ref = selectedRef
        let skip = commitList.commits.count
        let limit = pendingJump == nil ? Self.pageSize : Self.jumpPageSize
        logRequest.start({ try await repository.log(ref: ref, skip: skip, limit: limit) }) { [weak self] result in
            guard let self else { return }
            self.isLoadingMore = false
            switch result {
            case .success(let commits):
                self.hasMoreCommits = commits.count == limit
                self.commitList.appendCommits(commits)
                completion?(!commits.isEmpty)
                if let sha = self.pendingTop, self.commitList.selectedCommit?.sha == sha { self.showSelectionAtTop() }
                self.continuePendingJump()
            case .failure:
                self.hasMoreCommits = false
                completion?(false)
                if self.pendingJump != nil { NSSound.beep() }
                self.cancelPendingJump()
            }
        }
    }

    /// 點擊 parent：已載入就直接選取；還沒載入就繼續往下載，最多 `parentSearchLimit` 筆。
    private func jump(toCommit sha: String, searched: Int = 0) {
        if commitList.select(sha: sha) {
            focusCommitList()
            return
        }
        guard searched < Self.parentSearchLimit else {
            NSSound.beep()
            return
        }
        loadMoreCommits { [weak self] loaded in
            guard loaded else {
                NSSound.beep()
                return
            }
            self?.jump(toCommit: sha, searched: searched + Self.pageSize)
        }
    }

    private func loadDetail(of commit: GitCommit?) {
        guard let repository, let commit else {
            detailRequest.cancel()
            showDetailMessage("")
            return
        }
        summary.showMessage("讀取中…")
        changes.showMessage("讀取中…")
        commitCard?.title = "commit \(commit.shortSHA)"
        detailTabs.setCount(nil, at: 0)
        fileTree.show(sha: commit.sha, repository: repository)
        if detailTabs.selectedIndex == 1 { fileTree.loadIfNeeded() }
        detailRequest.start({ try await repository.commitDetail(sha: commit.sha) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let detail):
                self.summary.show(detail)
                self.changes.show(GitCommitChanges(detail: detail, repository: repository))
                self.detailTabs.setCount(detail.changes.count, at: 0)
            case .failure(let error):
                let message = GitStyle.message(for: error)
                self.summary.showMessage(message)
                self.changes.showMessage(message)
            }
        }
    }

    // MARK: - 分支

    /// 日誌卡片標題列：平時寫目前檢視的分支（沒有分支包含的 commit 寫 `commit <短 SHA>`），往下找 commit 時加上進度。
    private func updateBranchControls() {
        let name = displayName(of: selectedRef)
        let title = isViewingCommit ? name : "⎇ \(name)"
        let progress = pendingJump.map { " · 正在找 \($0.prefix(7))…（Esc 取消）" } ?? ""
        refField.setTitle(title + progress, spokenName: "檢視的分支：\(name)\(progress)")
        refField.toolTip = "切換分支或跳到 commit（b、⌘F）\n\((directory as NSString).abbreviatingWithTildeInPath)"
    }

    /// 檢視的是單獨一個 commit（沒有分支包含它），`selectedRef` 是完整 SHA。
    private var isViewingCommit: Bool {
        selectedRef != "HEAD" && !selectedRef.hasPrefix("refs/")
    }

    /// 顯示用的名稱：HEAD 寫目前 checkout 的分支（detached 時寫短 SHA），其他去掉 `refs/...` 前綴。
    private func displayName(of ref: String) -> String {
        if ref == "HEAD" {
            return switch refs?.head {
            case .branch(let name), .unborn(let name): name
            case .detached(let sha): "detached \(sha.prefix(7))"
            case nil: "HEAD"
            }
        }
        for prefix in ["refs/heads/", "refs/remotes/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        if ref.hasPrefix("refs/tags/") { return "tag: \(ref.dropFirst("refs/tags/".count))" }
        return "commit \(ref.prefix(7))"
    }

    // MARK: - 搜尋分支與 commit

    /// 標題列變成輸入框並展開清單。還沒讀到 refs 時不開；日誌欄收合時先展開。
    func beginSearch() {
        guard refs != nil else { return }
        if isLogCollapsed { toggleLogCollapsed() }
        guard !refField.isEditing else {
            refField.beginEditing()
            return
        }
        refField.beginEditing()
        branchPicker.resetSelection()
        branchPicker.view.isHidden = false
        searchTextChanged()
    }

    private func endSearch() {
        searchRequest.cancel()
        commitSearch = .none
        jumpsWhenFound = false
        branchPicker.view.isHidden = true
        refField.endEditing()
    }

    private func searchTextChanged() {
        jumpsWhenFound = false
        let text = refField.textField.stringValue.trimmingCharacters(in: .whitespaces)
        guard let repository, GitCommitMatch.looksLikeSHA(text) else {
            searchRequest.cancel()
            commitSearch = .none
            updateSearchList()
            return
        }
        commitSearch = .searching
        updateSearchList()
        searchRequest.start({
            try await Task.sleep(nanoseconds: Self.searchDelay)
            return try await repository.commits(matching: text)
        }) { [weak self] result in
            guard let self else { return }
            let matches = (try? result.get()) ?? []
            self.commitSearch = .found(matches)
            self.updateSearchList()
            if self.jumpsWhenFound {
                self.jumpsWhenFound = false
                self.submitSearch()
            }
        }
    }

    private func updateSearchList() {
        let text = refField.textField.stringValue
        branchPicker.show(GitBranchPickerModel(
            refs: refs, selectedRef: selectedRef, recent: refs.map { recentRefs.refs(in: $0.topLevel) } ?? [],
            filter: text, commits: commitSearch), query: text)
    }

    /// Return：選清單上的列；還在查編號、清單也沒有別的可選時，記下來等結果。
    private func submitSearch() {
        if branchPicker.chooseSelected() { return }
        if commitSearch == .searching {
            jumpsWhenFound = true
        } else {
            NSSound.beep()
        }
    }

    private func choose(_ item: GitBranchPickerModel.Item) {
        endSearch()
        if let match = item.commit {
            jump(to: match)
        } else {
            viewRef(item.refName)
        }
        focusCommitList()
    }

    /// 跳到用編號找到的 commit：在目前檢視的歷史裡就留在原地選取（還沒載入就往下讀），
    /// 不在就切到包含它的分支（HEAD、本機、遠端的順序），沒有分支包含就從它自己往回檢視。
    private func jump(to match: GitCommitMatch) {
        let sha = match.commit.sha
        pendingTop = nil
        if commitList.select(sha: sha) {
            showSelectionAtTop()
            return
        }
        if match.containingRefs.contains(selectedRef) {
            pendingJump = sha
            continuePendingJump()
            updateBranchControls()
            return
        }
        let target = match.containingRefs.first { !$0.hasPrefix("refs/tags/") }
        viewRef(target ?? sha, selecting: sha)
    }

    /// 要找的 commit 已載入就選取；還沒就載入下一批，載入完會再呼叫一次。找到時回傳 true。
    @discardableResult
    private func continuePendingJump() -> Bool {
        guard let sha = pendingJump else { return false }
        if commitList.select(sha: sha) {
            cancelPendingJump()
            showSelectionAtTop()
            return true
        }
        if hasMoreCommits {
            // 已經在載入時不會重複發出，等那一批回來。
            loadMoreCommits()
        } else {
            NSSound.beep()
            cancelPendingJump()
        }
        return false
    }

    /// 跳過去的 commit 放在日誌最上面，往下看就是它之前的歷史（使用者 2026-11-24 決定）。
    /// 它剛好在已載入的最後面時，先載入下一批再捲。
    private func showSelectionAtTop() {
        pendingTop = nil
        if !commitList.scrollSelectionToTop(), hasMoreCommits {
            pendingTop = commitList.selectedCommit?.sha
            loadMoreCommits()
        }
    }

    private func cancelPendingJump() {
        pendingJump = nil
        updateBranchControls()
    }

    /// 點了 commit 上的分支或 tag：HEAD 所在的分支就是回到 HEAD，其他切到那個 ref。
    private func viewRef(_ decoration: GitDecoration) {
        if decoration.isHead || decoration.kind == .detachedHead {
            viewRef("HEAD")
        } else if decoration.kind == .localBranch, case .branch(decoration.name) = refs?.head {
            viewRef("HEAD")
        } else {
            viewRef(decoration.refName)
        }
    }

    /// 切換檢視的 ref，記到「最近檢視」（單獨的 commit 不記），重新讀日誌；`sha` 是讀到後要選取的 commit。
    func viewRef(_ ref: String, selecting sha: String? = nil) {
        guard ref != selectedRef else { return }
        selectedRef = ref
        pendingJump = sha
        pendingTop = nil
        if let topLevel = refs?.topLevel, !isViewingCommit { recentRefs.record(ref, in: topLevel) }
        updateBranchControls()
        commitList.setCommits([])
        setListMessage("讀取中…")
        loadCommits(keepingSelection: nil)
    }

    // MARK: - 分頁

    /// 0：變更，1：檔案樹。範圍與 diff 模式切換只屬於變更分頁。
    private func selectDetailTab(_ index: Int) {
        detailTabs.select(index, notify: false)
        for (paneIndex, pane) in detailPanes.enumerated() {
            pane.isHidden = paneIndex != index
        }
        changes.accessoryView.isHidden = index != 0
        if index == 0 { changes.sizeColumnToFit() }
        if index == 1 { fileTree.loadIfNeeded() }
    }

    // MARK: - 狀態

    private func showDetailMessage(_ message: String) {
        summary.showMessage(message)
        commitCard?.title = "commit"
        changes.showMessage(message)
        detailTabs.setCount(nil, at: 0)
        fileTree.show(sha: nil, repository: nil)
    }

    private func setListMessage(_ message: String?) {
        listMessage.stringValue = message ?? ""
        listMessage.isHidden = message == nil
    }

    /// 不是 repo、找不到 git 等整頁都無法顯示的情況。
    private func showEmptyState(_ message: String) {
        content.isHidden = true
        emptyStateLabel.stringValue = message
        emptyStateLabel.superview?.isHidden = false
    }

    private func showContent() {
        content.isHidden = false
        emptyStateLabel.superview?.isHidden = true
    }

    @objc private func close() {
        onClose?()
    }

    /// Esc 回到終端機；正在往下找 commit 時先取消尋找。輸入框有焦點時 Esc 由它處理，不會走到這裡。
    override func cancelOperation(_ sender: Any?) {
        if pendingJump != nil {
            cancelPendingJump()
            return
        }
        onClose?()
    }

    /// 左右貼齊的分隔線；hugging 要調低，否則會把整個視窗縮成內容的寬度。
    private static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return box
    }
}

/// 蓋在終端機上面，使用隨外觀切換的不透明底色。
private final class OpaqueBackgroundView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        MainWindowSurface.gitHistory.setFill()
        dirtyRect.fill()
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
