import AppKit

/// GitLab 檢視送出的選單動作，沿 responder chain 找人處理（`MainWindowController` 實作）。
@MainActor
@objc protocol GitLabActions {
    func toggleGitLab(_ sender: Any?)
    func refreshGitLab(_ sender: Any?)
    func openGitLabItemInBrowser(_ sender: Any?)
    func copyGitLabLink(_ sender: Any?)
    func copyGitLabPrompt(_ sender: Any?)
    func openIssueTask(_ sender: Any?)
    func showIssueBotMenu(_ sender: Any?)
}

/// 版面數值（spec 4.3）。
enum GitLabLayout {
    /// 和 Git 歷史的標題列同高。
    static let toolbarHeight: CGFloat = 36
    static let listDefaultWidth: CGFloat = 340
    static let listMinimumWidth: CGFloat = 260
    static let listMaximumWidth: CGFloat = 480
    static let detailMinimumWidth: CGFloat = 320
    /// 詳細內容的閱讀寬度上限；右欄更寬時置中。
    static let detailContentMaximumWidth: CGFloat = 760
    static let splitAutosaveName = "SplexGitLabSplit"
}

/// 「我的單」檢視：上方 36pt 工具列（樣式同 Git 歷史），下方清單與詳細內容左右分欄。
/// 依作用中終端機位置的範圍（spec 5.4）只顯示一個專案的單；對不到專案、第一次讀取、沒有單、讀取失敗時，
/// 分欄的位置換成置中的說明。主視窗的選單只問這裡（`currentBoard`、`selectedItem`），不直接問 board。
@MainActor
final class GitLabViewController: NSViewController, NSSplitViewDelegate {
    private static let privacySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
    private static let messageMaximumWidth: CGFloat = 420
    /// 已關閉的單是否收合，依類型段（以類型名稱為 key）各自記錄，兩個來源的同名類型共用；沒有紀錄的段預設收合。
    static let closedCollapsedByKindKey = "SplexIssueClosedCollapsedByKind"
    /// 舊版全域一個開關；沒有某段的紀錄時用它當初始值，不刪除。
    static let legacyClosedCollapsedKey = "SplexIssueClosedCollapsed"

    /// 畫面上送出選單動作的按鈕（走 responder chain）。「打開隱私權與安全性設定」、留言的「重試」
    /// 與範圍說明的「打開設定」「Workspace 設定…」「重試」由檢視直接處理。
    static let buttonActions: [Selector] = [
        #selector(GitLabActions.refreshGitLab(_:)),
        #selector(GitLabActions.toggleGitLab(_:)),
        #selector(GitLabActions.copyGitLabPrompt(_:)),
        #selector(GitLabActions.openGitLabItemInBrowser(_:)),
        #selector(GitLabActions.copyGitLabLink(_:)),
        #selector(GitLabActions.openIssueTask(_:)),
        #selector(GitLabActions.showIssueBotMenu(_:)),
    ]

    /// 不同的置中說明；相同就不重建。
    private enum Message: Equatable {
        case loading
        case empty(String)
        case failure(GitLabError, IssueSource)
        /// 範圍說明同時比較 GitLab host 與文案顯示的資料夾。
        case scope(IssueScope, gitLabHost: String?, directory: String?)
    }

    private struct RefreshRequest {
        var busyRelatedSource: IssueSource?
        var busyProjectScope: IssueScope?
    }

    private enum ScopeAction {
        case openSettings
        case openWorkspaceSettings
        case retry
    }

    /// 說明文字的一段；`isData` 的段落（`host/路徑`、原文、stderr）用 Data 字型。
    private struct MessageSegment {
        let text: String
        var isData = false
    }

    var onClose: (() -> Void)?
    var handoffRecords: ((String) -> [IssueHandoffRecord])?
    private(set) var latestHandoff: IssueHandoffRecord.Destination?
    private(set) var handoffSelectionVersion = 0
    private struct HandoffSelection: Equatable {
        let source: IssueSource
        let id: Int
        let path: String

        init(_ item: GitLabItem) {
            source = item.source
            id = item.id
            path = item.projectPath.lowercased()
        }
    }
    private var handoffSelection: HandoffSelection?
    private var handoffRowsSelection: IssueCommentTarget?

    private let gitLabBoard: GitLabBoard
    private let gitHubBoard: GitLabBoard
    private let resolver: IssueScopeResolver
    private let settings: () -> IssueScopeSettings
    private let pasteboard: NSPasteboard
    private let openURL: (URL) -> Void
    private let openSettings: () -> Void
    private let openWorkspaceSettings: () -> Void
    private let pendingDelay: Duration
    private let defaults: UserDefaults

    /// 目前套用的範圍；還沒判斷過是 `.resolving`。
    private(set) var scope: IssueScope = .resolving
    /// 與已套用範圍一起記下的位置，切換目錄後可在待定期間繼續顯示原本的路徑。
    private var appliedDirectory: String?
    /// 位置改變後、判斷結果回來前（spec 5.4 待定期間）：畫面沿用目前範圍，但單的動作停用。
    private(set) var isScopePending = false
    /// 主視窗最後交來的作用中終端機位置。
    private(set) var location = IssueLocation(directory: nil, isSSHPane: false)
    private var isOpen = false
    private(set) var filter: IssueListFilter
    /// 每次重新判斷就加一；結果回來時編號已變（位置又換了、清單關了）就不套用，舊結果仍會寫進 resolver 的快取。
    private var scopeGeneration = 0
    private var pendingTimer: Task<Void, Never>?

    let toolbarView = NSView()
    let splitView = NSSplitView()
    let listView = GitLabListView()
    private(set) lazy var detailView = GitLabDetailView(openURL: openURL)
    private let messageView = NSView()
    private var messageTopWithControls: NSLayoutConstraint?
    private var messageTopWithoutControls: NSLayoutConstraint?
    private var controlsWidth: NSLayoutConstraint?
    private let titleLabel = Typography.sectionHeader("GITLAB")
    /// 知道來源時取代標題文字；顏色由 `setSource` 依來源決定。
    private let sourceIcon = NSImageView()
    private let summaryLabel = NSTextField(labelWithString: "")
    private let failBadge = StatusBadge()
    // target 為 nil：沿 responder chain 送到 `GitLabActions`；⌘R 由選單處理，按鈕不設快捷鍵。
    private let refreshButton = ContentHeaderButtons.refresh(
        target: nil, action: #selector(GitLabActions.refreshGitLab(_:)))
    // 關掉後回到的可能是終端機、審閱或 Git 歷史，所以 tooltip 寫「關閉」而不是「回到終端機」。
    private let closeButton = ContentHeaderButtons.close(
        label: "關閉", target: nil, action: #selector(GitLabActions.toggleGitLab(_:)))
    private var shownMessage: Message?

    init(
        gitLabBoard: GitLabBoard, gitHubBoard: GitLabBoard, resolver: IssueScopeResolver,
        settings: @escaping () -> IssueScopeSettings, pasteboard: NSPasteboard = .general,
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        openSettings: @escaping () -> Void = {}, openWorkspaceSettings: @escaping () -> Void = {},
        pendingDelay: Duration = .milliseconds(300), defaults: UserDefaults = .standard
    ) {
        self.gitLabBoard = gitLabBoard
        self.gitHubBoard = gitHubBoard
        self.resolver = resolver
        self.settings = settings
        self.pasteboard = pasteboard
        self.openURL = openURL
        self.openSettings = openSettings
        self.openWorkspaceSettings = openWorkspaceSettings
        self.pendingDelay = pendingDelay
        self.defaults = defaults
        self.filter = IssueListFilter(defaults: defaults)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabViewController 不支援從 Interface Builder 建立")
    }

    // MARK: - 建立畫面

    override func loadView() {
        let root = GitLabBackgroundView()
        view = root
        buildToolbar()
        buildBody(in: root)
        wireCallbacks()
        gitLabBoard.setFilter(filter)
        gitHubBoard.setFilter(filter)
        gitLabBoard.onChange = { [weak self] in self?.render() }
        gitHubBoard.onChange = { [weak self] in self?.render() }
        render()
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        updateMessageWrappingWidth()
    }

    private func buildToolbar() {
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        sourceIcon.identifier = NSUserInterfaceItemIdentifier("issueSourceIcon")
        sourceIcon.imageScaling = .scaleProportionallyUpOrDown
        sourceIcon.setAccessibilityElement(true)
        sourceIcon.setAccessibilityRole(.image)
        sourceIcon.isHidden = true
        NSLayoutConstraint.activate([
            sourceIcon.widthAnchor.constraint(equalToConstant: 16),
            sourceIcon.heightAnchor.constraint(equalToConstant: 16),
        ])
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        failBadge.status = .failed
        failBadge.isHidden = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        for button in [refreshButton, closeButton] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let stack = NSStackView(views: [sourceIcon, titleLabel, failBadge, summaryLabel, spacer, refreshButton, closeButton])
        // 間距照 Git 歷史的標題列：按鈕之間 12pt，標題與摘要之間 8pt。
        stack.spacing = Spacing.gutter
        stack.setCustomSpacing(Spacing.small, after: titleLabel)
        stack.setCustomSpacing(Spacing.small, after: sourceIcon)
        stack.setCustomSpacing(Spacing.tight, after: failBadge)
        stack.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: Spacing.gutter),
            stack.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -Spacing.gutter),
            stack.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
        ])
    }

    private func buildBody(in root: NSView) {
        let separator = NSBox()
        separator.boxType = .separator
        let controls = listView.controls
        let body = GitLabBodyView(controls: controls)
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        // 分欄還沒排版前先給非零的寬度，內部的 Auto Layout 才不會在寬度 0 時互相衝突。
        listView.frame = NSRect(x: 0, y: 0, width: GitLabLayout.listDefaultWidth, height: 400)
        detailView.frame = NSRect(x: 0, y: 0, width: GitLabLayout.detailMinimumWidth, height: 400)
        splitView.addSubview(listView)
        splitView.addSubview(detailView)
        // 子 View 都加好之後才設定 autosaveName，系統才有東西可以還原寬度。
        splitView.autosaveName = GitLabLayout.splitAutosaveName
        messageView.isHidden = true

        for subview in [toolbarView, separator, body] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        for subview in [controls, splitView, messageView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(subview)
        }
        let controlWidth = controls.widthAnchor.constraint(equalToConstant: listView.frame.width)
        controlsWidth = controlWidth
        let projectMessageTop = messageView.topAnchor.constraint(equalTo: controls.bottomAnchor)
        let scopeMessageTop = messageView.topAnchor.constraint(equalTo: body.topAnchor)
        messageTopWithControls = projectMessageTop
        messageTopWithoutControls = scopeMessageTop
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: body.topAnchor),
            controls.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            controlWidth,
            splitView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            splitView.topAnchor.constraint(equalTo: body.topAnchor),
            splitView.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            messageView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            messageView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            messageView.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            scopeMessageTop,
        ])
        NSLayoutConstraint.activate([
            toolbarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbarView.topAnchor.constraint(equalTo: root.topAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: GitLabLayout.toolbarHeight),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.topAnchor.constraint(equalTo: separator.bottomAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        listView.placeRows(below: controls)
    }

    private func wireCallbacks() {
        listView.onSelect = { [weak self] id in self?.currentBoard?.select(id, byUser: true) }
        listView.onCopyLink = { [weak self] in self?.copySelectedLink() }
        listView.onClose = { [weak self] in self?.onClose?() }
        listView.onToggleClosed = { [weak self] kind in self?.toggleClosedCollapsed(for: kind) }
        listView.onSearchChange = { [weak self] in self?.render() }
        listView.onFilterChange = { [weak self] filter in self?.selectFilter(filter) }
        detailView.onRetryNotes = { [weak self] in self?.currentBoard?.retryNotes() }
        detailView.onPost = { [weak self] target, body in self?.post(body, to: target) }
        detailView.onExpandThread = { [weak self] id in self?.setExpandedThread(id) }
        detailView.onDraftChange = { [weak self] target, text in self?.storeDraft(text, for: target) }
        detailView.onComposerCancel = { [weak self] target in self?.composerDidCancel(target) }
        detailView.onAdoptSuggestion = { [weak self] in self?.adoptIssueSuggestion() }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // 加進視窗時重畫一次；重新打開清單的相對時間，靠打開時的重新整理觸發 render。
        render()
    }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }

    // MARK: - 對外狀態

    var isAnySourceEnabled: Bool { gitLabBoard.isEnabled || gitHubBoard.isEnabled }

    /// 範圍是專案時是該來源的 board，否則 nil。
    var currentBoard: GitLabBoard? {
        guard case .project(let source, _) = scope else { return nil }
        return board(for: source)
    }

    /// 待定期間畫面上的單不一定屬於目前位置，所以沒有選取（⌘↩、⌥⌘C、拷貝連結跟著停用）。
    var selectedItem: GitLabItem? { isScopePending ? nil : currentBoard?.selectedItem }

    var canOpenIssueTask: Bool { isOpen && selectedItem.flatMap(IssueHandoff.webURL(for:)) != nil }

    func issueTaskInput() -> NewTaskSheet.IssueInput? {
        guard isOpen, let item = selectedItem,
              let handoff = IssueHandoff(item: item, introduction: "請處理這張 \(item.source.displayName) 單：") else {
            return nil
        }
        return .init(handoff: handoff, directory: appliedDirectory,
                     checkRepository: repositoryCheck(for: handoff.target))
    }

    func repositoryCheck(for target: IssueCommentTarget) -> @MainActor (String) async -> String? {
        let settings = IssueScopeSettings(gitLabBaseURL: settings().gitLabBaseURL, isGitHubEnabled: true)
        return { [resolver] directory in
            let scope = await resolver.freshScope(for: directory, settings: settings)
            return IssueHandoff.repositoryProblem(scope, target: target)
        }
    }

    func reloadHandoffs() {
        guard isViewLoaded else { return }
        let shown = isOpen ? currentBoard?.selectedItem.map(IssueCommentTarget.init(item:)) : nil
        if isScopePending && (shown == nil || shown == handoffRowsSelection) {
            latestHandoff = nil
            detailView.handoffs.setNavigationEnabled(false)
            return
        }
        handoffRowsSelection = shown
        // 待定期間切換舊範圍的單時，紀錄跟著實際畫出的單，仍停用導覽。
        let records = isOpen
            ? currentBoard?.selectedItem.flatMap(IssueHandoff.webURL(for:)).flatMap { handoffRecords?($0) } ?? []
            : []
        latestHandoff = isScopePending ? nil : records.lazy.compactMap(\.destination).first
        detailView.showHandoffs(records)
        detailView.handoffs.setNavigationEnabled(!isScopePending)
    }

    var canRefresh: Bool {
        guard isOpen else { return false }
        guard let board = currentBoard else { return true }
        return !board.isLoading || (filter == .all && !board.isProjectLoading)
    }

    /// 選單「新增留言…」：我的單開著、有選取中的單時才可按。
    var canAddComment: Bool { isOpen && selectedItem != nil }

    var canAdoptIssueSuggestion: Bool { issueSuggestionAdoptBlock == nil }

    private var issueSuggestionAdoptBlock: IssueSuggestionAdoptBlock? {
        guard !isScopePending else { return .scopePending }
        guard isOpen, let item = selectedItem, let board = currentBoard else { return .unavailable }
        let notes = board.notesState(for: item.id)
        if case .failed? = notes { return .notesFailed }
        guard case .loaded? = notes else { return .notesNotLoaded }
        return board.adoptBlock(for: item.id)
    }

    func adoptIssueSuggestion() {
        guard canAdoptIssueSuggestion, let item = selectedItem, let board = currentBoard,
              let target = board.adoptSuggestion(for: item.id) else { return }
        if case .thread = target { detailView.focusAdoptedReply() } else { detailView.focusNewComment() }
    }

    func isClosedCollapsed(for kind: GitLabItemKind) -> Bool {
        let byKind = defaults.dictionary(forKey: Self.closedCollapsedByKindKey) as? [String: Bool]
        return byKind?[kind.title] ?? defaults.object(forKey: Self.legacyClosedCollapsedKey) as? Bool ?? true
    }

    /// 目前清單裡有已關閉單的類型段。
    private var kindsWithClosedItems: [GitLabItemKind] {
        let closedItems = (currentBoard?.visibleItems ?? []).filter(\.isClosed)
        return GitLabSections.make(closedItems).map(\.kind)
    }

    /// 所有有已關閉單的段都展開（選單打勾的條件）；沒有已關閉的單時為 false。
    var areAllClosedExpanded: Bool {
        let kinds = kindsWithClosedItems
        return !kinds.isEmpty && kinds.allSatisfy { !isClosedCollapsed(for: $0) }
    }

    private func storeClosedCollapsed(_ isCollapsed: Bool, for kinds: [GitLabItemKind]) {
        var byKind = defaults.dictionary(forKey: Self.closedCollapsedByKindKey) as? [String: Bool] ?? [:]
        for kind in kinds { byKind[kind.title] = isCollapsed }
        defaults.set(byKind, forKey: Self.closedCollapsedByKindKey)
    }

    /// 有搜尋文字時已關閉的單一律展開。
    var isSearching: Bool { IssueSearch.isActive(listView.searchText) }

    // MARK: - 對外動作

    /// 打開清單：判斷目前位置的範圍，範圍是專案時重新整理該來源（只限目前來源）。
    func open() {
        isOpen = true
        resolveScope(refresh: RefreshRequest(), rechecksOrigin: true)
    }

    func close() {
        isOpen = false
        cancelScopeResolution()
        gitLabBoard.cancelAll()
        gitHubBoard.cancelAll()
        render()
    }

    /// ↻ 與「重試」：清掉目前目錄的 remote 快取重新判斷，範圍是專案時重新整理該來源。
    func refresh() {
        guard canRefresh else { return }
        let board = currentBoard
        let request = RefreshRequest(
            busyRelatedSource: board?.isLoading == true ? board?.source : nil,
            busyProjectScope: board?.isProjectLoading == true ? scope : nil)
        resolver.clearCache(for: location)
        resolveScope(refresh: request)
    }

    /// 標題列選單用：只看快取，不執行任何程式；沒有足夠的快取時為 nil。和清單共用同一份快取與設定。
    func cachedScope(for location: IssueLocation) -> IssueScope? {
        resolver.cachedScope(for: location, settings: settings())
    }

    /// 標題列選單用：判斷一個位置的範圍（會跑 git；同一目錄進行中的判斷會共用），結果寫進共用快取。
    func scope(for location: IssueLocation) async -> IssueScope {
        await resolver.scope(for: location, settings: settings())
    }

    /// 相同的位置不做事；清單關著時只記下位置，不執行任何程式，打開時才判斷（spec 5.5）。
    func setLocation(_ location: IssueLocation) {
        guard location != self.location else { return }
        self.location = location
        guard isOpen else { return }
        resolveScope(rechecksOrigin: true)
    }

    /// GitLab 網址或 GitHub 勾選改變後重算範圍：先用快取的 remote（不重跑 git），沒有快取才完整判斷。
    func settingsDidChange() {
        guard isOpen else { return }
        resolveScope()
    }

    func focusList() {
        view.window?.makeFirstResponder(listView.table)
    }

    func selectFilter(_ filter: IssueListFilter) {
        guard isOpen, filter != self.filter else { return }
        self.filter = filter
        defaults.set(filter.rawValue, forKey: IssueListFilter.defaultsKey)
        gitLabBoard.setFilter(filter)
        gitHubBoard.setFilter(filter)
        render()
    }

    func revealIssue(_ target: IssueCommentTarget) async -> Bool {
        let board = board(for: target.source)
        if board.relatedItemInProject(withID: target.itemID) == nil {
            await board.waitForRefresh()
        }
        guard !Task.isCancelled, isOpen, !isScopePending,
              case .project(let source, let path) = scope, source == target.source,
              path.caseInsensitiveCompare(target.projectPath) == .orderedSame,
              let item = board.relatedItemInProject(withID: target.itemID) else { return false }
        if filter == .assignedToMe, !board.visibleItems.contains(where: { $0.id == item.id }) {
            selectFilter(.related)
        }
        listView.clearSearch()
        if item.isClosed { storeClosedCollapsed(false, for: [item.kind]) }
        board.select(item.id, byUser: true)
        if let row = listView.row(ofItemID: item.id) { listView.table.scrollRowToVisible(row) }
        return true
    }

    func focusNewComment() {
        guard canAddComment else { return }
        detailView.focusNewComment()
    }

    /// ⌘F：有對應專案時把焦點移到搜尋框，空清單和錯誤說明也能搜尋。
    func focusSearchField() {
        listView.focusSearchField()
    }

    /// 點某段的「已關閉 N」子標題只切換那一段；收合時若選的是那一段的已關閉單，`render` 會改選開著的單。
    /// 搜尋中已關閉的單被強制展開，切換看不出效果，所以不改存的狀態。
    func toggleClosedCollapsed(for kind: GitLabItemKind) {
        guard !isSearching else { return }
        storeClosedCollapsed(!isClosedCollapsed(for: kind), for: [kind])
        render()
    }

    /// 選單「顯示已關閉的單」：任何一段收合就全部展開，否則全部收合。
    func toggleAllClosedCollapsed() {
        guard !isSearching else { return }
        let kinds = kindsWithClosedItems
        guard !kinds.isEmpty else { return }
        storeClosedCollapsed(areAllClosedExpanded, for: kinds)
        render()
    }

    func openSelectedInBrowser() {
        guard let url = selectedItem.flatMap({ URL(string: $0.webURL) }) else { return }
        openURL(url)
    }

    func copySelectedLink() {
        guard let item = selectedItem else { return }
        copy(item.webURL, kind: .link)
    }

    func copySelectedPrompt() {
        guard let item = selectedItem else { return }
        copy(GitLabPrompt.text(for: item), kind: .prompt)
    }

    private func copy(_ text: String, kind: GitLabDetailView.CopyKind) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        detailView.showCopied(kind)
    }

    @objc private func openPrivacySettings(_ sender: Any?) {
        openURL(Self.privacySettingsURL)
    }

    @objc private func openSettingsFromMessage(_ sender: Any?) {
        openSettings()
    }

    @objc private func openWorkspaceSettingsFromMessage(_ sender: Any?) {
        openWorkspaceSettings()
    }

    @objc private func retryFromMessage(_ sender: Any?) {
        refresh()
    }

    // MARK: - 範圍

    /// 快取夠用就直接套用；不夠就等判斷結果：`pendingDelay` 內先沿用目前畫面（動作停用），
    /// 超過才改顯示「讀取中…」，避免切 Workspace 時畫面閃一下（spec 5.4 D7）。
    ///
    /// `rechecksOrigin`：快取可能是舊的（Splex 開著時 remote 被改掉），所以切到 Workspace 或打開清單時，
    /// 先用快取顯示，同時在背景重新問一次 git，結果不同才換畫面。
    private func resolveScope(refresh: RefreshRequest? = nil, rechecksOrigin: Bool = false) {
        cancelScopeResolution()
        let generation = scopeGeneration
        let location = location
        let settings = settings()
        if let cached = resolver.cachedScope(for: location, settings: settings) {
            apply(cached, refresh: refresh)
            guard rechecksOrigin else { return }
            Task { [weak self, resolver] in
                let rechecked = await resolver.recheckedScope(for: location, settings: settings)
                guard let self, generation == self.scopeGeneration, rechecked != self.scope else { return }
                self.apply(rechecked, refresh: refresh)
            }
            return
        }
        isScopePending = true
        render()
        pendingTimer = Task { [weak self, pendingDelay] in
            try? await Task.sleep(for: pendingDelay)
            guard !Task.isCancelled, let self, generation == self.scopeGeneration else { return }
            self.scope = .resolving
            self.render()
        }
        Task { [weak self, resolver] in
            let resolved = await resolver.scope(for: location, settings: settings)
            guard let self, generation == self.scopeGeneration else { return }
            self.cancelPendingTimer()
            self.isScopePending = false
            self.apply(resolved, refresh: refresh)
        }
    }

    private func cancelScopeResolution() {
        scopeGeneration += 1
        cancelPendingTimer()
        isScopePending = false
    }

    private func cancelPendingTimer() {
        pendingTimer?.cancel()
        pendingTimer = nil
    }

    /// 專案範圍：該來源只看那個專案，還沒抓過（或打開清單、↻）就抓；另一個來源一張都不看。
    /// 其他範圍兩個來源都不看，畫面顯示說明。
    private func apply(_ newScope: IssueScope, refresh: RefreshRequest?) {
        // 搜尋文字只對原本那個專案有意義，換範圍就清掉。
        if newScope != scope { listView.clearSearch() }
        scope = newScope
        appliedDirectory = location.directory
        if case .project(let source, let path) = newScope {
            let target = board(for: source)
            board(for: source == .gitLab ? .gitHub : .gitLab).setVisibility(.hidden)
            target.setVisibility(.project(path), projectListIsActive: isOpen)
            if target.state == .idle || (refresh != nil && refresh?.busyRelatedSource != source) { target.refresh() }
            if refresh != nil && refresh?.busyProjectScope != newScope { target.refreshProject() }
        } else {
            gitLabBoard.setVisibility(.hidden)
            gitHubBoard.setVisibility(.hidden)
        }
        render()
    }

    private func board(for source: IssueSource) -> GitLabBoard {
        source == .gitLab ? gitLabBoard : gitHubBoard
    }

    // MARK: - 依範圍與 board 狀態更新畫面

    private func render() {
        guard isViewLoaded else { return }
        let selection = isOpen ? selectedItem.map(HandoffSelection.init) : nil
        if selection != handoffSelection {
            handoffSelection = selection
            handoffSelectionVersion += 1
        }
        detailView.setActionsEnabled(!isScopePending && selectedItem != nil, canOpenTask: canOpenIssueTask)
        reloadHandoffs()
        refreshButton.isEnabled = canRefresh
        let hasProject = currentBoard != nil
        listView.controls.isHidden = !hasProject
        listView.filterControl.selectedSegment = filter.rawValue
        if messageTopWithControls?.isActive != hasProject {
            messageTopWithControls?.isActive = false
            messageTopWithoutControls?.isActive = !hasProject
            messageTopWithControls?.isActive = hasProject
        }
        guard case .project(let source, let path) = scope, let board = currentBoard else {
            setTitle("我的單")
            if scope == .resolving {
                showMessage(.loading)
                setSummary("讀取中…")
            } else {
                showMessage(.scope(scope, gitLabHost: settings().gitLabBaseURL?.host,
                                   directory: scope == .notRepository ? appliedDirectory : nil))
                setSummary("")
            }
            return
        }
        setSource(source)
        let projectName = Self.lastPathComponent(board.visibleItems.first?.projectPath ?? path)
        let related = board.state
        let project = filter == .all ? board.projectState : .idle
        let isLoading = board.isLoading || (filter == .all && board.isProjectLoading)
        let hasRequiredSnapshots = related.snapshot != nil && (filter != .all || project.snapshot != nil)
        let isAwaitingLoad = related == .idle && project == .idle
        let fetchedAt = [related.snapshot?.fetchedAt, project.snapshot?.fetchedAt].compactMap { $0 }.min()
        let firstProjectFailure = project.snapshot == nil ? project.error : nil
        let error = related.error ?? project.error

        if !board.visibleItems.isEmpty {
            showContent(in: board)
        } else if (isLoading && !hasRequiredSnapshots) || isAwaitingLoad {
            showMessage(.loading)
        } else if let error, fetchedAt == nil || firstProjectFailure != nil {
            showMessage(.failure(error, source))
        } else {
            showMessage(.empty(filter.emptyMessage(isTruncated: board.visibleListIsTruncated, hasAccount: board.me != nil)))
        }

        if isLoading || isAwaitingLoad {
            setSummary("讀取中…", projectName: projectName)
        } else if let firstProjectFailure {
            let reason = firstProjectFailure.presentation(for: source).message
            let summary = "全部的單讀取失敗：\(Self.shortReason(of: reason))，目前只列出與你有關的單"
            setSummary(summary)
            failBadge.isHidden = false
            summaryLabel.toolTip = reason
        } else if let error, let fetchedAt {
            setFailureSummary(error.presentation(for: source).message, projectName: projectName, fetchedAt: fetchedAt)
        } else if error != nil {
            setSummary("讀取失敗")
        } else if let fetchedAt {
            setSummary(GitLabDisplayText.summary(
                projectName: projectName, sections: board.visibleSections, fetchedAt: fetchedAt))
        }
    }

    /// 專案名稱用 API 的大小寫（第一張單的路徑）；沒有單時用 origin 的路徑。
    private static func lastPathComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// 有搜尋文字時暫時展開已關閉的單，讓符合的結果看得到。
    private func showContent(in board: GitLabBoard) {
        let query = listView.searchText
        let sections = IssueSearch.sections(of: board.visibleItems, matching: query)
        let isSearchActive = IssueSearch.isActive(query)
        let collapsesClosed = { [self] (kind: GitLabItemKind) in !isSearchActive && isClosedCollapsed(for: kind) }
        let selection = Self.shownSelection(board.selectedID, in: sections, collapsesClosed: collapsesClosed)
        if selection != board.selectedID {
            // select 會同步通知 board 的 onChange 再畫一次，那一次的選取已經在清單上，這裡不用接著畫。
            board.select(selection, byUser: false)
            return
        }
        if sections.isEmpty, board.visibleListIsTruncated {
            showMessage(.empty(filter.emptyMessage(isTruncated: true, hasAccount: board.me != nil)))
            return
        }
        splitView.isHidden = false
        messageView.isHidden = true
        shownMessage = nil
        let now = Date()
        listView.apply(sections: sections, collapsesClosed: collapsesClosed, isTruncated: board.visibleListIsTruncated,
                       selectedID: board.selectedID, isFresh: { [board] in board.isFresh($0) },
                       unreadCommentCount: { [board] in board.unreadCommentCount($0) }, now: now)
        let item = board.selectedItem
        detailView.show(item: item, me: board.me, notes: item.flatMap { board.notesState(for: $0.id) },
                        baseURL: board.webBaseURL, now: now)
        showReplies()
    }

    // MARK: - 留言與回覆

    /// 詳細內容顯示的單：目前 board 選取的單（待定期間也是）。草稿與展開狀態存在那個 board，
    /// board 一個來源一份、所有 Workspace 共用，所以換 Workspace 也看得到同一份草稿（spec 5.5）。
    private var shownItem: (board: GitLabBoard, itemID: Int)? {
        guard let board = currentBoard, let item = board.selectedItem else { return nil }
        return (board, item.id)
    }

    /// 依目前的單算出輸入框要顯示的草稿、送出狀態與展開的討論串，交給詳細內容（不重建留言卡片）。
    /// 展開中的討論串在讀到的留言裡不見了就收起；草稿留著。
    private func showReplies() {
        guard case let (board, itemID)? = shownItem else { return }
        detailView.applySuggestion(board.suggestion(for: itemID), block: issueSuggestionAdoptBlock)
        let notes = board.notesState(for: itemID)
        if case .loaded(let loaded)? = notes, let expanded = board.expandedThreadID(forItemID: itemID),
           !loaded.threads.contains(where: { $0.id == expanded }) {
            board.setExpandedThreadID(nil, forItemID: itemID)
        }
        let expanded = board.expandedThreadID(forItemID: itemID)
        var context = IssueReplyContext.empty
        context.expandedThreadID = expanded
        for target in [IssueReplyTarget.newComment] + (expanded.map { [.thread($0)] } ?? []) {
            let key = IssueReplyKey(itemID: itemID, target: target)
            context.drafts[target] = board.draft(for: key)
            context.states[target] = board.postState(for: key)
        }
        // 留言還在讀取或讀取失敗時不知道討論串的狀態，送出後也沒地方顯示，所以不能送出（spec 5.3）。
        if case .loaded? = notes { context.canPost = !isScopePending }
        detailView.applyReplies(context)
    }

    private func setExpandedThread(_ id: String?) {
        guard case let (board, itemID)? = shownItem else { return }
        board.setExpandedThreadID(id, forItemID: itemID)
        showReplies()
    }

    private func storeDraft(_ text: String, for target: IssueReplyTarget) {
        guard case let (board, itemID)? = shownItem else { return }
        board.setDraft(text, for: IssueReplyKey(itemID: itemID, target: target))
        detailView.applySuggestion(board.suggestion(for: itemID), block: issueSuggestionAdoptBlock)
        // 組字中延後的留言重建，在字確定後補做；排到下一輪，輸入法同一個按鍵裡接著設定的組字字才不會被重建打斷。
        if detailView.hasDeferredNotesRebuild {
            DispatchQueue.main.async { [weak self] in self?.render() }
        }
    }

    /// 新增留言框的 Esc 讓焦點回到清單（再按一次才關閉我的單）；回覆框的 Esc 或「取消」收起回覆框，焦點也回到清單。
    /// 送出中不理會，結果回來前畫面要留在原處。
    private func composerDidCancel(_ target: IssueReplyTarget) {
        guard case let (board, itemID)? = shownItem,
              board.postState(for: IssueReplyKey(itemID: itemID, target: target)) != .sending else { return }
        switch target {
        case .newComment:
            focusList()
        case .thread:
            setExpandedThread(nil)
            // 回覆框拿掉後焦點會留在視窗上，鍵盤沒人接。
            focusList()
        }
    }

    /// 送出目前選取的單；成功才清掉草稿並收起回覆框。失敗與不確定的提示由 board 的送出狀態顯示。
    private func post(_ body: String, to target: IssueReplyTarget) {
        guard !isScopePending, case let (board, itemID)? = shownItem else { return }
        Task { [weak self] in
            // board 送出的是「當下選取」的單；排程期間換了單就不送，免得送到另一張。
            guard board.selectedItem?.id == itemID else { return }
            let succeeded = await board.post(body, to: target)
            guard succeeded else { return }
            board.setDraft("", for: IssueReplyKey(itemID: itemID, target: target))
            if case .thread(let id) = target, board.expandedThreadID(forItemID: itemID) == id {
                board.setExpandedThreadID(nil, forItemID: itemID)
            }
            self?.render()
        }
    }

    /// 選取只能是清單上看得到的單：被搜尋篩掉、或收在收合的「已關閉」裡時，改選第一張看得到的開著的單，
    /// 沒有開著的才選第一張已關閉的；一張都看不到時不選。
    private static func shownSelection(_ selectedID: Int?, in sections: [GitLabSection], collapsesClosed: (GitLabItemKind) -> Bool) -> Int? {
        let shown = sections.flatMap { section in
            section.items.filter { !($0.isClosed && collapsesClosed(section.kind)) }
        }
        if let selectedID, shown.contains(where: { $0.id == selectedID }) { return selectedID }
        return (shown.first { !$0.isClosed } ?? shown.first)?.id
    }

    private func showMessage(_ message: Message) {
        splitView.isHidden = true
        messageView.isHidden = false
        guard message != shownMessage else { return }
        shownMessage = message
        for subview in messageView.subviews { subview.removeFromSuperview() }
        let content = makeMessageContent(message)
        content.translatesAutoresizingMaskIntoConstraints = false
        messageView.addSubview(content)
        updateMessageWrappingWidth()
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: messageView.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: messageView.centerYAnchor),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: Self.messageMaximumWidth),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: messageView.leadingAnchor, constant: Spacing.gutter),
        ])
    }

    private func updateMessageWrappingWidth() {
        guard let content = messageView.subviews.first as? NSStackView else { return }
        // 說明區與主畫面等寬。用兩側留白之間的寬度量高度，讓文字在內容區變寬時也能展開。
        let width = min(Self.messageMaximumWidth, view.bounds.width - 2 * Spacing.gutter)
        guard width > 0 else { return }
        for case let label as NSTextField in content.arrangedSubviews where label.preferredMaxLayoutWidth != width {
            label.preferredMaxLayoutWidth = width
        }
    }

    private func makeMessageContent(_ message: Message) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Spacing.small
        switch message {
        case .loading:
            stack.addArrangedSubview(Self.centeredLabel("讀取中…", color: .secondaryLabelColor))
        case .empty(let text):
            stack.addArrangedSubview(Self.centeredLabel(text, color: .secondaryLabelColor))
        case .failure(let error, let source):
            addFailure(error.presentation(for: source), to: stack)
        case .scope(let scope, let gitLabHost, let directory):
            let explanation = Self.scopeExplanation(scope, gitLabHost: gitLabHost, directory: directory)
            let label = Self.centeredLabel(segments: explanation.segments, color: .secondaryLabelColor)
            stack.addArrangedSubview(label)
            if scope == .notRepository {
                stack.addArrangedSubview(Self.centeredLabel(
                    "切到專案資料夾後會自動更新；在原地建立 repository 後請按 ⌘R。", color: .secondaryLabelColor))
            }
            if let action = explanation.action {
                let button: NSButton
                switch action {
                case .openSettings:
                    button = NSButton(title: "打開設定", target: self, action: #selector(openSettingsFromMessage(_:)))
                case .openWorkspaceSettings:
                    button = NSButton(title: "Workspace 設定…", target: self, action: #selector(openWorkspaceSettingsFromMessage(_:)))
                case .retry:
                    button = NSButton(title: "重試", target: self, action: #selector(retryFromMessage(_:)))
                }
                button.bezelStyle = .rounded
                button.font = Typography.text
                stack.setCustomSpacing(Spacing.section, after: stack.arrangedSubviews.last ?? label)
                stack.addArrangedSubview(button)
            }
        }
        return stack
    }

    private func addFailure(_ presentation: GitLabErrorPresentation, to stack: NSStackView) {
        stack.addArrangedSubview(Self.centeredLabel(presentation.message, color: .labelColor))
        if let hint = presentation.hint {
            let command = Self.centeredLabel(hint.command, color: .labelColor)
            command.font = Typography.data
            stack.addArrangedSubview(command)
            if let note = hint.note {
                stack.addArrangedSubview(Self.centeredLabel(note, color: .secondaryLabelColor))
            }
        }
        let refresh = NSButton(title: "重新整理", target: nil, action: #selector(GitLabActions.refreshGitLab(_:)))
        refresh.bezelStyle = .rounded
        refresh.font = Typography.text
        var actions: [NSView] = [refresh]
        if presentation.offersPrivacySettings {
            let privacy = NSButton(title: "打開隱私權與安全性設定", target: self, action: #selector(openPrivacySettings(_:)))
            privacy.bezelStyle = .rounded
            privacy.font = Typography.text
            actions.append(privacy)
            actions.append(Self.centeredLabel("› 區域網路", color: .secondaryLabelColor))
        }
        let row = NSStackView(views: actions)
        row.spacing = Spacing.small
        stack.setCustomSpacing(Spacing.section, after: stack.arrangedSubviews.last ?? refresh)
        stack.addArrangedSubview(row)
    }

    /// spec 4.6 的範圍說明與按鈕。
    private static func scopeExplanation(
        _ scope: IssueScope, gitLabHost: String?, directory: String?
    ) -> (segments: [MessageSegment], action: ScopeAction?) {
        switch scope {
        case .noWorkspace:
            return ([MessageSegment(text: "還沒有任何 Workspace。")], nil)
        case .sshPane:
            return ([MessageSegment(text: "SSH 窗格裡的專案不支援，請切到本機的終端機。")], nil)
        case .notRepository:
            let path = ((directory ?? "") as NSString).abbreviatingWithTildeInPath
            return ([
                MessageSegment(text: "檢查的資料夾 "),
                MessageSegment(text: path, isData: true),
                MessageSegment(text: " 不是 git repository。"),
            ], .openWorkspaceSettings)
        case .noOrigin:
            return ([MessageSegment(text: "這個 repository 沒有 origin remote。")], nil)
        case .gitUnavailable:
            return ([MessageSegment(text: "找不到可用的 git（需要 Xcode Command Line Tools）。")], nil)
        case .unsupportedHost(let host, let path):
            var segments = [
                MessageSegment(text: "origin 在 "), MessageSegment(text: "\(host)/\(path)", isData: true),
                MessageSegment(text: "，不是 GitHub，"),
            ]
            if let gitLabHost {
                segments += [
                    MessageSegment(text: "也不是設定的 GitLab（"), MessageSegment(text: gitLabHost, isData: true),
                    MessageSegment(text: "）。"),
                ]
            } else {
                // 沒勾選或沒網址都算沒開啟，和 GitHub 的「尚未開啟」說法一致。
                segments.append(MessageSegment(text: "也還沒開啟 GitLab。"))
            }
            return (segments, .openSettings)
        case .gitHubDisabled:
            return ([MessageSegment(text: "這是 GitHub 專案，GitHub 尚未開啟。")], .openSettings)
        case .unparsableOrigin(let origin):
            return ([
                MessageSegment(text: "看不懂 origin 的網址："), MessageSegment(text: origin, isData: true),
                MessageSegment(text: "。"),
            ], nil)
        case .failed(let reason):
            // 逾時是我們寫的說明，不是 git 的 stderr。
            return ([
                MessageSegment(text: "讀取 git remote 失敗："), MessageSegment(text: reason, isData: reason != "逾時"),
            ], .retry)
        case .resolving, .project:
            return ([], nil)
        }
    }

    private static func centeredLabel(segments: [MessageSegment], color: NSColor) -> NSTextField {
        let label = centeredLabel("", color: color)
        let text = NSMutableAttributedString()
        for segment in segments {
            text.append(NSAttributedString(string: segment.text, attributes: [
                .font: segment.isData ? Typography.data : Typography.text, .foregroundColor: color,
            ]))
        }
        label.attributedStringValue = text
        label.alignment = .center
        return label
    }

    private static func centeredLabel(_ text: String, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = Typography.text
        label.textColor = color
        label.alignment = .center
        label.isSelectable = true
        label.preferredMaxLayoutWidth = messageMaximumWidth
        return label
    }

    // MARK: - 工具列

    private func setTitle(_ title: String) {
        titleLabel.attributedStringValue = Typography.sectionHeaderText(title)
        titleLabel.isHidden = false
        sourceIcon.isHidden = true
    }

    /// 來源用官方標誌表示，名稱放在 tooltip 與語音名稱。
    /// GitLab 用官方三色標誌（圖檔本身帶色，不染色）；GitHub 的官方標誌是單色 template 圖，跟區段標題一樣用次要文字色。
    private func setSource(_ source: IssueSource) {
        let name = source.displayName
        sourceIcon.image = NSImage(named: source == .gitHub ? "SourceGitHub" : "SourceGitLab")
        sourceIcon.contentTintColor = source == .gitHub ? .secondaryLabelColor : nil
        sourceIcon.toolTip = name
        sourceIcon.setAccessibilityLabel(name)
        sourceIcon.isHidden = false
        titleLabel.isHidden = true
    }

    private func setSummary(_ text: String, projectName: String? = nil) {
        setSummary(GitLabDisplayText.summary(projectName: projectName, detail: text))
    }

    private func setSummary(_ text: NSAttributedString) {
        failBadge.isHidden = true
        summaryLabel.toolTip = nil
        summaryLabel.attributedStringValue = text
    }

    private func setFailureSummary(_ message: String, projectName: String, fetchedAt: Date) {
        failBadge.status = .failed
        failBadge.isHidden = false
        summaryLabel.toolTip = message
        let detail = "更新失敗：\(Self.shortReason(of: message))（顯示 \(GitLabDisplayText.clockTime(fetchedAt)) 的資料）"
        summaryLabel.attributedStringValue = GitLabDisplayText.summary(projectName: projectName, detail: detail)
    }

    /// 完整說明太長，工具列只放第一句，並拿掉括號裡的補充（主機名稱、HTTP 狀態碼）；完整說明放在 tooltip。
    private static func shortReason(of message: String) -> String {
        let firstSentence = message.components(separatedBy: "。").first ?? message
        return firstSentence.components(separatedBy: "（").first ?? firstSentence
    }

    // MARK: - NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, GitLabLayout.listMinimumWidth)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let leavingDetailMinimum = splitView.bounds.width - splitView.dividerThickness - GitLabLayout.detailMinimumWidth
        return min(proposedMaximumPosition, GitLabLayout.listMaximumWidth, leavingDetailMinimum)
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        controlsWidth?.constant = listView.frame.width
    }

    /// 視窗大小改變時清單欄保持原寬（第一次排版用預設寬），多出來或不足的給詳細內容。
    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard splitView.subviews.count == 2 else { return }
        let list = splitView.subviews[0]
        let detail = splitView.subviews[1]
        let total = splitView.bounds.width
        let divider = splitView.dividerThickness
        let wanted = list.frame.width > 0 ? list.frame.width : GitLabLayout.listDefaultWidth
        let widest = max(min(GitLabLayout.listMaximumWidth, total - divider - GitLabLayout.detailMinimumWidth),
                         GitLabLayout.listMinimumWidth)
        let listWidth = min(max(wanted, GitLabLayout.listMinimumWidth), widest)
        let height = splitView.bounds.height
        list.frame = NSRect(x: 0, y: 0, width: listWidth, height: height)
        detail.frame = NSRect(x: listWidth + divider, y: 0, width: max(total - listWidth - divider, 0), height: height)
    }
}

/// 搜尋與篩選列和分欄重疊，讓實際點到的控制項先處理點擊。
@MainActor
private final class GitLabBodyView: NSView {
    private let controls: NSView

    init(controls: NSView) {
        self.controls = controls
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabBodyView 不支援從 Interface Builder 建立")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        if !controls.isHidden, bounds.contains(localPoint),
           let hit = controls.hitTest(localPoint), hit !== controls {
            return hit
        }
        return super.hitTest(point)
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        if let window, !controls.isHiddenOrHasHiddenAncestor {
            let localPoint = controls.convert(window.convertPoint(fromScreen: point), from: nil)
            if controls.bounds.contains(localPoint),
               let control = controls.subviews.first(where: {
                   !$0.isHidden && $0.bounds.contains($0.convert(localPoint, from: controls))
               }), let hit = control.accessibilityHitTest(point) {
                // 讓 AppKit 回傳原生的搜尋框 cell、按鈕或篩選分段。
                return hit
            }
        }
        return super.accessibilityHitTest(point)
    }
}

/// 使用隨外觀切換的主視窗面板底色。
@MainActor
private final class GitLabBackgroundView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabBackgroundView 不支援從 Interface Builder 建立")
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = MainWindowSurface.windowPanel.cgColor
        }
    }
}
