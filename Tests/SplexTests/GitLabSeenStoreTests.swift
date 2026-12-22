import XCTest
@testable import Splex

final class GitLabSeenStoreTests: XCTestCase {
    private typealias Fixtures = GitLabTestFixtures
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: GitLabSeenStore!

    override func setUp() {
        super.setUp()
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        store = GitLabSeenStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func list(_ items: [GitLabItem], truncated: Bool = false) -> GitLabItemList {
        GitLabItemList(items: items, isTruncated: truncated)
    }

    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    func testAssignmentBaselineSurvivesRestartAndNotifiesOnReassignment() throws {
        let url = try XCTUnwrap(URL(string: "https://gitlab.example.com/api/v4"))
        let old = Fixtures.item(id: 1, assignees: [Fixtures.alice])
        let other = Fixtures.item(id: 2, assignees: [Fixtures.bob])
        let assigned = Fixtures.item(id: 2, assignees: [Fixtures.bob, Fixtures.alice])
        func check(_ items: [GitLabItem], truncated: Bool = false) -> [Int] {
            store.newAssignments(in: list(items, truncated: truncated), apiBaseURL: url, accountID: 1).map(\.id)
        }

        XCTAssertEqual(check([old, other]), [])
        store = GitLabSeenStore(defaults: defaults)
        XCTAssertEqual(check([old, assigned]), [2])
        XCTAssertEqual(check([old]), [])
        XCTAssertEqual(check([old, assigned]), [2])
        XCTAssertEqual(check([old, assigned]), [])
        XCTAssertEqual(check([old], truncated: true), [])
        XCTAssertEqual(check([old, assigned]), [], "上一輪截斷而少一張時，不誤判成重新指派")
        XCTAssertEqual(check([old, other], truncated: true), [])
        XCTAssertEqual(check([old, assigned]), [2], "截斷的清單仍能辨識同一張單已解除指派")
    }

    func testAssignmentBaselineIsScopedToAccountAndSourceURL() throws {
        let firstURL = try XCTUnwrap(URL(string: "https://gitlab.example.com/api/v4"))
        let secondURL = try XCTUnwrap(URL(string: "https://gitlab.other.example/api/v4"))
        let assigned = list([Fixtures.item(id: 1, assignees: [Fixtures.alice, Fixtures.bob])])
        XCTAssertTrue(store.newAssignments(in: list([]), apiBaseURL: firstURL, accountID: 1).isEmpty)
        XCTAssertTrue(store.newAssignments(in: assigned, apiBaseURL: firstURL, accountID: 2).isEmpty)
        XCTAssertTrue(store.newAssignments(in: list([]), apiBaseURL: firstURL, accountID: 2).isEmpty)
        XCTAssertTrue(store.newAssignments(in: assigned, apiBaseURL: secondURL, accountID: 2).isEmpty)
        store.reset()
        XCTAssertTrue(store.newAssignments(in: assigned, apiBaseURL: secondURL, accountID: 2).isEmpty)
    }

    func testNothingIsFreshBeforeBaseline() {
        XCTAssertFalse(store.isFresh(Fixtures.item(id: 1)))
    }

    func testFirstReconcileMarksAllSeen() {
        let items = [Fixtures.item(id: 1), Fixtures.item(id: 2)]
        store.reconcile(with: list(items))
        XCTAssertFalse(store.isFresh(items[0]))
        XCTAssertFalse(store.isFresh(items[1]))
    }

    func testNewerUpdatedAtIsFresh() {
        store.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]))
        XCTAssertTrue(store.isFresh(Fixtures.item(id: 1, updatedAt: at(200))))
        XCTAssertFalse(store.isFresh(Fixtures.item(id: 1, updatedAt: at(100))))
    }

    func testNewItemAfterBaselineIsFresh() {
        store.reconcile(with: list([Fixtures.item(id: 1)]))
        XCTAssertTrue(store.isFresh(Fixtures.item(id: 2)))
    }

    func testIsNew() {
        let known = Fixtures.item(id: 1)
        let appeared = Fixtures.item(id: 2)
        XCTAssertFalse(store.isNew(appeared), "沒有基準時不算新單")
        store.reconcile(with: list([known]))
        XCTAssertFalse(store.isNew(known))
        XCTAssertTrue(store.isNew(appeared))
        store.markSeen(appeared)
        XCTAssertFalse(store.isNew(appeared))
    }

    /// 使用者 2026-11-16 決定：只是被關閉（含自己合併）不算新動態，不然「已關閉」的提示會一直亮著。
    func testClosingOnlyIsNotFresh() {
        store.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]))
        let closed = Fixtures.item(id: 1, updatedAt: at(230), isClosed: true, closedAt: at(200))

        XCTAssertFalse(store.isFresh(closed), "更新時間和關閉時間差不到 1 分鐘：只是被關閉")
    }

    func testActivityAfterClosingIsFresh() {
        store.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]))
        let closedThenEdited = Fixtures.item(id: 1, updatedAt: at(500), isClosed: true, closedAt: at(200))

        XCTAssertTrue(store.isFresh(closedThenEdited), "關閉後又有更新（改標籤、留言）仍算")
    }

    func testClosingWithUnreadCommentsIsFresh() {
        store.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100), commentCount: 1)]))
        let closedWithComment = Fixtures.item(id: 1, updatedAt: at(210), isClosed: true, closedAt: at(200), commentCount: 2)

        XCTAssertTrue(store.isFresh(closedWithComment), "關閉時一起留了言：有未讀留言就算")
    }

    func testNewItemThatIsAlreadyClosedIsFresh() {
        store.reconcile(with: list([Fixtures.item(id: 1)]))
        let appearedClosed = Fixtures.item(id: 2, updatedAt: at(210), isClosed: true, closedAt: at(200))

        XCTAssertTrue(store.isFresh(appearedClosed), "沒看過的單是新單，和未讀總數一致")
    }

    func testMarkSeenClearsFresh() {
        store.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]))
        let updated = Fixtures.item(id: 1, updatedAt: at(200))
        store.markSeen(updated)
        XCTAssertFalse(store.isFresh(updated))
    }

    func testReconcileDropsMissingIDs() {
        store.reconcile(with: list([Fixtures.item(id: 1), Fixtures.item(id: 2)]))
        store.reconcile(with: list([Fixtures.item(id: 1)]))
        let stored = defaults.dictionary(forKey: "SplexGitLabSeen") as? [String: Double]
        XCTAssertEqual(Set(stored?.keys.map { $0 } ?? []), ["1"])
    }

    func testReconcileKeepsIDsWhenTruncated() {
        store.reconcile(with: list([Fixtures.item(id: 1), Fixtures.item(id: 2)]))
        store.reconcile(with: list([Fixtures.item(id: 1)], truncated: true))
        let stored = defaults.dictionary(forKey: "SplexGitLabSeen") as? [String: Double]
        XCTAssertEqual(Set(stored?.keys.map { $0 } ?? []), ["1", "2"])
    }

    func testGitHubKeysDoNotTouchGitLab() {
        store.reconcile(with: list([Fixtures.item(id: 1)]))
        let gitLabBefore = defaults.dictionary(forKey: "SplexGitLabSeen") as? [String: Double]
        let gitHub = GitLabSeenStore(defaults: defaults, keys: .gitHub)

        gitHub.reconcile(with: list([Fixtures.item(id: 2)]), ownerID: 7)
        gitHub.markSeen(Fixtures.item(id: 2, updatedAt: at(5_000)))
        gitHub.reset()
        gitHub.reconcile(with: list([Fixtures.item(id: 3)]), ownerID: 7)

        XCTAssertEqual(defaults.dictionary(forKey: "SplexGitLabSeen") as? [String: Double], gitLabBefore)
        XCTAssertTrue(defaults.bool(forKey: "SplexGitLabSeenBaseline"))
        XCTAssertEqual(Set((defaults.dictionary(forKey: "SplexGitHubSeen") ?? [:]).keys), ["3"])
        XCTAssertEqual(defaults.integer(forKey: "SplexGitHubSeenOwner"), 7)
        XCTAssertFalse(store.isFresh(Fixtures.item(id: 1)))
        XCTAssertTrue(store.isFresh(Fixtures.item(id: 3)), "GitLab 的紀錄沒有 GitHub 的單")
    }

    func testOwnerChangeRebuildsBaseline() {
        let gitHub = GitLabSeenStore(defaults: defaults, keys: .gitHub)
        gitHub.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]), ownerID: 1)
        XCTAssertTrue(gitHub.isFresh(Fixtures.item(id: 2)))

        // 同一個帳號：照常比對
        gitHub.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]), ownerID: 1)
        XCTAssertTrue(gitHub.isFresh(Fixtures.item(id: 1, updatedAt: at(200))))

        // 換帳號：清掉舊紀錄，用這次的清單重建基準
        gitHub.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(200))]), ownerID: 2)
        XCTAssertFalse(gitHub.isFresh(Fixtures.item(id: 1, updatedAt: at(200))))
        XCTAssertEqual(defaults.integer(forKey: "SplexGitHubSeenOwner"), 2)
    }

    func testGitLabKeysIgnoreOwner() {
        store.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]), ownerID: 1)
        store.reconcile(with: list([Fixtures.item(id: 1, updatedAt: at(100))]), ownerID: 2)
        XCTAssertTrue(store.isFresh(Fixtures.item(id: 1, updatedAt: at(200))), "沒有 owner key 就不比對帳號")
        XCTAssertNil(defaults.object(forKey: "SplexGitHubSeenOwner"))
    }

    func testResetRebuildsBaseline() {
        let item = Fixtures.item(id: 1)
        store.reconcile(with: list([item]))
        store.reset()
        XCTAssertFalse(store.isFresh(Fixtures.item(id: 2)))
        XCTAssertNil(defaults.object(forKey: "SplexGitLabSeen"))
        store.reconcile(with: list([item]))
        XCTAssertFalse(store.isFresh(item))
        XCTAssertTrue(store.isFresh(Fixtures.item(id: 2)))
    }

    func testUnreadCommentsBaselineAndMarkSeen() {
        store.reconcile(with: list([Fixtures.item(id: 1, commentCount: 3)]))
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 1, commentCount: 3)), 0)

        let grown = Fixtures.item(id: 1, commentCount: 5)
        XCTAssertEqual(store.unreadCommentCount(grown), 2)

        store.markSeen(grown)
        XCTAssertEqual(store.unreadCommentCount(grown), 0)
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 1, commentCount: 2)), 0, "留言減少不會是負數")
    }

    func testNewItemCommentsAreUnread() {
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 2, commentCount: 4)), 0, "沒有基準時不算未讀")
        store.reconcile(with: list([Fixtures.item(id: 1)]))
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 2, commentCount: 4)), 4)
    }

    func testMigrationRecordsCommentsWithoutUnread() {
        // 舊版使用者：已有基準與已讀時間，但沒有留言紀錄
        defaults.set(true, forKey: "SplexGitLabSeenBaseline")
        defaults.set(["1": 100.0], forKey: "SplexGitLabSeen")
        XCTAssertNil(defaults.object(forKey: "SplexGitLabSeenComments"))
        let items = [Fixtures.item(id: 1, updatedAt: at(100), commentCount: 7), Fixtures.item(id: 2, commentCount: 2)]

        store.reconcile(with: list(items))

        XCTAssertEqual(items.map { store.unreadCommentCount($0) }, [0, 0])
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 1, updatedAt: at(100), commentCount: 8)), 1)
    }

    func testResetClearsComments() {
        store.reconcile(with: list([Fixtures.item(id: 1, commentCount: 3)]))
        store.reset()
        XCTAssertNil(defaults.object(forKey: "SplexGitLabSeenComments"))
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 1, commentCount: 9)), 0)

        let gitHub = GitLabSeenStore(defaults: defaults, keys: .gitHub)
        gitHub.reconcile(with: list([Fixtures.item(id: 1, commentCount: 3)]), ownerID: 1)
        XCTAssertNotNil(defaults.object(forKey: "SplexGitHubSeenComments"))
        gitHub.reconcile(with: list([Fixtures.item(id: 1, commentCount: 3)]), ownerID: 2)
        XCTAssertEqual(gitHub.unreadCommentCount(Fixtures.item(id: 1, commentCount: 5)), 2, "換帳號後以新清單重建")
        gitHub.reset()
        XCTAssertNil(defaults.object(forKey: "SplexGitHubSeenComments"))
    }

    func testItemReturningLaterCountsOnlyNewComments() {
        store.reconcile(with: list([Fixtures.item(id: 1, commentCount: 2), Fixtures.item(id: 2)]))
        store.reconcile(with: list([Fixtures.item(id: 2)]))
        let returned = Fixtures.item(id: 1, commentCount: 3)
        XCTAssertEqual(store.unreadCommentCount(returned), 1)
    }

    func testRecordOwnCommentAddsOneToSeenCount() {
        store.reconcile(with: list([Fixtures.item(id: 1, commentCount: 3)]))
        store.recordOwnComment(Fixtures.item(id: 1, commentCount: 3))
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 1, commentCount: 4)), 0)
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 1, commentCount: 5)), 1)
    }

    func testRecordOwnCommentWithoutRecordStartsFromItemCount() {
        store.reconcile(with: list([Fixtures.item(id: 1)]))
        store.recordOwnComment(Fixtures.item(id: 2, commentCount: 2))
        XCTAssertEqual(store.unreadCommentCount(Fixtures.item(id: 2, commentCount: 3)), 0)
    }
}
