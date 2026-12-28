import XCTest
@testable import Splex

@MainActor
final class IssueCommentMonitorTests: XCTestCase {
    private let monitor = IssueCommentMonitor()
    private let provider = NoteProvider()
    private let base = URL(string: "https://gitlab.example.com")!
    private var delivered: [IssueCommentNotice] = []

    func testReminderNeedsCommentCountIncreaseAndSkipsOldOwnSystemAndDuplicateNotes() async {
        await refresh(count: 1, at: 100)
        let old = note(1, at: 99)
        let own = note(2, at: 102, author: GitLabTestFixtures.alice)
        let system = note(3, at: 103, system: true)
        let new = note(4, at: 104)
        await provider.set([new, own, old, system, new])
        await refresh(count: 4, at: 110)
        XCTAssertEqual(delivered.map(\.note.id), [4])
        XCTAssertEqual(delivered.first?.reference, "group/web#65")

        await refresh(count: 4, at: 120)
        XCTAssertEqual(delivered.map(\.note.id), [4])
        let requests = await provider.requests
        XCTAssertEqual(requests, 1)
    }

    func testRetriesFailedCommentLookupAndResetsWhenAccountChanges() async {
        await refresh(count: 1, at: 100)
        await provider.set(nil)
        await refresh(count: 2, at: 110)
        XCTAssertTrue(delivered.isEmpty)

        await provider.set([note(2, at: 105)])
        await refresh(count: 2, at: 120)
        XCTAssertEqual(delivered.map(\.note.id), [2])

        await refresh(count: 12, at: 130, accountID: 2)
        XCTAssertEqual(delivered.map(\.note.id), [2])
        let requests = await provider.requests
        XCTAssertEqual(requests, 2, "換帳號時先建立基準")
    }

    func testAssignmentRetriesNotesAndUsesHistoryWithoutNotifyingOldComments() async {
        let account = GitLabTestFixtures.alice
        let item = GitLabTestFixtures.item(assignees: [account], commentCount: 1)
        var drafts: [IssueDraftRequest] = []
        func poll(at seconds: TimeInterval, newAssignments: Set<Int>) async {
            await monitor.observe(
                [item], baseURL: base, account: account, requestedAt: Date(timeIntervalSince1970: seconds),
                provider: provider, newAssignments: newAssignments,
                draft: { drafts.append($0) }, deliver: { self.delivered.append($0) })?.value
        }

        await poll(at: 100, newAssignments: [item.id])
        XCTAssertTrue(drafts.isEmpty)
        let history = note(1, at: 90)
        await provider.set([history])
        await poll(at: 110, newAssignments: [])
        XCTAssertEqual(drafts.map(\.trigger), [.assignment(Date(timeIntervalSince1970: 100))])
        XCTAssertEqual(drafts.first?.notes.notes, [history])
        XCTAssertTrue(delivered.isEmpty)
    }

    func testAssignmentAndNewCommentUseOneDraftAddressingCommentAuthor() async {
        await refresh(count: 0, at: 100)
        let comment = note(1, at: 105)
        await provider.set([comment])
        let item = GitLabTestFixtures.item(assignees: [GitLabTestFixtures.alice], commentCount: 1)
        var drafts: [IssueDraftRequest] = []
        await monitor.observe(
            [item], baseURL: base, account: GitLabTestFixtures.alice, requestedAt: Date(timeIntervalSince1970: 110),
            provider: provider, newAssignments: [item.id], draft: { drafts.append($0) },
            deliver: { self.delivered.append($0) })?.value
        XCTAssertEqual(drafts.map(\.trigger), [.comment(comment, mentioned: false)])
        XCTAssertEqual(drafts.first?.author, comment.author)
        XCTAssertEqual(delivered.map(\.note.id), [comment.id])
        let requests = await provider.requests
        XCTAssertEqual(requests, 1)
    }

    private func refresh(count: Int, at timestamp: TimeInterval, accountID: Int = 1) async {
        let item = GitLabTestFixtures.item(commentCount: count)
        let account = accountID == 1 ? GitLabTestFixtures.alice : GitLabTestFixtures.bob
        await monitor.observe([item], baseURL: base, account: account,
                              requestedAt: Date(timeIntervalSince1970: timestamp), provider: provider) {
            self.delivered.append($0)
        }?.value
    }

    private func note(
        _ id: Int, at timestamp: TimeInterval, author: GitLabUser = GitLabTestFixtures.bob, system: Bool = false
    ) -> GitLabNote {
        GitLabNote(id: id, author: author, body: "請協助確認", createdAt: Date(timeIntervalSince1970: timestamp),
                   isSystem: system)
    }

    private actor NoteProvider: IssueProvider {
        private var notes: [GitLabNote]?
        private(set) var requests = 0

        func set(_ notes: [GitLabNote]?) { self.notes = notes }
        func currentUser() async throws(GitLabError) -> GitLabUser { GitLabTestFixtures.alice }
        func openItems() async throws(GitLabError) -> GitLabItemList { GitLabItemList(items: [], isTruncated: false) }

        func projectItems(projectPath: String) async throws(GitLabError) -> GitLabItemList {
            XCTFail("監看留言不應抓取專案清單")
            return GitLabItemList(items: [], isTruncated: false)
        }

        func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes {
            requests += 1
            guard let notes else { throw .cancelled }
            return GitLabNotes(notes: notes, hasMore: false)
        }

        func postComment(_ body: String, on item: GitLabItem, to target: IssueReplyTarget) async throws(GitLabError) {
            XCTFail("監看留言不應送出回覆")
        }
    }
}
