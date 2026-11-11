import Foundation

/// GitLabBoard 需要的外部依賴，測試時整組換成假的。
struct GitLabEnvironment {
    var preferences: GitLabPreferences
    var tokenReader: any GitLabTokenReading
    var makeTransport: @Sendable () -> any GitLabTransport
    var seenStore: GitLabSeenStore
    var now: () -> Date

    static var live: GitLabEnvironment {
        GitLabEnvironment(
            preferences: GitLabPreferences(),
            tokenReader: GitLabTokenReader(),
            makeTransport: { URLSessionGitLabTransport() },
            seenStore: GitLabSeenStore(),
            now: { Date() })
    }
}

/// GitLab 清單的狀態中心。清單與留言各有一個世代編號，回應回來時編號已變就丟棄，
/// 所以取消（關閉檢視、改網址、換選取）後晚到的結果不會改動畫面。
/// `GitLabSeenStore` 與 `GitLabPreferences` 沒有並行標註，只在這個 main actor 上使用。
@MainActor
final class GitLabBoard {
    struct Snapshot: Equatable {
        let sections: [GitLabSection]
        let isTruncated: Bool
        let fetchedAt: Date

        var items: [GitLabItem] { sections.flatMap(\.items) }
    }

    enum ListState: Equatable {
        case idle
        case loading(previous: Snapshot?)
        case loaded(Snapshot)
        case failed(GitLabError, previous: Snapshot?)
    }

    enum NotesState: Equatable {
        case loading
        case loaded(GitLabNotes)
        case failed(GitLabError)
    }

    private let environment: GitLabEnvironment
    private var transport: (any GitLabTransport)?
    private var listGeneration = 0
    private var notesGeneration = 0
    private var listTask: Task<Void, Never>?
    private var notesTask: Task<Void, Never>?
    private var notesCache: [Int: NotesState] = [:]

    private(set) var state: ListState = .idle
    private(set) var selectedID: Int?
    private(set) var me: GitLabUser?
    var onChange: (() -> Void)?

    init(environment: GitLabEnvironment) {
        self.environment = environment
    }

    var isConfigured: Bool { environment.preferences.baseURL != nil }

    var baseURL: URL? { environment.preferences.baseURL }

    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    var selectedItem: GitLabItem? { item(withID: selectedID) }

    func isFresh(_ item: GitLabItem) -> Bool { environment.seenStore.isFresh(item) }

    func notesState(for id: Int) -> NotesState? { notesCache[id] }

    // MARK: 清單

    /// 讀取中再呼叫不做事；只有 `reset()` 與 `cancelAll()` 會取消進行中的請求。
    func refresh() {
        guard let baseURL = environment.preferences.baseURL, !isLoading else { return }
        let previous = currentSnapshot
        listGeneration += 1
        let generation = listGeneration
        state = .loading(previous: previous)
        notifyChange()
        listTask = Task { await load(baseURL: baseURL, generation: generation, previous: previous) }
    }

    private func load(baseURL: URL, generation: Int, previous: Snapshot?) async {
        do throws(GitLabError) {
            let token = try await environment.tokenReader.read()
            let client = GitLabClient(baseURL: baseURL, token: token, transport: sharedTransport())
            // 目前使用者失敗不影響清單，只是不顯示「你」。
            let userTask: Task<GitLabUser?, Never>? = me == nil
                ? Task { try? await client.currentUser() } : nil
            let list: GitLabItemList
            do throws(GitLabError) {
                list = try await client.openItems()
            } catch {
                userTask?.cancel()
                throw error
            }
            let user = await userTask?.value
            guard generation == listGeneration else { return }
            if let user { me = user }
            apply(list, previous: previous)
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

    private func apply(_ list: GitLabItemList, previous: Snapshot?) {
        environment.seenStore.reconcile(with: list)
        let snapshot = Snapshot(
            sections: GitLabSections.make(list.items),
            isTruncated: list.isTruncated,
            fetchedAt: environment.now())
        state = .loaded(snapshot)
        notesTask?.cancel()
        notesGeneration += 1
        notesCache.removeAll()
        selectedID = selectionAfterRefresh(from: previous, to: snapshot)
        loadNotesIfNeeded()
        notifyChange()
    }

    /// 原本選的單還在就保留；不在了改選舊清單裡同一段它後面第一張還在的單，再沒有就選第一張。
    private func selectionAfterRefresh(from previous: Snapshot?, to snapshot: Snapshot) -> Int? {
        let newItems = snapshot.items
        let newIDs = Set(newItems.map(\.id))
        if let selectedID, newIDs.contains(selectedID) { return selectedID }
        if let selectedID, let section = previous?.sections.first(where: { $0.items.contains { $0.id == selectedID } }),
           let index = section.items.firstIndex(where: { $0.id == selectedID }),
           let next = section.items[(index + 1)...].first(where: { newIDs.contains($0.id) }) {
            return next.id
        }
        return newItems.first?.id
    }

    // MARK: 選取與留言

    /// 只有使用者主動選取才算已讀（D5）；自動選第一張與重新整理後保留都不算。
    func select(_ id: Int?, byUser: Bool) {
        guard id == nil || item(withID: id) != nil else { return }
        if byUser, let item = item(withID: id) { environment.seenStore.markSeen(item) }
        if id != selectedID {
            dropLoadingNotes()
            selectedID = id
        }
        loadNotesIfNeeded()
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
        notesGeneration += 1
        notesCache = notesCache.filter { $0.value != .loading }
    }

    private func loadNotesIfNeeded() {
        guard let item = selectedItem, notesCache[item.id] == nil,
              let baseURL = environment.preferences.baseURL else { return }
        notesCache[item.id] = .loading
        notesGeneration += 1
        let generation = notesGeneration
        notesTask = Task { await loadNotes(for: item, baseURL: baseURL, generation: generation) }
    }

    private func loadNotes(for item: GitLabItem, baseURL: URL, generation: Int) async {
        let result: NotesState
        do throws(GitLabError) {
            let token = try await environment.tokenReader.read()
            let client = GitLabClient(baseURL: baseURL, token: token, transport: sharedTransport())
            result = .loaded(try await client.recentNotes(for: item))
        } catch {
            guard generation == notesGeneration else { return }
            notesCache[item.id] = error == .cancelled ? nil : .failed(error)
            notifyChange()
            return
        }
        guard generation == notesGeneration else { return }
        notesCache[item.id] = result
        notifyChange()
    }

    // MARK: 取消與重設

    /// 關閉檢視：丟掉所有進行中的請求，讀取中的畫面退回原本的清單。
    func cancelAll() {
        listGeneration += 1
        listTask?.cancel()
        dropLoadingNotes()
        if case .loading(let previous) = state {
            state = previous.map(ListState.loaded) ?? .idle
        }
        notifyChange()
    }

    /// 網址改變：整個回到初始狀態，已讀紀錄也屬於舊主機，一併清掉。
    func reset() {
        listGeneration += 1
        listTask?.cancel()
        dropLoadingNotes()
        (transport as? URLSessionGitLabTransport)?.invalidate()
        transport = nil
        state = .idle
        selectedID = nil
        me = nil
        notesCache.removeAll()
        environment.seenStore.reset()
        notifyChange()
    }

    // MARK: 內部

    private var currentSnapshot: Snapshot? {
        switch state {
        case .idle: return nil
        case .loading(let previous), .failed(_, let previous): return previous
        case .loaded(let snapshot): return snapshot
        }
    }

    private func item(withID id: Int?) -> GitLabItem? {
        guard let id else { return nil }
        return currentSnapshot?.items.first { $0.id == id }
    }

    /// `URLSessionGitLabTransport` 的 session 不會自己釋放，所以整個 board 只建一份。
    private func sharedTransport() -> any GitLabTransport {
        if let transport { return transport }
        let created = environment.makeTransport()
        transport = created
        return created
    }

    private func notifyChange() { onChange?() }
}
