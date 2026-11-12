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
}
