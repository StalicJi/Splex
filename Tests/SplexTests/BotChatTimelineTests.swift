import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotChatTimelineTests: XCTestCase {
    func testInterleavedWorkKeepsChronologyAndOnlyRealDispatchStartsFromBase() throws {
        let group = BotGroupID()
        let bot = BotID()
        var first = threadWork("甲", in: group, state: .finished)
        first.removalReason = .merged
        let second = threadWork("乙", in: group)
        let queued = threadMessage("開發中插話", bot: bot, user: true, reply: "稍後回覆")
        let planned = threadMessage("小組正在處理另一件工作，已儲存為規劃。", bot: bot, work: second.id, kind: .dispatch)
        let history = [
            threadMessage("甲派工原文", bot: bot, work: first.id, kind: .dispatch),
            threadMessage("開發", bot: bot, work: first.id, reply: "第一輪"),
            queued, planned,
            threadMessage("檢查完成", bot: bot, work: first.id, kind: .check),
            threadMessage("需要你", bot: bot, work: first.id, kind: .needsAttention),
            threadMessage("審查", bot: bot, work: first.id, reply: "續作後通過"),
            threadMessage("乙派工原文", bot: bot, work: second.id, kind: .dispatch),
            threadMessage("開發", bot: bot, work: second.id, reply: "乙已開發"),
        ]
        let rows = BotChatTimeline.rows(messages: history, works: [first, second], members: [])
        XCTAssertEqual(rows.compactMap { if case .message(let id) = $0.id { id } else { nil } },
                       [1, 2, 3, 4, 5, 6, 8].map { history[$0].id })
        let headings = rows.compactMap { if case .heading(let heading) = $0.content { heading } else { nil } }
        XCTAssertEqual(headings.map { $0.work?.title }, ["甲", "乙", "甲", "乙"])
        XCTAssertEqual(headings.map(\.continued), [false, false, true, true])
        XCTAssertEqual(headings.map(\.dispatch), ["甲派工原文", nil, nil, "乙派工原文"])
        XCTAssertEqual(headings.map(\.base), [first.base, nil, nil, second.base])
        let interruption = try XCTUnwrap(rows.first { $0.id == .message(queued.id) })
        XCTAssertNil(interruption.thread)
        XCTAssertEqual(interruption.content, .turn(queued, nil))
        XCTAssertEqual(rows.first { $0.id == .message(planned.id) }?.content, .notice(text: planned.content))
        let finalTurn = try XCTUnwrap(rows.firstIndex { $0.id == .message(history[6].id) })
        XCTAssertEqual(rows.enumerated().compactMap { $0.element.id == .ending(first.id) ? $0.offset : nil }, [finalTurn + 1])
        XCTAssertEqual(rows.first { $0.id == .ending(first.id) }?.content, .notice(text: "任務已合併。"))
    }

    func testLegacyUnknownMessagesDeletedWorkAndWorkWithoutMessagesRemainVisible() throws {
        let group = BotGroupID()
        let missing = BotWorkID()
        let bot = BotID()
        let creating = threadWork("新工作", in: group, state: .dispatching)
        let oldNotice = threadMessage("舊通知原文", bot: bot, work: missing)
        let oldStep = threadMessage("審查", bot: bot, work: missing, reply: "舊回覆")
        let rows = BotChatTimeline.rows(messages: [oldNotice, oldStep], works: [creating], members: [])
        XCTAssertEqual(rows.map(\.id), [.heading(missing, oldNotice.id), .message(oldNotice.id), .message(oldStep.id),
                                       .heading(creating.id, nil), .creating(creating.id)])
        XCTAssertEqual(rows[0].content, .heading(.init(work: nil, continued: false, base: nil, dispatch: nil)))
        XCTAssertEqual(rows[1].content, .notice(text: oldNotice.content))
        XCTAssertEqual(rows[2].content, .turn(oldStep, nil))
        XCTAssertEqual(rows[4].content, .notice(text: "建立任務中"))
    }

    func testDecisionsFollowLatestMessageOrCreationTimeWithoutDuplicates() {
        let group = BotGroupID()
        let bot = BotID()
        let approved = threadWork("通過", in: group, state: .awaitingDecision)
        let stopped = threadWork("停下", in: group, state: .needsAttention)
        let early = threadWork("無訊息", in: group, state: .needsAttention)
        let active = threadWork("開發中", in: group)
        let history = [stopped, stopped, approved, stopped, active].enumerated().map {
            threadMessage("過程", bot: bot, work: $0.element.id, kind: .check, seconds: 10 + $0.offset)
        }
        let rows = BotChatTimeline.rows(messages: history, works: [stopped, active, approved, early], members: [])
        XCTAssertEqual(Array(rows.suffix(3).map(\.id)), [.decision(early.id), .decision(approved.id), .decision(stopped.id)])
    }
}

func threadWork(_ title: String, in group: BotGroupID, state: BotWork.State = .developing) -> BotWork {
    BotWork(id: BotWorkID(), groupID: group, brief: BotWorkBrief(title: title, items: ["新增一行"]),
            createdAt: Date(timeIntervalSinceReferenceDate: 1),
            base: state == .dispatching ? nil : .init(branch: "main", commit: "479e0eb12345", hasUncommittedChanges: false),
            state: state)
}

func threadMessage(_ text: String, bot: BotID, work: BotWorkID? = nil, kind: BotMessage.WorkNoticeKind? = nil,
                   user: Bool = false, reply: String? = nil, state: BotMessageState = .completed,
                   seconds: Int = 2) -> BotMessage {
    BotMessage(id: BotMessageID(), botID: bot, sender: user ? .user : .init(id: "system", name: "Splex", kind: .system),
               content: text, time: Date(timeIntervalSinceReferenceDate: Double(seconds)), state: state,
               duration: 16, reply: reply, workID: work, workNoticeKind: kind)
}
