import XCTest
@testable import Splex

final class IssueReplyDraftTests: XCTestCase {
    func testAssignmentOrExactMentionQualifiesAndKeepsLaterRepliesForContext() throws {
        let account = GitLabTestFixtures.alice
        let unassigned = GitLabTestFixtures.item()
        let unrelated = note("請 @alice-team 回覆")
        let mention = note("請 @ALICE、確認一下。")
        let later = GitLabNote(id: 3, author: account, body: "收到", createdAt: Date(timeIntervalSince1970: 20),
                               isSystem: false)
        XCTAssertNil(IssueDraftRequest.make(item: unassigned, account: account,
                                           newNotes: [unrelated], notes: GitLabNotes(notes: [unrelated], hasMore: false)))
        let requested = try XCTUnwrap(IssueDraftRequest.make(
            item: unassigned, account: account, newNotes: [mention],
            notes: GitLabNotes(threads: [IssueThread(id: "thread", notes: [mention], hiddenReplyCount: 0)], hasMore: false)))
        XCTAssertEqual(requested.replyTarget, .thread("thread"))
        XCTAssertTrue(requested.mentionsAccount)
        let assigned = GitLabTestFixtures.item(assignees: [account])
        XCTAssertNotNil(IssueDraftRequest.make(item: assigned, account: account, newNotes: [unrelated],
                                              notes: GitLabNotes(notes: [unrelated], hasMore: false)))
        let withLaterReply = IssueDraftRequest.make(item: assigned, account: account, newNotes: [unrelated],
                                                    notes: GitLabNotes(notes: [unrelated, later], hasMore: false))
        XCTAssertEqual(withLaterReply?.notes.notes, [unrelated, later])
    }

    func testClaudeAtNinetyUsesCodexAndAddsMention() async throws {
        let draft = IssueReplyDrafter(usage: { provider in
            AgentUsage(provider: provider, fiveHour: AgentUsageWindow(usedPercent: 20, resetsAt: nil),
                       weekly: AgentUsageWindow(usedPercent: provider == .claude ? 90 : 89, resetsAt: nil), updatedAt: Date())
        }, run: { provider, prompt in
            XCTAssertEqual(provider, .codex)
            XCTAssertTrue(prompt.contains("請 @alice 回覆"))
            return #"{"body":"我會先確認實際版本。","toConfirm":"版本尚待核對"}"#
        })
        let result = await draft.draft(try request())
        XCTAssertEqual(result, .ready(IssueReplyDraft(
            provider: .codex, body: "@bob\n\n我會先確認實際版本。", toConfirm: "版本尚待核對")))
    }

    func testResetsExpiredUsageAndSkipsUnknownOrOverLimit() async throws {
        let now = Date(timeIntervalSince1970: 100)
        let expired = AgentUsage(provider: .claude, fiveHour: AgentUsageWindow(usedPercent: 99, resetsAt: now),
                                 weekly: nil, updatedAt: now)
        let claude = IssueReplyDrafter(usage: { $0 == .claude ? expired : nil }, run: { provider, _ in
            XCTAssertEqual(provider, .claude)
            return #"{"body":"","toConfirm":""}"#
        }, now: { now })
        let noReply = await claude.draft(try request())
        XCTAssertEqual(noReply, .noReplyNeeded)

        let waiting = IssueReplyDrafter(usage: { provider in
            provider == .codex
                ? AgentUsage(provider: .codex, fiveHour: nil,
                             weekly: AgentUsageWindow(usedPercent: 91, resetsAt: nil), updatedAt: now)
                : nil
        }, run: { _, _ in XCTFail("用量未知或已達門檻時不應執行"); return "" }, now: { now })
        let result = await waiting.draft(try request())
        XCTAssertEqual(result, .waitingForUsage)
    }

    func testCodexMonthlyWindowAtNinetyBlocksDraftingEvenWhenWeeklyIsBelowLimit() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let record = #"{"rate_limits":{"limit_id":"codex","primary":{"used_percent":90,"window_minutes":43200,"resets_at":1100},"secondary":{"used_percent":20,"window_minutes":10080}}}"#
        let usage = try XCTUnwrap(AgentUsageParser.codex(fromRolloutTail: record, fileDate: now))

        XCTAssertFalse(IssueReplyDrafter.isUnderLimit(usage, at: now))
        XCTAssertTrue(IssueReplyDrafter.isUnderLimit(usage, at: now.addingTimeInterval(100)), "每月時段重設後解除門檻")
    }

    func testUsageWithStaleSnapshotCannotAuthorizeDrafting() {
        let now = Date(timeIntervalSince1970: 1_000)
        let stale = AgentUsage(provider: .claude, fiveHour: AgentUsageWindow(usedPercent: 10, resetsAt: nil),
                               weekly: nil, updatedAt: now.addingTimeInterval(-AgentUsage.staleInterval - 1))
        XCTAssertFalse(IssueReplyDrafter.isUnderLimit(stale, at: now))
    }

    private func request() throws -> IssueDraftRequest {
        let mention = note("請 @alice 回覆")
        return try XCTUnwrap(IssueDraftRequest.make(
            item: GitLabTestFixtures.item(), account: GitLabTestFixtures.alice, newNotes: [mention],
            notes: GitLabNotes(notes: [mention], hasMore: false)))
    }

    private func note(_ body: String) -> GitLabNote {
        GitLabNote(id: 2, author: GitLabTestFixtures.bob, body: body,
                   createdAt: Date(timeIntervalSince1970: 10), isSystem: false)
    }
}
