import Foundation

enum IssueSuggestionAdoptBlock: Equatable {
    case unavailable, scopePending, notesNotLoaded, notesFailed, threadGone, composerHasDraft, sending, uncertain
}

/// GitLabBoard 需要的外部依賴，依來源取值；board 不直接讀任何來源的設定，測試時整組換成假的。
struct GitLabEnvironment {
    var source: IssueSource
    var isEnabled: () -> Bool
    var apiBaseURL: () -> URL?
    /// Markdown 與連結用的網址；GitLab 和 API 同一個，GitHub 不同。
    var webBaseURL: () -> URL?
    var tokenReader: any GitLabTokenReading
    var makeTransport: @Sendable () -> any GitLabTransport
    var makeProvider: @Sendable (URL, String, any GitLabTransport) -> any IssueProvider
    var seenStore: GitLabSeenStore
    /// GitHub 會因 `gh auth switch` 換帳號，所以每次重新整理都要重抓目前使用者。
    var refetchesUserEachRefresh: Bool
    var now: () -> Date

    static var liveGitLab: GitLabEnvironment {
        gitLab(
            preferences: GitLabPreferences(),
            tokenReader: GitLabTokenReader(),
            makeTransport: { URLSessionGitLabTransport() },
            seenStore: GitLabSeenStore(),
            now: { Date() })
    }

    /// GitLab 來源：有勾選又有網址才啟用；API 與網頁網址是設定的網址（沒勾選時也保留，
    /// 主視窗才分得出「改網址」和「取消勾選」）。
    static func gitLab(
        preferences: GitLabPreferences,
        tokenReader: any GitLabTokenReading,
        makeTransport: @escaping @Sendable () -> any GitLabTransport,
        seenStore: GitLabSeenStore,
        now: @escaping () -> Date
    ) -> GitLabEnvironment {
        GitLabEnvironment(
            source: .gitLab,
            isEnabled: { preferences.activeBaseURL != nil },
            apiBaseURL: { preferences.baseURL },
            webBaseURL: { preferences.baseURL },
            tokenReader: tokenReader,
            makeTransport: makeTransport,
            makeProvider: { GitLabClient(baseURL: $0, token: $1, transport: $2) },
            seenStore: seenStore,
            refetchesUserEachRefresh: false,
            now: now)
    }
}

/// 一次送出的狀態；畫面依它決定輸入框是否可編輯與要顯示的提示。
enum IssuePostState: Equatable {
    case idle, sending, failed(GitLabError), uncertain
}

/// 送出狀態依「單＋目標」分開記錄，換單不會互相干擾。
struct IssueReplyKey: Hashable {
    let itemID: Int
    let target: IssueReplyTarget
}

/// 一個來源的「我的單」狀態中心。清單與留言各有一個世代編號，回應回來時編號已變就丟棄，
/// 所以取消（關閉檢視、改網址、換選取）後晚到的結果不會改動畫面。
/// 篩選與選取也住在這裡：選取只會是畫面看得到的單，選單動作才不會作用到看不見的單（spec S10）。
/// `GitLabSeenStore` 與 `GitLabPreferences` 沒有並行標註，只在這個 main actor 上使用。
@MainActor
final class GitLabBoard {
    struct Snapshot: Equatable {
        let items: [GitLabItem]
        let isTruncated: Bool
        let fetchedAt: Date
    }

    /// 預設是 `.hidden`；`.all` 只給測試用，正式畫面只會設 `.project` 或 `.hidden`。
    enum Visibility: Equatable {
        case all
        /// 只看這個專案路徑的單，不分大小寫比對。
        case project(String)
        /// 沒有專案（顯示範圍說明），一張都不看。
        case hidden
    }

    enum ListState: Equatable {
        case idle
        case loading(previous: Snapshot?)
        case loaded(Snapshot)
        case failed(GitLabError, previous: Snapshot?)

        var snapshot: Snapshot? {
            switch self {
            case .idle: nil
            case .loading(let previous), .failed(_, let previous): previous
            case .loaded(let snapshot): snapshot
            }
        }

        var error: GitLabError? {
            if case .failed(let error, _) = self { return error }
            return nil
        }
    }

    enum NotesState: Equatable {
        case loading
        case loaded(GitLabNotes)
        case failed(GitLabError)
    }

    private let environment: GitLabEnvironment
    private let commentMonitor = IssueCommentMonitor()
    private var transport: (any GitLabTransport)?
    private var listGeneration = 0
    private var projectGeneration = 0
    private var projectTask: Task<Void, Never>?
    private var projectListIsActive = false
    private var projectSnapshot: Snapshot? { projectState.snapshot }
    private var relatedByID: [Int: GitLabItem] = [:]
    private var visibleByID: [Int: GitLabItem] = [:]

    private var notesGeneration = 0
    private var listTask: Task<Void, Never>?
    private var notesTask: Task<Void, Never>?
    private var notesCache: [Int: NotesState] = [:]
    /// 清單重新整理後待重讀的留言：舊的留在快取裡照常顯示（不閃成讀取中、照常能送出），背景重讀，新的回來才換掉。
    private var staleNoteIDs: Set<Int> = []
    /// 正在讀留言的單；避免同一張待重讀的單重複送出請求。
    private var notesTaskItemID: Int?
    private var postStates: [IssueReplyKey: IssuePostState] = [:]
    /// 草稿與每張單展開回覆框的討論串（spec 5.5）。board 一個來源一份、所有 Workspace 共用，
    /// 所以換 Workspace、關掉再打開、留言重新讀取都留著；只在記憶體，由「我的單」畫面讀寫。
    private var drafts: [IssueReplyKey: String] = [:]
    private var expandedThreadIDs: [Int: String] = [:]
    private struct SuggestedReply {
        let request: IssueDraftRequest
        var result: IssueDraftResult = .busy
    }
    private var suggestions: [Int: SuggestedReply] = [:]
    private var adoptedDrafts: [IssueReplyKey: IssueDraftRequest] = [:]
    private var draftTask: Task<Void, Never>?
    var isAutoDraftEnabled: () -> Bool = { false }
    var issueDrafter: IssueReplyDrafter = .shared

    private(set) var state: ListState = .idle
    private(set) var projectState: ListState = .idle
    private(set) var filter: IssueListFilter = .all
    private(set) var visibleItems: [GitLabItem] = []
    private(set) var selectedID: Int?
    private(set) var me: GitLabUser?
    private(set) var visibility: Visibility = .hidden
    var onChange: (() -> Void)?
    var onReadyDraftsChange: (() -> Void)?
    /// Inspector 使用整份清單的草稿，不跟著「我的單」當下的篩選改變。
    private(set) var itemsWithReadyDrafts: [GitLabItem] = []
    var onIssueComment: (@MainActor @Sendable (IssueCommentNotice) -> Void)?
    var onIssueAssignment: (@MainActor @Sendable (IssueAssignmentNotice) -> Void)?
    /// 各 repo 的未讀改變時發出（object 是這個 board）；`onChange` 只給清單畫面用，工具列改聽這個通知。
    static let unreadDidChange = Notification.Name("SplexIssueUnreadDidChange")
    private var lastPostedUnreadProjects: [IssueProjectUnread] = []

    init(environment: GitLabEnvironment) {
        self.environment = environment
    }

    var source: IssueSource { environment.source }

    var isEnabled: Bool { environment.isEnabled() }

    var webBaseURL: URL? { environment.webBaseURL() }

    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    var selectedItem: GitLabItem? { item(withID: selectedID) }

    var isProjectLoading: Bool {
        if case .loading = projectState { return true }
        return false
    }

    var visibleListIsTruncated: Bool {
        (filter == .all ? projectSnapshot : currentSnapshot)?.isTruncated ?? false
    }

    var visibleSections: [GitLabSection] { GitLabSections.make(visibleItems) }

    func isFresh(_ item: GitLabItem) -> Bool {
        relatedByID[item.id].map(environment.seenStore.isFresh) ?? false
    }

    func unreadCommentCount(_ item: GitLabItem) -> Int {
        relatedByID[item.id].map(environment.seenStore.unreadCommentCount) ?? 0
    }

    /// 整份 snapshot 的未讀總數（新單張數＋未讀留言數），不受 Workspace 篩選影響。
    var unreadTotal: Int {
        let store = environment.seenStore
        return (currentSnapshot?.items ?? []).reduce(0) { total, item in
            total + (store.isNew(item) ? 1 : 0) + store.unreadCommentCount(item)
        }
    }

    /// 整份 snapshot 依 repo 分的未讀（標題列選單），不受 Workspace 篩選影響；加總等於 `unreadTotal`。
    var unreadProjects: [IssueProjectUnread] {
        let store = environment.seenStore
        return IssueProjectUnread.make(
            items: currentSnapshot?.items ?? [], source: source,
            isNew: store.isNew, unreadCommentCount: store.unreadCommentCount)
    }

    /// 把某個 repo（不分大小寫）的單全標成已讀：標題列選單在瀏覽器開啟那個 repo 之後用。
    func markSeen(projectPath: String) {
        for item in currentSnapshot?.items ?? [] where item.projectPath.caseInsensitiveCompare(projectPath) == .orderedSame {
            environment.seenStore.markSeen(item)
        }
        notifyChange()
    }

    /// 把整份 snapshot 的單（含留言數）全標成已讀，不看 Workspace 篩選。
    /// 沒有對應 Workspace 的專案在清單裡選不到，只能用這個清掉它們的未讀。
    func markAllSeen() {
        for item in currentSnapshot?.items ?? [] {
            environment.seenStore.markSeen(item)
        }
        notifyChange()
    }

    func notesState(for id: Int) -> NotesState? { notesCache[id] }

    // MARK: 清單

    /// 讀取中再呼叫不做事；只有 `reset()`、`clearData()` 與 `cancelAll()` 會取消進行中的請求。
    func refresh() {
        guard environment.isEnabled(), let apiBaseURL = environment.apiBaseURL(), !isLoading else { return }
        let previous = currentSnapshot
        listGeneration += 1
        let generation = listGeneration
        state = .loading(previous: previous)
        notifyChange()
        let requestedAt = environment.now()
        listTask = Task {
            await load(apiBaseURL: apiBaseURL, generation: generation, previous: previous, requestedAt: requestedAt)
        }
    }

    func waitForRefresh() async {
        await listTask?.value
    }

    private func load(apiBaseURL: URL, generation: Int, previous: Snapshot?, requestedAt: Date) async {
        do throws(GitLabError) {
            let provider = try await makeProvider(apiBaseURL: apiBaseURL)
            // 目前使用者失敗不影響清單，只是不顯示「你」。
            let observesActivity = onIssueComment != nil || onIssueAssignment != nil || isAutoDraftEnabled()
            let shouldFetchUser = me == nil || environment.refetchesUserEachRefresh || observesActivity
            let userTask: Task<GitLabUser?, Never>? = shouldFetchUser
                ? Task { try? await provider.currentUser() } : nil
            let list: GitLabItemList
            do throws(GitLabError) {
                list = try await provider.openItems()
            } catch {
                userTask?.cancel()
                throw error
            }
            let user = await userTask?.value
            guard generation == listGeneration else { return }
            let accountChanged = if let user, let me { user.id != me.id } else { false }
            if accountChanged {
                cancelProjectList(discardSnapshot: true)
                dropLoadingNotes()
                notesCache.removeAll()
                staleNoteIDs.removeAll()
            }
            if let user {
                me = user
                if suggestions.values.contains(where: { $0.request.account.id != user.id }) { cancelSuggestions() }
            }
            apply(list)
            if accountChanged { refreshProject() }
            // 重新確認帳號失敗時暫停提醒，保留上次成功同步的基準。
            if generation == listGeneration, environment.isEnabled(), let account = shouldFetchUser ? user : me {
                observeActivity(list, account: account, apiBaseURL: apiBaseURL, requestedAt: requestedAt, provider: provider)
            }
        } catch {
            guard generation == listGeneration else { return }
            if error == .cancelled {
                state = previous.map(ListState.loaded) ?? .idle
            } else {
                state = .failed(error, previous: previous)
            }
            notifyChange()
        }
    }

    private func observeActivity(
        _ list: GitLabItemList, account: GitLabUser, apiBaseURL: URL, requestedAt: Date, provider: any IssueProvider
    ) {
        let canDraft = isAutoDraftEnabled()
        var newAssignments: Set<Int> = []
        if onIssueAssignment != nil || canDraft {
            let assigned = environment.seenStore.newAssignments(in: list, apiBaseURL: apiBaseURL, accountID: account.id)
            assigned.forEach { onIssueAssignment?(IssueAssignmentNotice(item: $0)) }
            newAssignments = Set(assigned.map(\.id))
        }
        guard onIssueComment != nil || canDraft else { return }
        let queueDraft: (@MainActor (IssueDraftRequest) -> Void)?
        if canDraft {
            queueDraft = { [weak self] request in self?.queueSuggestion(request) }
        } else {
            queueDraft = nil
        }
        commentMonitor.observe(
            list.items, baseURL: apiBaseURL, account: account, requestedAt: requestedAt, provider: provider,
            newAssignments: newAssignments, draft: queueDraft,
            deliver: { [onIssueComment] in onIssueComment?($0) })
        processSuggestions()
    }

    private func apply(_ list: GitLabItemList) {
        let previousItems = visibleItems
        let previousRelated = relatedByID
        environment.seenStore.reconcile(with: list, ownerID: me?.id)
        let snapshot = Snapshot(
            items: list.items,
            isTruncated: list.isTruncated,
            fetchedAt: environment.now())
        state = .loaded(snapshot)
        relatedByID = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, $0) })
        let visibleAssignments = Set(snapshot.items.filter { item in
            !item.isClosed && item.assignees.contains { $0.id == me?.id }
        }.map(\.id))
        suggestions = suggestions.filter { id, suggestion in
            !suggestion.request.isAssignment || visibleAssignments.contains(id)
                || (list.isTruncated && relatedByID[id] == nil)
        }
        let projectIDs = Set((projectSnapshot?.items ?? []).map(\.id))
        // 專案清單仍保有這張單時，相關清單的更新不重啟它正在讀取的留言。
        let keepsProjectNotes = notesTaskItemID.map {
            projectIDs.contains($0) && (previousRelated[$0] == nil || relatedByID[$0] == nil)
        } ?? false
        if !keepsProjectNotes { dropLoadingNotes() }
        notesCache = notesCache.filter { id, state in
            if projectIDs.contains(id), relatedByID[id] == nil || (keepsProjectNotes && notesTaskItemID == id) {
                return true
            }
            guard relatedByID[id] != nil, case .loaded = state else { return false }
            return true
        }
        // 單離開相關清單時，已開始的背景重讀仍要保留舊留言，直到新內容成功回來。
        staleNoteIDs.formIntersection(notesCache.keys)
        staleNoteIDs.formUnion(notesCache.compactMap { id, state in
            guard relatedByID[id] != nil, case .loaded = state else { return nil }
            return id
        })
        rebuildVisibleItems()
        updateSelection(selectionAfterRefresh(from: previousItems))
        notifyChange()
    }

    // MARK: 專案清單

    /// 只有「全部」開著時才有需求；背景更新走 `refresh()`。
    func refreshProject() {
        guard projectListIsActive, filter == .all, case .project(let path) = visibility,
              isEnabled, let apiBaseURL = environment.apiBaseURL(), !isProjectLoading else { return }
        let previousState = projectState
        projectGeneration += 1
        let generation = projectGeneration
        projectState = .loading(previous: projectSnapshot)
        projectTask = Task {
            let result: Result<GitLabItemList, GitLabError>
            do throws(GitLabError) {
                let provider = try await makeProvider(apiBaseURL: apiBaseURL)
                guard !Task.isCancelled else { return }
                result = .success(try await provider.projectItems(projectPath: path))
            } catch {
                result = .failure(error)
            }
            guard generation == projectGeneration, visibility == .project(path),
                  projectListIsActive, filter == .all, isEnabled, environment.apiBaseURL() == apiBaseURL else { return }
            projectTask = nil
            switch result {
            case .success(let list):
                let previousItems = visibleItems
                let snapshot = Snapshot(items: list.items, isTruncated: list.isTruncated, fetchedAt: environment.now())
                projectState = .loaded(snapshot)
                markProjectNotesForReload(list.items)
                rebuildVisibleItems()
                updateSelection(selectionAfterRefresh(from: previousItems))
                pruneNotes()
            case .failure(.cancelled):
                projectState = previousState
            case .failure(let error):
                projectState = .failed(error, previous: projectSnapshot)
            }
            onChange?()
        }
        onChange?()
    }

    private func cancelProjectList(discardSnapshot: Bool) {
        projectGeneration += 1
        projectTask?.cancel()
        projectTask = nil
        if discardSnapshot {
            projectState = .idle
        } else if isProjectLoading {
            projectState = projectSnapshot.map(ListState.loaded) ?? .idle
        }
    }

    private func pruneNotes() {
        let projectIDs = Set((projectSnapshot?.items ?? []).map(\.id))
        notesCache = notesCache.filter { id, _ in relatedByID[id] != nil || projectIDs.contains(id) }
        staleNoteIDs.formIntersection(notesCache.keys)
    }

    private func markProjectNotesForReload(_ items: [GitLabItem]) {
        for item in items where relatedByID[item.id] == nil {
            switch notesCache[item.id] {
            case .loaded?: staleNoteIDs.insert(item.id)
            case .failed?: notesCache[item.id] = nil
            case .loading?, nil: break
            }
        }
    }

    // MARK: 篩選

    func setVisibility(_ visibility: Visibility, projectListIsActive: Bool = false) {
        let changed = visibility != self.visibility
        let wasActive = self.projectListIsActive
        self.projectListIsActive = projectListIsActive
        if changed {
            cancelProjectList(discardSnapshot: true)
            self.visibility = visibility
            applyVisibility()
            pruneNotes()
        } else if wasActive && !projectListIsActive {
            cancelProjectList(discardSnapshot: false)
            onChange?()
        }
        if projectListIsActive && (changed || !wasActive) { refreshProject() }
    }

    func setFilter(_ filter: IssueListFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        if filter != .all { cancelProjectList(discardSnapshot: false) }
        applyVisibility()
        refreshProject()
    }

    func relatedItemInProject(withID id: Int) -> GitLabItem? {
        guard let item = relatedByID[id], case .project(let path) = visibility,
              item.projectPath.caseInsensitiveCompare(path) == .orderedSame else { return nil }
        return item
    }

    /// 原選取還看得到就留著，否則自動選第一張，這時不算已讀。
    private func applyVisibility() {
        rebuildVisibleItems()
        let keptID = selectedID.flatMap { visibleByID[$0]?.id }
        updateSelection(keptID ?? firstPreferringOpen(displayOrder(of: visibleItems))?.id)
        onChange?()
    }

    private func rebuildVisibleItems() {
        let related = currentSnapshot?.items ?? []
        switch visibility {
        case .all:
            visibleItems = related
        case .project(let path):
            let matching = related.filter { $0.projectPath.caseInsensitiveCompare(path) == .orderedSame }
            switch filter {
            case .related:
                visibleItems = matching
            case .assignedToMe:
                visibleItems = matching.filter { item in item.assignees.contains { $0.id == me?.id } }
            case .all:
                let matchingIDs = Set(matching.map(\.id))
                visibleItems = matching + (projectSnapshot?.items ?? []).compactMap { item in
                    matchingIDs.contains(item.id) ? nil : (relatedByID[item.id] ?? item)
                }
            }
        case .hidden:
            visibleItems = []
        }
        visibleByID = Dictionary(uniqueKeysWithValues: visibleItems.map { ($0.id, $0) })
    }

    /// 原選取消失時，優先選舊清單同一段裡下一張還看得到的單。
    private func selectionAfterRefresh(from previousItems: [GitLabItem]) -> Int? {
        if let selectedID, visibleByID[selectedID] != nil { return selectedID }
        if let selectedID, let section = GitLabSections.make(previousItems).first(where: { $0.items.contains { $0.id == selectedID } }),
           let index = section.items.firstIndex(where: { $0.id == selectedID }),
           let next = section.items[(index + 1)...].first(where: { visibleByID[$0.id] != nil }) {
            return next.id
        }
        return firstPreferringOpen(displayOrder(of: visibleItems))?.id
    }

    private func updateSelection(_ id: Int?) {
        if id != selectedID {
            dropLoadingNotes()
            selectedID = id
        }
        loadNotesIfNeeded()
    }

    // MARK: 選取與留言

    /// 只有使用者主動選取才算已讀（D5）；自動選第一張與重新整理後保留都不算。
    func select(_ id: Int?, byUser: Bool) {
        guard id == nil || item(withID: id) != nil else { return }
        if byUser, let id, let item = relatedByID[id] { environment.seenStore.markSeen(item) }
        updateSelection(id)
        notifyChange()
    }

    func postState(for key: IssueReplyKey) -> IssuePostState { postStates[key] ?? .idle }

    func draft(for key: IssueReplyKey) -> String? { drafts[key] }

    /// 空字串等於沒有草稿。只記下來、不通知畫面（打字的那個畫面已經是最新的）。
    func setDraft(_ text: String, for key: IssueReplyKey) {
        drafts[key] = text.isEmpty ? nil : text
        if text.isEmpty { adoptedDrafts[key] = nil }
    }

    func suggestion(for itemID: Int) -> IssueDraftResult? {
        relatedByID[itemID] == nil ? nil : suggestions[itemID]?.result
    }

    func canAdoptSuggestion(for itemID: Int) -> Bool {
        adoptBlock(for: itemID) == nil
    }

    func adoptBlock(for itemID: Int) -> IssueSuggestionAdoptBlock? {
        guard relatedByID[itemID] != nil, let suggestion = suggestions[itemID],
              case .ready = suggestion.result else { return .unavailable }
        if case .thread(let id) = suggestion.request.replyTarget {
            let state = notesCache[itemID]
            if case .failed? = state { return .notesFailed }
            guard case .loaded(let notes)? = state else { return .notesNotLoaded }
            guard notes.threads.contains(where: { $0.id == id }) else { return .threadGone }
        }
        let key = IssueReplyKey(itemID: itemID, target: suggestion.request.replyTarget)
        switch postState(for: key) {
        case .sending: return .sending
        case .uncertain: return .uncertain
        default: return drafts[key] == nil ? nil : .composerHasDraft
        }
    }

    func adoptSuggestion(for itemID: Int) -> IssueReplyTarget? {
        guard selectedItem?.id == itemID, canAdoptSuggestion(for: itemID),
              let suggestion = suggestions[itemID], case .ready(let draft) = suggestion.result else { return nil }
        let target = suggestion.request.replyTarget
        let key = IssueReplyKey(itemID: itemID, target: target)
        drafts[key] = draft.body
        adoptedDrafts[key] = suggestion.request
        suggestions[itemID] = nil
        if case .thread(let id) = target { expandedThreadIDs[itemID] = id }
        notifyChange()
        return target
    }

    private func queueSuggestion(_ request: IssueDraftRequest) {
        guard isAutoDraftEnabled(), me?.id == request.account.id,
              !request.isAssignment || stillAssigned(request) else { return }
        suggestions[request.item.id] = SuggestedReply(request: request)
        notifyChange()
        processSuggestions()
    }

    private func processSuggestions() {
        guard isAutoDraftEnabled(), draftTask == nil, nextSuggestion(excluding: [:]) != nil else { return }
        let drafter = issueDrafter
        draftTask = Task { [weak self] in
            var attempted: [Int: IssueDraftRequest] = [:]
            while !Task.isCancelled, self?.isAutoDraftEnabled() == true,
                  let request = self?.nextSuggestion(excluding: attempted) {
                let id = request.item.id
                attempted[id] = request
                let result = await drafter.draft(request)
                guard !Task.isCancelled, let self else { break }
                if self.suggestions[id]?.request == request {
                    self.suggestions[id]?.result = result
                    self.notifyChange()
                }
            }
            if !Task.isCancelled { self?.draftTask = nil }
        }
    }

    private func nextSuggestion(excluding attempted: [Int: IssueDraftRequest]) -> IssueDraftRequest? {
        suggestions.values.lazy.filter { suggestion in
            (suggestion.result == .busy || suggestion.result == .waitingForUsage)
                && attempted[suggestion.request.item.id] != suggestion.request
        }.map(\.request).max { $0.date < $1.date }
    }

    private func stillAssigned(_ request: IssueDraftRequest) -> Bool {
        currentSnapshot?.items.contains { item in
            item.id == request.item.id && !item.isClosed && item.assignees.contains { $0.id == request.account.id }
        } == true
    }

    private func cancelSuggestions() {
        draftTask?.cancel()
        draftTask = nil
        suggestions.removeAll()
    }

    func expandedThreadID(forItemID id: Int) -> String? { expandedThreadIDs[id] }

    /// 同一張單一次只展開一個討論串；nil 收起。不通知畫面，由呼叫的畫面自己更新。
    func setExpandedThreadID(_ threadID: String?, forItemID id: Int) {
        expandedThreadIDs[id] = threadID
    }

    /// 對目前選取的單送出；結果記在送出當下那張單的 key，之後換單或單離開清單都不受影響。
    /// 成功與「不確定」都會重新讀取留言；成功另外把自己的留言記成已讀。
    func post(_ body: String, to target: IssueReplyTarget) async -> Bool {
        guard let item = selectedItem, let apiBaseURL = environment.apiBaseURL() else { return false }
        let key = IssueReplyKey(itemID: item.id, target: target)
        guard postState(for: key) != .sending else { return false }
        setPostState(.sending, for: key)
        do throws(GitLabError) {
            let provider = try await makeProvider(apiBaseURL: apiBaseURL)
            if let adopted = adoptedDrafts[key] {
                let account = try await provider.currentUser()
                let notes = try await provider.recentNotes(for: item)
                guard environment.isEnabled(), environment.apiBaseURL() == apiBaseURL, postState(for: key) == .sending,
                      account.id == adopted.account.id,
                      notes == adopted.notes, let related = relatedByID[item.id],
                      related.title == adopted.item.title, related.description == adopted.item.description,
                      !adopted.isAssignment || stillAssigned(adopted) else { throw .replyDraftOutdated }
            }
            try await provider.postComment(body, on: item, to: target)
        } catch {
            if error == .postOutcomeUnknown {
                setPostState(.uncertain, for: key)
                reloadNotes(forItemID: item.id)
            } else if error == .replyDraftOutdated {
                setPostState(.failed(error), for: key)
                reloadNotes(forItemID: item.id)
            } else {
                setPostState(.failed(error), for: key)
            }
            return false
        }
        environment.seenStore.recordOwnComment(item)
        setPostState(.idle, for: key)
        reloadNotes(forItemID: item.id)
        return true
    }

    private func setPostState(_ state: IssuePostState, for key: IssueReplyKey) {
        postStates[key] = state == .idle ? nil : state
        notifyChange()
    }

    /// 丟掉這張單的留言快取；只有它仍是選取中的單才馬上重新讀取，否則等下次選到再讀。
    private func reloadNotes(forItemID id: Int) {
        notesCache[id] = nil
        staleNoteIDs.remove(id)
        if selectedID == id { loadNotesIfNeeded() }
        notifyChange()
    }

    func retryNotes() {
        guard let selectedID, case .failed = notesCache[selectedID] else { return }
        notesCache[selectedID] = nil
        loadNotesIfNeeded()
        notifyChange()
    }

    private func dropLoadingNotes() {
        notesTask?.cancel()
        notesTaskItemID = nil
        notesGeneration += 1
        notesCache = notesCache.filter { $0.value != .loading }
    }

    private func loadNotesIfNeeded() {
        guard let item = selectedItem, environment.isEnabled(), let apiBaseURL = environment.apiBaseURL() else { return }
        let isStale = staleNoteIDs.contains(item.id)
        guard notesCache[item.id] == nil || (isStale && notesTaskItemID != item.id) else { return }
        if !isStale { notesCache[item.id] = .loading }
        notesGeneration += 1
        let generation = notesGeneration
        notesTaskItemID = item.id
        notesTask = Task { await loadNotes(for: item, apiBaseURL: apiBaseURL, generation: generation) }
    }

    private func loadNotes(for item: GitLabItem, apiBaseURL: URL, generation: Int) async {
        let result: NotesState
        do throws(GitLabError) {
            let provider = try await makeProvider(apiBaseURL: apiBaseURL)
            result = .loaded(try await provider.recentNotes(for: item))
        } catch {
            guard generation == notesGeneration else { return }
            notesTaskItemID = nil
            // 背景重讀失敗時留著舊的留言（下次重新整理再讀）；取消則保留待重讀，下次選到再讀。
            if staleNoteIDs.contains(item.id) {
                if error != .cancelled { staleNoteIDs.remove(item.id) }
                return
            }
            notesCache[item.id] = error == .cancelled ? nil : .failed(error)
            notifyChange()
            return
        }
        guard generation == notesGeneration else { return }
        notesTaskItemID = nil
        staleNoteIDs.remove(item.id)
        notesCache[item.id] = result
        notifyChange()
    }

    // MARK: 取消與重設

    /// 關閉檢視：丟掉所有進行中的請求，讀取中的畫面退回原本的清單。
    func cancelAll() {
        projectListIsActive = false
        cancelProjectList(discardSnapshot: false)
        listGeneration += 1
        listTask?.cancel()
        dropLoadingNotes()
        if case .loading(let previous) = state {
            state = previous.map(ListState.loaded) ?? .idle
        }
        notifyChange()
    }

    /// 來源關掉（GitHub 取消勾選）：丟掉清單、使用者與留言；已讀紀錄與篩選留著，重新勾選後照舊（spec 7、D3）。
    func clearData() {
        discardData()
        notifyChange()
    }

    /// 網址改變：整個回到初始狀態，已讀紀錄也屬於舊主機，一併清掉；篩選跟著 Workspace，留著。
    /// 草稿與展開狀態也屬於舊主機的單（新主機的單 id 可能撞號），一起清掉；取消勾選（clearData）則留著。
    func reset() {
        discardData()
        drafts.removeAll()
        adoptedDrafts.removeAll()
        expandedThreadIDs.removeAll()
        (transport as? URLSessionGitLabTransport)?.invalidate()
        transport = nil
        environment.seenStore.reset()
        notifyChange()
    }

    private func discardData() {
        commentMonitor.reset()
        cancelSuggestions()
        projectListIsActive = false
        cancelProjectList(discardSnapshot: true)
        listGeneration += 1
        listTask?.cancel()
        dropLoadingNotes()
        state = .idle
        relatedByID.removeAll()
        rebuildVisibleItems()
        selectedID = nil
        me = nil
        notesCache.removeAll()
        staleNoteIDs.removeAll()
        postStates.removeAll()
    }

    // MARK: 內部

    private var currentSnapshot: Snapshot? { state.snapshot }

    private func item(withID id: Int?) -> GitLabItem? {
        id.flatMap { visibleByID[$0] }
    }

    /// 畫面上由上到下的順序（依類型分段、段內新到舊），「第一張」以這個順序為準。
    private func displayOrder(of items: [GitLabItem]) -> [GitLabItem] {
        GitLabSections.make(items).flatMap(\.items)
    }

    /// 預設選取：第一張開著的單；沒有開著的才選第一張已關閉的。
    private func firstPreferringOpen(_ orderedItems: [GitLabItem]) -> GitLabItem? {
        orderedItems.first { !$0.isClosed } ?? orderedItems.first
    }

    private func makeProvider(apiBaseURL: URL) async throws(GitLabError) -> any IssueProvider {
        let token = try await environment.tokenReader.read()
        return environment.makeProvider(apiBaseURL, token, sharedTransport())
    }

    /// `URLSessionGitLabTransport` 的 session 不會自己釋放，所以整個 board 只建一份。
    private func sharedTransport() -> any GitLabTransport {
        if let transport { return transport }
        let created = environment.makeTransport()
        transport = created
        return created
    }

    /// 比對各 repo 的明細而不只總數：總數不變、未讀換到別的 repo 時，標題列 tooltip 也要更新。
    private func notifyChange() {
        onChange?()
        let ready = readyDraftItems()
        if ready != itemsWithReadyDrafts {
            itemsWithReadyDrafts = ready
            onReadyDraftsChange?()
        }
        let projects = unreadProjects
        guard projects != lastPostedUnreadProjects else { return }
        lastPostedUnreadProjects = projects
        NotificationCenter.default.post(name: Self.unreadDidChange, object: self)
    }

    private func readyDraftItems() -> [GitLabItem] {
        guard !suggestions.isEmpty, let snapshot = currentSnapshot else { return [] }
        return snapshot.items.compactMap { item -> (GitLabItem, Date)? in
            guard let suggestion = suggestions[item.id], case .ready = suggestion.result else { return nil }
            return (item, suggestion.request.date)
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.id < rhs.0.id : lhs.1 > rhs.1
        }.map(\.0)
    }
}
