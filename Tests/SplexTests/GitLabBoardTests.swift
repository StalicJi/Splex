import XCTest
@testable import Splex

private typealias FakeTokenReader = GitLabFakeTokenReader
private typealias Counter = GitLabCallCounter
private typealias FakeTransport = GitLabFakeTransport
private typealias JSON = GitLabJSON

@MainActor
final class GitLabBoardTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var transport: FakeTransport!
    private var tokenCounter: Counter!
    private var transportMade: Counter!
    private var board: GitLabBoard!
    private var changeCount = 0

    override func setUp() async throws {
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        transport = FakeTransport()
        tokenCounter = Counter()
        transportMade = Counter()
        changeCount = 0
        transport.set("user", .respond(JSON.user))
        makeBoard(baseURL: URL(string: "http://gitlab.internal"))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeBoard(
        baseURL: URL?,
        seenKeys: GitLabSeenStore.Keys = .gitLab,
        configure: (inout GitLabEnvironment) -> Void = { _ in }
    ) {
        let preferences = GitLabPreferences(defaults: defaults)
        preferences.save(baseURL)
        let fake = transport!
        let made = transportMade!
        var environment = GitLabEnvironment.gitLab(
            preferences: preferences,
            tokenReader: FakeTokenReader(counter: tokenCounter),
            makeTransport: { made.increment(); return fake },
            seenStore: GitLabSeenStore(defaults: defaults, keys: seenKeys),
            now: { Date(timeIntervalSince1970: 5_000) })
        configure(&environment)
        board = GitLabBoard(environment: environment)
        board.setFilter(.related)
        board.setVisibility(.all)
        board.onChange = { [unowned self] in changeCount += 1 }
    }

    /// 讓還沒完成的 Task 有機會跑完（含不該生效的晚到結果）。
    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), line: line)
    }

    private func loadedSnapshot(line: UInt = #line) -> GitLabBoard.Snapshot? {
        guard case .loaded(let snapshot) = board.state else {
            XCTFail("state 不是 loaded：\(board.state)", line: line)
            return nil
        }
        return snapshot
    }

    private func refreshAndWait() async {
        board.refresh()
        await waitUntil { !self.board.isLoading }
    }

    func testRefreshLoadsSectionsAndBaselines() async {
        transport.set("issues", .hold)
        XCTAssertEqual(board.state, .idle)
        board.refresh()
        XCTAssertEqual(board.state, .loading(previous: nil))
        await waitUntil { self.transport.heldCount("issues") == 1 }
        transport.release("issues", json: JSON.list([JSON.issue(id: 1), JSON.issue(id: 2, kind: "issue")]))
        await waitUntil { !self.board.isLoading }

        let snapshot = loadedSnapshot()
        XCTAssertEqual(board.visibleSections.map(\.kind), [.task, .issue])
        XCTAssertEqual(snapshot?.fetchedAt, Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(board.me?.username, "me")
        XCTAssertTrue(snapshot?.items.allSatisfy { !board.isFresh($0) } ?? false)
    }

    func testRefreshWhileLoadingDoesNothing() async {
        transport.set("issues", .hold)
        board.refresh()
        await waitUntil { self.transport.heldCount("issues") == 1 }
        board.refresh()
        await settle()
        XCTAssertEqual(transport.requestCount("issues"), 1)
        XCTAssertEqual(tokenCounter.count, 1)
        transport.release("issues", json: "[]")
        await waitUntil { !self.board.isLoading }
    }

    func testFailureKeepsPreviousSnapshot() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        await refreshAndWait()
        let previous = loadedSnapshot()
        transport.set("issues", .fail(URLError(.cannotConnectToHost)))
        await refreshAndWait()
        XCTAssertEqual(board.state, .failed(.unreachable(host: "gitlab.internal"), previous: previous))
    }

    func testUserFailureDoesNotFailList() async {
        transport.set("user", .status(500))
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        await refreshAndWait()
        XCTAssertNotNil(loadedSnapshot())
        XCTAssertNil(board.me)
    }

    func testCancelledDoesNotChangeState() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        await refreshAndWait()
        let before = loadedSnapshot()
        transport.set("issues", .fail(CancellationError()))
        await refreshAndWait()
        XCTAssertEqual(board.state, .loaded(before!))
    }

    func testSelectionRules() async {
        let first = JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 2, updated: 8), JSON.issue(id: 3, updated: 7),
                               JSON.issue(id: 4, kind: "issue")])
        transport.set("issues", .respond(first))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        transport.set("discussions/3", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)

        board.select(2, byUser: true)
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 2, "原選取還在就保留")

        // 2 消失：同一段（task）裡它後面的 3
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 3, updated: 7),
                                                    JSON.issue(id: 4, kind: "issue")])))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 3)

        // 3 消失且它後面沒有了：選第一張
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 4, kind: "issue")])))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)
    }

    func testDefaultSelectionPrefersOpen() async {
        // board 的 client 用真實時間，closedAt 必須相對現在，才不會被 30 天過濾掉。
        let recentlyClosedAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3 * 86_400))
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, updated: 9, closedAt: recentlyClosedAt),
            JSON.issue(id: 2, updated: 5),
        ])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 2, "第一張開著的單優先，即使已關閉的更新")

        board.clearData()
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9, closedAt: recentlyClosedAt)])))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1, "沒有開著的單才選已關閉的第一張")
    }

    func testSelectingByUserClearsUnreadComments() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, comments: 2), JSON.issue(id: 2, updated: 2, comments: 1)])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, comments: 5), JSON.issue(id: 2, updated: 2, comments: 4)])))
        await refreshAndWait()
        let items = loadedSnapshot()?.items ?? []
        XCTAssertEqual(items.map { board.unreadCommentCount($0) }, [3, 3])

        board.select(2, byUser: true)
        XCTAssertEqual(items.map { board.unreadCommentCount($0) }, [3, 0])
    }

    func testUnreadTotalCountsNewItemsAndComments() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, comments: 1), JSON.issue(id: 2, updated: 2, comments: 0)])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.unreadTotal, 0, "第一次抓取全部當已讀")
        // 單 2 多 2 則留言、單 3 是新單
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, comments: 1), JSON.issue(id: 2, updated: 2, comments: 2), JSON.issue(id: 3, updated: 3)])))
        transport.set("discussions/3", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.unreadTotal, 3)
        board.select(2, byUser: true)
        XCTAssertEqual(board.unreadTotal, 1)
        board.select(3, byUser: true)
        XCTAssertEqual(board.unreadTotal, 0)
    }

    func testUnreadTotalIgnoresVisibility() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, project: "g/p")])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, project: "g/p", comments: 2), JSON.issue(id: 2, project: "g/q")])))
        await refreshAndWait()
        board.setVisibility(.hidden)
        XCTAssertEqual(board.unreadTotal, 3)
        board.setVisibility(.project("g/p"))
        XCTAssertEqual(board.unreadTotal, 3)
    }

    func testUnreadDidChangeIsPosted() async {
        var received: [ObjectIdentifier] = []
        let token = NotificationCenter.default.addObserver(
            forName: GitLabBoard.unreadDidChange, object: nil, queue: nil
        ) { notification in
            guard let sender = notification.object.map({ ObjectIdentifier($0 as AnyObject) }) else { return }
            MainActor.assumeIsolated { received.append(sender) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        XCTAssertTrue(received.isEmpty, "unreadTotal 沒變不發")
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1), JSON.issue(id: 2, updated: 2)])))
        await refreshAndWait()
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first, ObjectIdentifier(board))
    }

    func testMarkAllSeenClearsUnreadIncludingComments() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1), JSON.issue(id: 2, project: "g/q")])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, comments: 2), JSON.issue(id: 2, project: "g/q"), JSON.issue(id: 3, project: "g/r", comments: 1)])))
        transport.set("discussions/3", .respond("[]"))
        await refreshAndWait()
        board.setVisibility(.project("g/p"))
        XCTAssertEqual(board.unreadTotal, 4, "前提：未讀包含目前篩選以外的專案（2 則留言＋新單 1 張與它的 1 則留言）")

        board.markAllSeen()

        XCTAssertEqual(board.unreadTotal, 0)
        let items = loadedSnapshot()?.items ?? []
        XCTAssertTrue(items.allSatisfy { !board.isFresh($0) && board.unreadCommentCount($0) == 0 })
    }

    func testMarkAllSeenPostsUnreadDidChangeOnce() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, comments: 2)])))
        await refreshAndWait()
        var postCount = 0
        let token = NotificationCenter.default.addObserver(
            forName: GitLabBoard.unreadDidChange, object: board, queue: nil
        ) { _ in MainActor.assumeIsolated { postCount += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }

        board.markAllSeen()
        XCTAssertEqual(postCount, 1)
        board.markAllSeen()
        XCTAssertEqual(postCount, 1, "已經全部已讀就不再發")
    }

    // MARK: 分 repo 未讀（標題列選單）

    private func respondNotes(_ ids: [Int]) {
        for id in ids { transport.set("discussions/\(id)", .respond("[]")) }
    }

    /// 單 1（g/p）多 2 則留言、單 3（G/P，大小寫不同）是新單、單 4（g/r）是帶 1 則留言的新單、單 2 沒變。
    private func loadMixedUnread() async {
        respondNotes([1, 2, 3, 4])
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, project: "g/p"), JSON.issue(id: 2, project: "g/q")])))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, updated: 1, project: "g/p", comments: 2),
            JSON.issue(id: 2, project: "g/q"),
            JSON.issue(id: 3, updated: 3, project: "G/P"),
            JSON.issue(id: 4, updated: 4, project: "g/r", comments: 1)])))
        await refreshAndWait()
    }

    func testUnreadProjectsGroupByPathIgnoringCase() async {
        await loadMixedUnread()

        let projects = board.unreadProjects
        XCTAssertEqual(projects.map(\.path), ["g/r", "g/p"], "最近動態新到舊；沒有未讀的 g/q 不列；名稱用第一張單的大小寫")
        XCTAssertEqual(projects.map(\.newCount), [1, 1])
        XCTAssertEqual(projects.map(\.unreadCommentCount), [1, 2])
        XCTAssertEqual(projects.map(\.source), [.gitLab, .gitLab])
        XCTAssertEqual(projects.reduce(0) { $0 + $1.total }, board.unreadTotal, "各 repo 加總等於紅圈")
        XCTAssertEqual(projects.first?.projectURL, URL(string: "http://gitlab.internal/g/r"))
    }

    func testMarkSeenInProjectClearsOnlyThatProject() async {
        await loadMixedUnread()

        board.markSeen(projectPath: "G/P")

        XCTAssertEqual(board.unreadProjects.map(\.path), ["g/r"], "不分大小寫，同一個 repo 的單全部標已讀")
        XCTAssertEqual(board.unreadTotal, 2)
    }

    /// 總數沒變、但未讀換到別的 repo 時也要通知，標題列 tooltip 的分 repo 數字才會跟上。
    func testUnreadDidChangeIsPostedWhenBreakdownChanges() async {
        respondNotes([1, 2])
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, project: "g/p"), JSON.issue(id: 2, project: "g/q")])))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, project: "g/p", comments: 1), JSON.issue(id: 2, project: "g/q")])))
        await refreshAndWait()
        XCTAssertEqual(board.unreadTotal, 1, "前提")
        var postCount = 0
        let token = NotificationCenter.default.addObserver(
            forName: GitLabBoard.unreadDidChange, object: board, queue: nil
        ) { _ in MainActor.assumeIsolated { postCount += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }

        transport.set("issues", .respond(JSON.list([JSON.issue(id: 2, project: "g/q", comments: 1)])))
        await refreshAndWait()

        XCTAssertEqual(board.unreadTotal, 1, "總數沒變")
        XCTAssertEqual(board.unreadProjects.map(\.path), ["g/q"])
        XCTAssertEqual(postCount, 1)
    }

    func testMarkAllSeenWithoutDataDoesNothing() {
        board.markAllSeen()
        XCTAssertEqual(board.unreadTotal, 0)
    }

    func testOnlyUserSelectionMarksSeen() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 1), JSON.issue(id: 2, updated: 2)])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        // 建立基準後，單有新動態才會亮點
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 11), JSON.issue(id: 2, updated: 12)])))
        await refreshAndWait()
        let items = loadedSnapshot()?.items ?? []
        XCTAssertEqual(board.selectedID, 2, "自動選取")
        XCTAssertTrue(items.allSatisfy { board.isFresh($0) }, "自動選取與保留都不算已讀")

        board.select(2, byUser: true)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        XCTAssertFalse(board.isFresh(byID[2]!))
        XCTAssertTrue(board.isFresh(byID[1]!))
    }

    private func isLoaded(_ id: Int) -> Bool {
        if case .loaded = board.notesState(for: id) { return true } else { return false }
    }

    private func firstBody(_ id: Int) -> String? {
        guard case .loaded(let notes) = board.notesState(for: id) else { return nil }
        return notes.threads.first?.notes.first?.body
    }

    /// 重新整理清單後，讀好的留言先留著（畫面不閃成讀取中、還能送出），背景重讀，新的回來才換掉。
    func testNotesFetchedOnceAndRefetchedInBackgroundOnRefresh() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 2, updated: 8)])))
        transport.set("discussions/1", .respond(JSON.discussions("a")))
        transport.set("discussions/2", .respond(JSON.discussions("b")))
        await refreshAndWait()
        await waitUntil { self.transport.requestCount("discussions/1") == 1 && self.isLoaded(1) }
        board.select(2, byUser: true)
        await waitUntil { self.transport.requestCount("discussions/2") == 1 }
        board.select(2, byUser: true)
        await settle()
        XCTAssertEqual(transport.requestCount("discussions/2"), 1)
        await waitUntil { self.firstBody(2) == "b" }

        transport.set("discussions/2", .hold)
        await refreshAndWait()
        await waitUntil { self.transport.heldCount("discussions/2") == 1 }
        XCTAssertTrue(isLoaded(2), "背景重讀期間留著舊的留言")
        XCTAssertTrue(isLoaded(1), "沒選到的單也先留著")
        board.select(2, byUser: true)
        await settle()
        XCTAssertEqual(transport.requestCount("discussions/2"), 2, "重讀中不重複送出")
        transport.release("discussions/2", json: JSON.discussions("b2"))
        await waitUntil { self.firstBody(2) == "b2" }

        board.select(1, byUser: true)
        await waitUntil { self.transport.requestCount("discussions/1") == 2 }
        XCTAssertTrue(isLoaded(1))
    }

    func testBackgroundRefetchFailureKeepsShownNotes() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9)])))
        transport.set("discussions/1", .respond(JSON.discussions("a")))
        await refreshAndWait()
        await waitUntil { self.isLoaded(1) }
        let before = board.notesState(for: 1)

        transport.set("discussions/1", .fail(URLError(.cannotConnectToHost)))
        await refreshAndWait()
        await waitUntil { self.transport.requestCount("discussions/1") == 2 }
        await settle()
        XCTAssertEqual(board.notesState(for: 1), before, "背景重讀失敗不蓋掉已讀好的留言")
    }

    func testLateNotesForPreviousSelectionAreDropped() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 2, updated: 8)])))
        transport.set("discussions/1", .hold)
        transport.set("discussions/2", .respond(JSON.discussions("b")))
        await refreshAndWait()
        await waitUntil { self.transport.heldCount("discussions/1") == 1 }
        board.select(2, byUser: true)
        await waitUntil { if case .loaded = self.board.notesState(for: 2) { return true } else { return false } }
        let changesBefore = changeCount
        transport.release("discussions/1", json: JSON.discussions("a"))
        await settle()
        XCTAssertNil(board.notesState(for: 1))
        XCTAssertEqual(changeCount, changesBefore)
    }

    func testCloseCancelsAndIgnoresLateResults() async {
        transport.set("issues", .hold)
        board.refresh()
        await waitUntil { self.transport.heldCount("issues") == 1 }
        board.cancelAll()
        XCTAssertEqual(board.state, .idle)
        let changesBefore = changeCount
        transport.release("issues", json: JSON.list([JSON.issue(id: 1)]))
        await settle()
        XCTAssertEqual(board.state, .idle)
        XCTAssertNil(board.selectedID)
        XCTAssertEqual(changeCount, changesBefore)
    }

    func testResetCancelsAndClears() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 2)])))
        await refreshAndWait()
        XCTAssertTrue(board.isFresh(loadedSnapshot()!.items[0]))

        transport.set("issues", .hold)
        board.refresh()
        await waitUntil { self.transport.heldCount("issues") == 1 }
        board.reset()
        XCTAssertEqual(board.state, .idle)
        XCTAssertNil(board.selectedID)
        XCTAssertNil(board.me)
        transport.release("issues", json: JSON.list([JSON.issue(id: 7)]))
        await settle()
        XCTAssertEqual(board.state, .idle, "舊主機的晚到結果被丟棄")
        XCTAssertNil(board.selectedID)
        XCTAssertFalse(board.isFresh(JSON_item(updated: 100)), "已讀紀錄已重設，沒有基準就不算新動態")
    }

    func testNotConfiguredRefreshDoesNothing() async {
        makeBoard(baseURL: nil)
        XCTAssertFalse(board.isEnabled)
        board.refresh()
        await settle()
        XCTAssertEqual(board.state, .idle)
        XCTAssertEqual(tokenCounter.count, 0)
        XCTAssertEqual(transport.requestCount("issues"), 0)
        XCTAssertEqual(transportMade.count, 0)
    }

    func testTwoRefreshesUseOneTransport() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        await refreshAndWait()
        XCTAssertEqual(transportMade.count, 1)
        board.reset()
        transport.set("issues", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(transportMade.count, 2, "reset 後丟掉舊的，重新建立")
    }

    // MARK: 篩選與選取（spec 5.3）

    /// group/a 的 1、2 與 group/b 的 3、4；同一段內越新的排越前面。
    private func respondWithTwoProjects() {
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, updated: 9, project: "group/a"), JSON.issue(id: 2, updated: 8, project: "group/a"),
            JSON.issue(id: 3, updated: 7, project: "group/b"), JSON.issue(id: 4, updated: 6, project: "group/b"),
        ])))
        for id in 1...4 { transport.set("discussions/\(id)", .respond("[]")) }
    }

    private var visibleIDs: [Int] { board.visibleSections.flatMap(\.items).map(\.id) }

    func testVisibilityFiltersSectionsAndSelection() async {
        respondWithTwoProjects()
        await refreshAndWait()
        XCTAssertEqual(board.selectedItem?.id, 1)

        board.setVisibility(.project("group/b"))
        XCTAssertEqual(board.visibility, .project("group/b"))
        XCTAssertEqual(visibleIDs, [3, 4])
        XCTAssertEqual(board.visibleItems.map(\.id).sorted(), [3, 4])
        XCTAssertEqual(board.selectedItem?.id, 3, "原選取看不到了，改選 b 最新那張")

        board.select(1, byUser: true)
        XCTAssertEqual(board.selectedItem?.id, 3, "看不到的單不能選")

        board.setVisibility(.hidden)
        XCTAssertNil(board.selectedItem)
        XCTAssertNil(board.selectedID)
        XCTAssertTrue(board.visibleSections.isEmpty)
        XCTAssertTrue(board.visibleItems.isEmpty)
    }

    func testProjectMatchIsCaseInsensitive() async {
        respondWithTwoProjects()
        board.setVisibility(.project("GROUP/B"))
        await refreshAndWait()
        XCTAssertEqual(visibleIDs, [3, 4])
        XCTAssertEqual(board.selectedItem?.id, 3)
    }

    func testRefreshNeverSelectsOtherProject() async {
        respondWithTwoProjects()
        board.setVisibility(.project("group/b"))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 3, "重新整理後只在 b 裡選第一張")
        board.select(4, byUser: true)

        // 4 不見了：它在 b 裡已經是最後一張，改選 b 剩下的 3，不能跳去 a。
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, updated: 9, project: "group/a"), JSON.issue(id: 2, updated: 8, project: "group/a"),
            JSON.issue(id: 3, updated: 7, project: "group/b"),
        ])))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 3)

        // b 全部不見：沒有選取，也不替 a 的單抓留言。
        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, updated: 9, project: "group/a"), JSON.issue(id: 2, updated: 8, project: "group/a"),
        ])))
        await refreshAndWait()
        await settle()
        XCTAssertNil(board.selectedID)
        XCTAssertNil(board.selectedItem)
        XCTAssertEqual(transport.requestCount("discussions/1"), 0)
        XCTAssertEqual(transport.requestCount("discussions/2"), 0)
    }

    func testSwitchingVisibilityLoadsNotesOnlyOnSelectionChange() async {
        respondWithTwoProjects()
        board.setVisibility(.project("group/a"))
        await refreshAndWait()
        await waitUntil { self.transport.requestCount("discussions/1") == 1 }

        board.setVisibility(.project("group/b"))
        await waitUntil { self.transport.requestCount("discussions/3") == 1 }
        let changesBefore = changeCount
        board.setVisibility(.project("group/b"))
        await settle()
        XCTAssertEqual(transport.requestCount("discussions/3"), 1, "同一個 visibility 不重抓")
        XCTAssertEqual(changeCount, changesBefore, "同一個 visibility 不做事")

        // 兩個專案都看得到時原選取還在，選取沒變就不抓留言。
        board.setVisibility(.all)
        await settle()
        XCTAssertEqual(board.selectedID, 3)
        XCTAssertEqual(transport.requestCount("discussions/1"), 1)
        XCTAssertEqual(transport.requestCount("discussions/3"), 1)
    }

    func testDisabledSourceDoesNotFetch() async {
        makeBoard(baseURL: URL(string: "http://gitlab.internal")) { $0.isEnabled = { false } }
        XCTAssertFalse(board.isEnabled)
        board.refresh()
        await settle()
        XCTAssertEqual(board.state, .idle)
        XCTAssertEqual(tokenCounter.count, 0)
        XCTAssertEqual(transport.requestCount("issues"), 0)
        XCTAssertEqual(transportMade.count, 0)
    }

    func testUsesProviderFromEnvironment() async {
        let apiURL = URL(string: "http://api.internal")!
        let recorder = GitLabURLRecorder()
        makeBoard(baseURL: URL(string: "http://gitlab.internal")) { environment in
            environment.source = .gitHub
            environment.apiBaseURL = { apiURL }
            environment.webBaseURL = { URL(string: "http://web.internal") }
            environment.makeProvider = { url, token, transport in
                recorder.record(url)
                return GitLabClient(baseURL: url, token: token, transport: transport)
            }
        }
        XCTAssertEqual(board.source, .gitHub)
        XCTAssertEqual(board.webBaseURL, URL(string: "http://web.internal"))
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        await waitUntil { self.transport.requestCount("discussions/1") == 1 }
        XCTAssertFalse(recorder.urls.isEmpty)
        XCTAssertTrue(recorder.urls.allSatisfy { $0 == apiURL }, "清單與留言都用 apiBaseURL：\(recorder.urls)")
        XCTAssertEqual(transport.lastURL("issues")?.host, "api.internal")
    }

    func testRefetchUserEachRefreshAndResetSeenOnAccountChange() async {
        makeBoard(baseURL: URL(string: "http://gitlab.internal"), seenKeys: .gitHub) {
            $0.refetchesUserEachRefresh = true
        }
        transport.set("user", .respond(JSON.user(id: 1)))
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 1), JSON.issue(id: 2, updated: 2)])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.me?.id, 1)

        transport.set("user", .respond(JSON.user(id: 2)))
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 11), JSON.issue(id: 2, updated: 12)])))
        await refreshAndWait()
        XCTAssertEqual(transport.requestCount("user"), 2)
        XCTAssertEqual(board.me?.id, 2)
        XCTAssertTrue(loadedSnapshot()?.items.allSatisfy { !board.isFresh($0) } ?? false,
                      "換帳號後重新建立基準，舊帳號的已讀紀錄不算")
        XCTAssertEqual(defaults.integer(forKey: "SplexGitHubSeenOwner"), 2)
        XCTAssertNil(defaults.object(forKey: "SplexGitLabSeen"))
    }

    func testClearDataKeepsSeenAndVisibility() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 1, project: "group/a")])))
        transport.set("discussions/1", .respond("[]"))
        board.setVisibility(.project("group/a"))
        await refreshAndWait()
        XCTAssertNotNil(board.me)
        let seenBefore = defaults.dictionary(forKey: "SplexGitLabSeen") as? [String: Double]
        XCTAssertNotNil(seenBefore)

        board.clearData()
        XCTAssertEqual(board.state, .idle)
        XCTAssertNil(board.me)
        XCTAssertNil(board.selectedID)
        XCTAssertNil(board.notesState(for: 1))
        XCTAssertEqual(board.visibility, .project("group/a"))
        XCTAssertEqual(defaults.dictionary(forKey: "SplexGitLabSeen") as? [String: Double], seenBefore)
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 99, project: "group/a")])))
        await refreshAndWait()
        XCTAssertTrue(board.isFresh(GitLabTestFixtures.item(id: 99)), "基準還在，沒看過的單仍算新動態")
    }

    func testResetKeepsVisibility() async {
        board.setVisibility(.project("group/a"))
        board.reset()
        XCTAssertEqual(board.visibility, .project("group/a"))
    }

    // MARK: 送出留言

    private func loadOneItemForPosting(comments: Int = 1) async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9, comments: comments)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        await waitUntil { self.transport.requestCount("discussions/1") == 1 }
    }

    private let newCommentKey = IssueReplyKey(itemID: 1, target: .newComment)

    func testGitHubReportsNewAssignmentWithoutCommentsWhileBoardIsHidden() async {
        let github = GitLabBoard(environment: .fakeGitHub(transport: transport, defaults: defaults))
        transport.set("user", .respond(GitHubTestJSON.user))
        transport.set("issues", .respond("[]"))
        var assignments: [IssueAssignmentNotice] = []
        var commentReceived = false
        github.onIssueAssignment = { assignments.append($0) }
        github.onIssueComment = { _ in commentReceived = true }
        github.refresh()
        await github.waitForRefresh()

        let issue = GitHubJSON.issue(
            id: 501, number: 34, repo: "octo/device", assignees: #"[{"id":2,"login":"bob"},{"id":9,"login":"me"}]"#)
        transport.set("issues", .respond(GitHubJSON.list([issue])))
        transport.set("user", .status(503))
        github.refresh()
        await github.waitForRefresh()
        XCTAssertTrue(assignments.isEmpty, "帳號未確認時先保留指派基準")

        transport.set("user", .respond(GitHubTestJSON.user))
        for _ in 0..<2 {
            github.refresh()
            await github.waitForRefresh()
        }
        XCTAssertTrue(github.visibleItems.isEmpty)
        XCTAssertEqual(assignments.map(\.reference), ["octo/device#34"])
        XCTAssertEqual(assignments.first?.target.itemID, 501)
        XCTAssertEqual(assignments.first?.target.webURL?.absoluteString, "https://github.com/octo/device/issues/34")
        XCTAssertFalse(commentReceived)
        XCTAssertNil(github.suggestion(for: 501))
        XCTAssertEqual(transport.requestCount("/repos/octo/device/issues/34/comments"), 0)
    }

    func testNewAssignmentPreparesDraftWithoutCommentsOrSending() async {
        let github = GitLabBoard(environment: .fakeGitHub(transport: transport, defaults: defaults))
        github.isAutoDraftEnabled = { true }
        github.issueDrafter = IssueReplyDrafter(usage: { provider in
            AgentUsage(provider: provider, fiveHour: AgentUsageWindow(usedPercent: 30, resetsAt: nil),
                       weekly: nil, updatedAt: Date())
        }, run: { provider, prompt in
            XCTAssertEqual(provider, .claude)
            XCTAssertTrue(prompt.contains(#""trigger":"assignment""#))
            XCTAssertTrue(prompt.contains("@me 請協助驗證"))
            return #"{"body":"收到，等新版就緒後我再配合驗證。","toConfirm":""}"#
        })
        transport.set("user", .respond(GitHubTestJSON.user))
        transport.set("issues", .respond("[]"))
        github.refresh()
        await github.waitForRefresh()
        let item = GitHubJSON.issue(
            id: 501, number: 34, repo: "octo/device", body: "@me 請協助驗證", assignees: #"[{"id":9,"login":"me"}]"#)
        let comments = "/repos/octo/device/issues/34/comments"
        transport.set("issues", .respond(GitHubJSON.list([item])))
        transport.set(comments, .respond("[]"))
        github.refresh()
        await github.waitForRefresh()
        await waitUntil { github.itemsWithReadyDrafts.map(\.id) == [501] }
        XCTAssertTrue(github.visibleItems.isEmpty)
        XCTAssertEqual(transport.requestCount(comments), 1)
        XCTAssertEqual(transport.postCount(comments), 0)

        github.setVisibility(.all)
        XCTAssertEqual(github.adoptSuggestion(for: 501), .newComment)
        let key = IssueReplyKey(itemID: 501, target: .newComment)
        XCTAssertEqual(github.draft(for: key), "@alice\n\n收到，等新版就緒後我再配合驗證。")
        XCTAssertEqual(transport.postCount(comments), 0)

        transport.set("issues", .respond(GitHubJSON.list([GitHubJSON.issue(id: 501, number: 34, repo: "octo/device")])))
        github.refresh()
        await github.waitForRefresh()
        let posted = await github.post("原草稿", to: .newComment)
        XCTAssertFalse(posted)
        XCTAssertEqual(github.postState(for: key), .failed(.replyDraftOutdated))
        XCTAssertEqual(transport.postCount(comments), 0)
    }

    private func loadSuggestedReply(updated: Int = 1) async {
        board.onIssueComment = { _ in }
        board.isAutoDraftEnabled = { true }
        board.issueDrafter = IssueReplyDrafter(usage: { provider in
            AgentUsage(provider: provider, fiveHour: AgentUsageWindow(usedPercent: 20, resetsAt: nil),
                       weekly: nil, updatedAt: Date())
        }, run: { _, _ in #"{"body":"已收到，會先核對版本。","toConfirm":""}"# })
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: updated, comments: 1)])))
        transport.set("discussions/1", .respond(JSON.discussions("請 @me 核對版本")))
        await refreshAndWait()
        await waitUntil { self.board.canAdoptSuggestion(for: 1) }
    }

    func testSuggestionAdoptBlockTracksTargetComposerAndThread() async {
        XCTAssertEqual(board.adoptBlock(for: 1), .unavailable)
        await loadSuggestedReply()
        let target = IssueReplyTarget.thread("d1")
        let key = IssueReplyKey(itemID: 1, target: target)
        let endpoint = "discussions/1/d1/notes"
        XCTAssertNil(board.adoptBlock(for: 1))
        board.setDraft("回覆", for: key)
        XCTAssertEqual(board.adoptBlock(for: 1), .composerHasDraft)

        transport.set(endpoint, .fail(URLError(.timedOut)))
        _ = await board.post("回覆", to: target)
        await waitUntil { self.board.adoptBlock(for: 1) == .uncertain }

        transport.set(endpoint, .hold)
        transport.set("discussions/1", .respond("[]"))
        let posting = Task { await self.board.post("回覆", to: target) }
        await waitUntil { self.transport.heldCount(endpoint) == 1 }
        XCTAssertEqual(board.adoptBlock(for: 1), .sending)
        transport.release(endpoint, json: "{}")
        _ = await posting.value
        await refreshAndWait()
        await waitUntil { self.board.adoptBlock(for: 1) == .threadGone }
    }

    func testSuggestionAdoptBlockAfterNotesFailureAndRetry() async {
        await loadSuggestedReply()
        transport.set("notes/1", .status(201))
        transport.set("discussions/1", .status(500))
        _ = await board.post("另一則留言", to: .newComment)
        await waitUntil {
            if case .failed? = self.board.notesState(for: 1) { return true }
            return false
        }
        XCTAssertEqual(board.adoptBlock(for: 1), .notesFailed)
        XCTAssertFalse(board.canAdoptSuggestion(for: 1))

        transport.set("discussions/1", .hold)
        board.retryNotes()
        XCTAssertEqual(board.adoptBlock(for: 1), .notesNotLoaded)
        await waitUntil { self.transport.heldCount("discussions/1") == 1 }
        transport.release("discussions/1", json: JSON.discussions("請 @me 核對版本"))
        await waitUntil { self.isLoaded(1) }
        XCTAssertNil(board.adoptBlock(for: 1))
    }

    func testSuggestionAndAdoptionDoNotPostUntilExplicitSend() async {
        await loadSuggestedReply()
        let target = IssueReplyTarget.thread("d1")
        let key = IssueReplyKey(itemID: 1, target: target)
        let endpoint = "discussions/1/d1/notes"
        transport.set(endpoint, .status(201))

        board.setDraft("我自己寫的內容", for: key)
        XCTAssertNil(board.adoptSuggestion(for: 1))
        XCTAssertEqual(board.draft(for: key), "我自己寫的內容")
        board.setDraft("", for: key)
        XCTAssertEqual(board.adoptSuggestion(for: 1), target)
        XCTAssertEqual(board.draft(for: key), "@alice\n\n已收到，會先核對版本。")
        XCTAssertEqual(transport.postCount(endpoint), 0)

        let posted = await board.post("我確認過的正文", to: target)
        XCTAssertTrue(posted)
        XCTAssertEqual(transport.postCount(endpoint), 1)
    }

    func testReadyDraftListSurvivesClosingCoverAndUpdatesOnAdoption() async {
        var readyIDs: [[Int]] = []
        board.onReadyDraftsChange = { [weak board] in readyIDs.append(board?.itemsWithReadyDrafts.map(\.id) ?? []) }
        await loadSuggestedReply()
        XCTAssertEqual(readyIDs, [[1]])

        board.setVisibility(.hidden)
        board.cancelAll()
        XCTAssertTrue(board.visibleItems.isEmpty)
        XCTAssertEqual(board.itemsWithReadyDrafts.map(\.id), [1])

        board.setVisibility(.all)
        XCTAssertEqual(board.adoptSuggestion(for: 1), .thread("d1"))
        XCTAssertEqual(readyIDs, [[1], []])
        XCTAssertEqual(transport.postCount("discussions/1/d1/notes"), 0)
    }

    func testAdoptedSuggestionRefusesToPostIfDiscussionChanged() async {
        await loadSuggestedReply()
        XCTAssertEqual(board.adoptSuggestion(for: 1), .thread("d1"))
        transport.set("discussions/1", .respond(JSON.discussions("已改成新的問題")))

        let posted = await board.post("先核對版本", to: .thread("d1"))

        XCTAssertFalse(posted)
        XCTAssertEqual(transport.postCount("discussions/1/d1/notes"), 0)
        XCTAssertEqual(board.postState(for: IssueReplyKey(itemID: 1, target: .thread("d1"))), .failed(.replyDraftOutdated))
    }

    /// 草稿與展開中的討論串存在 board（一個來源一份），所有 Workspace 的「我的單」共用（spec 5.5）。
    /// 取消勾選（clearData）後留著；換網址（reset）是另一台主機的單，id 會撞，一起清掉。
    func testDraftsAndExpandedThreadSurviveClearDataButNotReset() {
        let threadKey = IssueReplyKey(itemID: 1, target: .thread("d1"))
        board.setDraft("新留言", for: newCommentKey)
        board.setDraft("回覆", for: threadKey)
        board.setExpandedThreadID("d1", forItemID: 1)
        XCTAssertEqual(board.draft(for: newCommentKey), "新留言")
        XCTAssertEqual(board.draft(for: threadKey), "回覆")
        XCTAssertNil(board.draft(for: IssueReplyKey(itemID: 2, target: .newComment)))
        XCTAssertEqual(board.expandedThreadID(forItemID: 1), "d1")

        board.setDraft("", for: threadKey)
        XCTAssertNil(board.draft(for: threadKey), "清空就是沒有草稿")

        board.clearData()
        XCTAssertEqual(board.draft(for: newCommentKey), "新留言")
        XCTAssertEqual(board.expandedThreadID(forItemID: 1), "d1")

        board.reset()
        XCTAssertNil(board.draft(for: newCommentKey))
        XCTAssertNil(board.expandedThreadID(forItemID: 1))
    }

    func testSuccessfulPostReloadsNotesAndDoesNotAddUnread() async {
        await loadOneItemForPosting()
        await settle()
        transport.set("notes/1", .status(201))
        let ok = await board.post("你好", to: .newComment)
        XCTAssertTrue(ok)
        XCTAssertEqual(board.postState(for: newCommentKey), .idle)
        await waitUntil { self.transport.requestCount("discussions/1") == 2 }
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 10, comments: 2)])))
        await refreshAndWait()
        let item = try! XCTUnwrap(board.selectedItem)
        XCTAssertEqual(item.commentCount, 2)
        XCTAssertEqual(board.unreadCommentCount(item), 0)
    }

    func testFailedPostKeepsFailedState() async {
        await loadOneItemForPosting()
        await settle()
        transport.set("notes/1", .status(403))
        let ok = await board.post("你好", to: .newComment)
        XCTAssertFalse(ok)
        XCTAssertEqual(board.postState(for: newCommentKey), .failed(.forbidden))
        await settle()
        XCTAssertEqual(transport.requestCount("discussions/1"), 1)
    }

    func testUncertainPostReloadsNotes() async {
        await loadOneItemForPosting()
        await settle()
        transport.set("notes/1", .fail(URLError(.timedOut)))
        let ok = await board.post("你好", to: .newComment)
        XCTAssertFalse(ok)
        XCTAssertEqual(board.postState(for: newCommentKey), .uncertain)
        await waitUntil { self.transport.requestCount("discussions/1") == 2 }
    }

    func testDoubleSendPostsOnce() async {
        await loadOneItemForPosting()
        transport.set("notes/1", .hold)
        let first = Task { await self.board.post("一", to: .newComment) }
        await waitUntil { self.transport.heldCount("notes/1") == 1 }
        XCTAssertEqual(board.postState(for: newCommentKey), .sending)
        let second = await board.post("二", to: .newComment)
        XCTAssertFalse(second)
        XCTAssertEqual(transport.postCount("notes/1"), 1)
        transport.release("notes/1", json: "{}")
        _ = await first.value
    }

    func testResultStaysWithOriginalItemAfterSwitching() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 2, updated: 8)])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        transport.set("notes/1", .hold)
        let first = Task { await self.board.post("一", to: .newComment) }
        await waitUntil { self.transport.heldCount("notes/1") == 1 }
        board.select(2, byUser: true)
        XCTAssertEqual(board.postState(for: newCommentKey), .sending)
        XCTAssertEqual(board.postState(for: IssueReplyKey(itemID: 2, target: .newComment)), .idle)
        transport.release("notes/1", json: "{}")
        _ = await first.value
        XCTAssertNotEqual(board.postState(for: newCommentKey), .sending)
        XCTAssertEqual(board.postState(for: IssueReplyKey(itemID: 2, target: .newComment)), .idle)
    }

    func testPostCompletesAfterItemLeftTheList() async {
        await loadOneItemForPosting()
        transport.set("notes/1", .hold)
        let first = Task { await self.board.post("一", to: .newComment) }
        await waitUntil { self.transport.heldCount("notes/1") == 1 }
        transport.set("issues", .respond("[]"))
        await refreshAndWait()
        XCTAssertNil(board.selectedItem)
        transport.release("notes/1", json: "{}")
        _ = await first.value
        XCTAssertNotEqual(board.postState(for: newCommentKey), .sending)
    }

    private func JSON_item(updated: Int) -> GitLabItem {
        GitLabTestFixtures.item(id: 1, updatedAt: Date(timeIntervalSince1970: TimeInterval(updated)))
    }
}

private actor HeldProjectIssueProvider: IssueProvider {
    private(set) var paths: [String] = []
    private var pending: [Int: CheckedContinuation<GitLabItemList, Never>] = [:]

    func projectItems(projectPath: String) async throws(GitLabError) -> GitLabItemList {
        await withCheckedContinuation { continuation in
            pending[paths.count] = continuation
            paths.append(projectPath)
        }
    }

    func release(_ index: Int, itemID: Int) {
        guard let continuation = pending.removeValue(forKey: index) else { return }
        let item = GitLabTestFixtures.item(id: itemID, projectPath: paths[index])
        continuation.resume(returning: GitLabItemList(items: [item], isTruncated: false))
    }

    func currentUser() async throws(GitLabError) -> GitLabUser {
        GitLabUser(id: 9, username: "me", name: nil)
    }

    func openItems() async throws(GitLabError) -> GitLabItemList {
        GitLabItemList(items: [], isTruncated: false)
    }

    func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes {
        GitLabNotes(notes: [], hasMore: false)
    }

    func postComment(_ body: String, on item: GitLabItem, to target: IssueReplyTarget) async throws(GitLabError) {}
}

extension GitLabBoardTests {
    private func showAllProjectIssues(_ path: String = "g/p") {
        board.setFilter(.all)
        board.setVisibility(.project(path), projectListIsActive: true)
    }

    func testAllUsesRelatedVersionForSeenAndRejectsOutdatedAdoptedDraft() async {
        board.setVisibility(.project("g/p"))
        await loadSuggestedReply(updated: 2)
        let target = IssueReplyTarget.thread("d1")
        XCTAssertEqual(board.adoptSuggestion(for: 1), target)
        let endpoint = "discussions/1/d1/notes"
        transport.set("project-issues/g/p", .respond(JSON.list([
            JSON.issue(id: 1, updated: 5, comments: 12, description: "專案清單較新的說明"),
        ])))
        showAllProjectIssues()
        await waitUntil { !self.board.isProjectLoading }

        XCTAssertEqual(board.visibleItems.map(\.id), [1])
        XCTAssertEqual(board.selectedItem?.description, "")
        XCTAssertEqual(board.selectedItem?.commentCount, 1)
        if let item = board.selectedItem {
            XCTAssertTrue(board.isFresh(item))
            XCTAssertEqual(board.unreadCommentCount(item), 1)
        }
        board.select(1, byUser: true)
        let seenTimes = defaults.dictionary(forKey: "SplexGitLabSeen")
        let related = loadedSnapshot()?.items.first
        XCTAssertEqual(seenTimes?["1"] as? Double, related?.updatedAt.timeIntervalSince1970)
        XCTAssertEqual(defaults.dictionary(forKey: "SplexGitLabSeenComments")?["1"] as? Int, 1)

        transport.set("issues", .respond(JSON.list([
            JSON.issue(id: 1, updated: 6, comments: 1, description: "重新整理後的說明"),
        ])))
        await refreshAndWait()
        XCTAssertEqual(board.selectedItem?.description, "重新整理後的說明")
        let posted = await board.post("使用舊說明的草稿", to: target)
        XCTAssertFalse(posted)
        XCTAssertEqual(board.postState(for: IssueReplyKey(itemID: 1, target: target)), .failed(.replyDraftOutdated))
        XCTAssertEqual(transport.postCount(endpoint), 0)
    }

    func testAllProjectItemsStayOutsideUnreadAndActivity() async throws {
        var notices: [IssueCommentNotice] = []
        board.onIssueComment = { notices.append($0) }
        let drafts = Counter()
        board.isAutoDraftEnabled = { true }
        board.issueDrafter = IssueReplyDrafter(usage: { source in
            AgentUsage(provider: source, fiveHour: AgentUsageWindow(usedPercent: 20, resetsAt: nil),
                       weekly: nil, updatedAt: Date())
        }, run: { _, _ in
            drafts.increment()
            return #"{"body":"測試草稿","toConfirm":""}"#
        })
        let otherProject = JSON.issue(id: 2, project: "g/other")
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1), otherProject])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.unreadTotal, 0)
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1), otherProject, JSON.issue(id: 3)])))
        await refreshAndWait()
        let otherItem = try XCTUnwrap(loadedSnapshot()?.items.first { $0.id == 2 })
        let originalUnread = board.unreadProjects
        XCTAssertEqual(board.unreadTotal, 1)

        let closedAt = Date().addingTimeInterval(-60).ISO8601Format()
        let projectOnly = (10...20).map { id in
            JSON.issue(id: id, updated: 12, closedAt: id == 20 ? closedAt : nil, comments: 5)
        }
        transport.set("discussions/20", .respond(JSON.discussions("請 @me 核對")))
        transport.set("project-issues/g/p", .respond(JSON.list(projectOnly)))
        showAllProjectIssues()
        await waitUntil { !self.board.isProjectLoading }
        let closed = try XCTUnwrap(board.visibleItems.first { $0.id == 20 })
        XCTAssertFalse(board.isFresh(closed))
        XCTAssertEqual(board.unreadCommentCount(closed), 0)
        XCTAssertFalse(board.isFresh(otherItem))
        XCTAssertEqual(board.unreadTotal, 1)
        XCTAssertEqual(board.unreadProjects, originalUnread)

        board.select(20, byUser: true)
        await waitUntil { self.isLoaded(20) }
        XCTAssertNil(defaults.dictionary(forKey: "SplexGitLabSeen")?["20"])
        XCTAssertNil(defaults.dictionary(forKey: "SplexGitLabSeenComments")?["20"])
        XCTAssertEqual(board.unreadProjects, originalUnread)
        XCTAssertTrue(notices.isEmpty)
        XCTAssertEqual(drafts.count, 0)
        XCTAssertTrue(board.itemsWithReadyDrafts.isEmpty)
        XCTAssertNil(board.suggestion(for: 20))
    }

    func testRefreshPreservesProjectOnlySelectionNotesAndDraftAndCanPost() async throws {
        var notices: [IssueCommentNotice] = []
        board.onIssueComment = { notices.append($0) }
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait()
        transport.set("project-issues/g/p", .respond(JSON.list([JSON.issue(id: 2, comments: 5)])))
        transport.set("discussions/2", .hold)
        showAllProjectIssues()
        await waitUntil { !self.board.isProjectLoading }
        let key = IssueReplyKey(itemID: 2, target: .newComment)
        board.select(2, byUser: true)
        board.setDraft("我補上驗證結果", for: key)
        await waitUntil { self.transport.heldCount("discussions/2") == 1 }
        let relatedRequestCount = transport.requestCount("issues")
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 2)
        XCTAssertEqual(board.draft(for: key), "我補上驗證結果")
        XCTAssertEqual(board.notesState(for: 2), .loading)
        XCTAssertGreaterThan(transport.requestCount("issues"), relatedRequestCount)
        XCTAssertEqual(transport.requestCount("discussions/2"), 1)
        let oldNotes = (1...5).map { JSON.note(id: $0, body: "先前留言 \($0)", created: "1970-01-01T00:00:00Z") }
        let history = JSON.discussion(id: "d1", notes: oldNotes)
        transport.release("discussions/2", json: history)
        await waitUntil { self.isLoaded(2) }
        let loaded = board.notesState(for: 2)
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 2)
        XCTAssertEqual(board.draft(for: key), "我補上驗證結果")
        XCTAssertEqual(board.notesState(for: 2), loaded)
        XCTAssertEqual(transport.requestCount("discussions/2"), 1)

        transport.set("notes/2", .status(201))
        let posted = await board.post("我補上驗證結果", to: .newComment)
        XCTAssertTrue(posted)
        XCTAssertEqual(transport.postCount("notes/2"), 1)
        let request = try XCTUnwrap(transport.lastPost("notes/2"))
        XCTAssertTrue(request.url.path.hasSuffix("/projects/42/issues/2/notes"))
        let json = try JSONSerialization.jsonObject(with: request.json) as? [String: String]
        XCTAssertEqual(json?["body"], "我補上驗證結果")

        let ownNote = JSON.note(id: 6, body: "我補上驗證結果", authorID: 9)
        transport.set("discussions/2", .respond(JSON.discussion(id: "d1", notes: oldNotes + [ownNote])))
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1), JSON.issue(id: 2, comments: 6)])))
        await refreshAndWait()
        await settle()
        XCTAssertEqual(board.unreadTotal, 1, "進入相關清單時是一張新單")
        XCTAssertEqual(board.selectedItem.map(board.unreadCommentCount), 0)
        XCTAssertTrue(notices.isEmpty, "自己的留言未通知")

        let newNote = JSON.note(id: 7, body: "我來複查結果", created: "2026-01-02T00:00:00Z")
        transport.set("discussions/2", .respond(JSON.discussion(id: "d1", notes: oldNotes + [ownNote, newNote])))
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1), JSON.issue(id: 2, comments: 7)])))
        await refreshAndWait()
        await waitUntil { notices.count == 1 }
        XCTAssertEqual(notices.map(\.note.id), [7])
        XCTAssertEqual(board.selectedItem.map(board.unreadCommentCount), 1)
    }

    private enum ProjectInterruption: CaseIterable {
        case changeProject, changeFilter, close, disable, resetURL

        var restarts: Bool { self != .disable && self != .resetURL }
    }

    private func interruptProjectLoad(_ interruption: ProjectInterruption) {
        switch interruption {
        case .changeProject:
            board.setVisibility(.project("g/other"), projectListIsActive: true)
            board.setVisibility(.project("g/p"), projectListIsActive: true)
        case .changeFilter:
            board.setFilter(.related)
            XCTAssertFalse(board.isProjectLoading)
            board.refreshProject()
            XCTAssertFalse(board.isProjectLoading)
            board.setFilter(.all)
        case .close:
            board.cancelAll()
            board.refreshProject()
            XCTAssertFalse(board.isProjectLoading)
            board.setVisibility(.project("g/p"), projectListIsActive: true)
        case .disable:
            GitLabPreferences(defaults: defaults).setEnabled(false)
            board.clearData()
        case .resetURL:
            GitLabPreferences(defaults: defaults).save(URL(string: "http://changed.internal"))
            board.reset()
        }
    }

    func testCancelledProjectRequestsIgnoreLateProviderResultsAfterReturningToSameProject() async {
        for interruption in ProjectInterruption.allCases {
            let provider = HeldProjectIssueProvider()
            makeBoard(baseURL: URL(string: "http://gitlab.internal")) { environment in
                environment.makeProvider = { _, _, _ in provider }
            }
            GitLabPreferences(defaults: defaults).setEnabled(true)
            showAllProjectIssues()
            await waitForProjectProvider(provider, count: 1)

            if interruption == .changeProject {
                board.setVisibility(.project("g/other"), projectListIsActive: true)
                await waitForProjectProvider(provider, count: 2)
                await provider.release(1, itemID: 30)
                await waitUntil { self.board.visibleItems.map(\.id) == [30] }
                board.setVisibility(.project("g/p"), projectListIsActive: true)
            } else {
                interruptProjectLoad(interruption)
            }
            if interruption.restarts {
                let index = interruption == .changeProject ? 2 : 1
                await waitForProjectProvider(provider, count: index + 1)
                await provider.release(index, itemID: 20)
                await waitUntil { self.board.visibleItems.map(\.id) == [20] }
            }
            await provider.release(0, itemID: 10)
            await settle()
            XCTAssertEqual(board.visibleItems.map(\.id), interruption.restarts ? [20] : [], "\(interruption)")
            XCTAssertFalse(board.isProjectLoading)
        }
    }

    private func waitForProjectProvider(_ provider: HeldProjectIssueProvider, count: Int) async {
        for _ in 0..<400 {
            if await provider.paths.count == count { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let paths = await provider.paths
        XCTAssertEqual(paths.count, count)
    }

    func testCancelledProjectRequestsDoNotFetchNextPage() async {
        for interruption in ProjectInterruption.allCases {
            makeBoard(baseURL: URL(string: "http://gitlab.internal"))
            GitLabPreferences(defaults: defaults).setEnabled(true)
            let key = "project-issues/g/p"
            let previousCount = transport.requestCount(key)
            transport.set(key, .hold)
            transport.set("project-issues/g/other", .respond("[]"))
            showAllProjectIssues()
            await waitUntil { self.transport.heldCount(key) == 1 }

            transport.set(key, .respond(JSON.list([JSON.issue(id: 20)])))
            interruptProjectLoad(interruption)
            if interruption.restarts {
                await waitUntil { self.board.visibleItems.map(\.id) == [20] }
            }
            transport.release(key, json: JSON.list([JSON.issue(id: 10)]), headers: ["x-next-page": "2"])
            await settle()
            XCTAssertEqual(transport.requestCount(key) - previousCount, interruption.restarts ? 3 : 1, "\(interruption)")
            XCTAssertEqual(board.visibleItems.map(\.id), interruption.restarts ? [20] : [], "\(interruption)")
        }
    }

    func testAccountChangeClearsProjectAndNotesButFirstAccountDoesNot() async {
        makeBoard(baseURL: URL(string: "http://gitlab.internal")) { $0.refetchesUserEachRefresh = true }
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("project-issues/g/p", .respond(JSON.list([JSON.issue(id: 2)])))
        transport.set("discussions/1", .respond("[]"))
        transport.set("discussions/2", .respond(JSON.discussions("甲的留言")))
        showAllProjectIssues()
        await waitUntil { self.firstBody(2) == "甲的留言" }
        XCTAssertNil(board.me)
        await refreshAndWait()
        XCTAssertEqual(board.me?.id, 9)
        XCTAssertEqual(board.visibleItems.map(\.id), [1, 2])
        XCTAssertEqual(board.selectedID, 2)
        XCTAssertEqual(firstBody(2), "甲的留言")
        XCTAssertEqual(transport.requestCount("project-issues/g/p"), 2)

        transport.set("user", .respond(JSON.user(id: 21)))
        transport.set("project-issues/g/p", .status(500))
        await refreshAndWait()
        await waitUntil { !self.board.isProjectLoading }
        XCTAssertEqual(board.me?.id, 21)
        XCTAssertNotNil(board.projectState.error)
        XCTAssertNil(board.projectState.snapshot)
        XCTAssertEqual(board.visibleItems.map(\.id), [1])
        XCTAssertNil(board.notesState(for: 2))
        XCTAssertEqual(transport.requestCount("project-issues/g/p"), 3)
    }
}

extension GitLabBoardTests {
    func testInFlightBackgroundReloadFailureKeepsNotesWhenIssueLeavesRelatedList() async {
        let projectKey = "project-issues/g/p"
        let notesKey = "discussions/1"
        let issue = JSON.list([JSON.issue(id: 1)])
        transport.set(projectKey, .respond(issue))
        transport.set("issues", .respond(issue))
        transport.set(notesKey, .respond(JSON.discussions("已載入的留言")))
        await refreshAndWait()
        showAllProjectIssues()
        await waitUntil { self.board.projectState.snapshot != nil && self.firstBody(1) == "已載入的留言" }

        transport.set(notesKey, .hold)
        await refreshAndWait()
        await waitUntil { self.transport.heldCount(notesKey) == 1 }
        transport.set("issues", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)
        XCTAssertEqual(firstBody(1), "已載入的留言")

        transport.release(notesKey, json: "{}", status: 500)
        await settle()
        XCTAssertEqual(firstBody(1), "已載入的留言", "背景重讀失敗時不能換成錯誤說明")
        XCTAssertEqual(transport.requestCount(notesKey), 2)
    }

    func testChangingAccountClearsCachedAndInFlightNotesForSharedIssues() async {
        makeBoard(baseURL: URL(string: "http://gitlab.internal")) { $0.refetchesUserEachRefresh = true }
        let issues = JSON.list([JSON.issue(id: 1, updated: 2), JSON.issue(id: 2)])
        transport.set("issues", .respond(issues))
        transport.set("project-issues/g/p", .respond(issues))
        transport.set("discussions/1", .respond(JSON.discussions("甲第一張單的留言")))
        transport.set("discussions/2", .hold)
        await refreshAndWait()
        showAllProjectIssues()
        await waitUntil { self.board.projectState.snapshot != nil && self.firstBody(1) == "甲第一張單的留言" }
        XCTAssertEqual(board.me?.id, 9)
        board.select(2, byUser: true)
        await waitUntil { self.transport.heldCount("discussions/2") == 1 }

        transport.set("user", .respond(JSON.user(id: 21)))
        transport.set("discussions/1", .respond(JSON.discussions("乙第一張單的留言")))
        transport.set("discussions/2", .respond(JSON.discussions("乙第二張單的留言")))
        await refreshAndWait()
        await waitUntil { self.firstBody(2) == "乙第二張單的留言" && !self.board.isProjectLoading }
        XCTAssertEqual(board.me?.id, 21)
        XCTAssertEqual(Set(board.visibleItems.map(\.id)), [1, 2])
        XCTAssertNil(board.notesState(for: 1), "兩個帳號都能看的單也要清掉甲的快取")
        transport.release("discussions/2", json: JSON.discussions("甲晚到的留言"))
        await settle()
        XCTAssertEqual(firstBody(2), "乙第二張單的留言")
        board.select(1, byUser: true)
        XCTAssertNotEqual(firstBody(1), "甲第一張單的留言")
        await waitUntil { self.firstBody(1) == "乙第一張單的留言" }
    }

    func testDisablingSourceAndChangingURLDiscardLoadedProjectList() async {
        for interruption in [ProjectInterruption.disable, .resetURL] {
            makeBoard(baseURL: URL(string: "http://gitlab.internal"))
            GitLabPreferences(defaults: defaults).setEnabled(true)
            transport.set("project-issues/g/p", .respond(JSON.list([JSON.issue(id: 2)])))
            transport.set("discussions/2", .respond(JSON.discussions("原來源的留言")))
            showAllProjectIssues()
            await waitUntil { self.firstBody(2) == "原來源的留言" }
            XCTAssertEqual(board.projectState.snapshot?.items.map(\.id), [2])
            XCTAssertEqual(board.visibleItems.map(\.id), [2])

            interruptProjectLoad(interruption)
            XCTAssertEqual(board.projectState, .idle)
            XCTAssertTrue(board.visibleItems.isEmpty)
            XCTAssertNil(board.selectedID)
            XCTAssertNil(board.notesState(for: 2))
        }
    }
}
