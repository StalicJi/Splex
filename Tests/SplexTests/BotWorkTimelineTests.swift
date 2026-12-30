import XCTest
@testable import Splex

final class BotWorkTimelineTests: XCTestCase {
    func testOlderDevelopmentHasNoTimestampAndOnlyFreshChecksShowTime() {
        let start = Date(timeIntervalSince1970: 10)
        let end = start.addingTimeInterval(5)
        let run = TaskCheckRun(startFingerprint: "tree", endFingerprint: "tree", startedAt: start,
                               finishedAt: end, steps: [], outcome: .passed)
        let cases: [(BotCheckOutcome, Date?)] = [(.finished(run), end), (.reused(run), nil), (.unconfigured, nil)]
        for (check, finish) in cases {
            let round = BotWorkRound(startedAt: start, finishedAt: end, developerReply: "完成",
                                     check: check, verdict: .pass)
            var work = BotWorkTestSupport.work(.awaitingDecision, in: .init(), rounds: [round])
            work.base = .init(branch: "main", commit: "0123456789abcdef", hasUncommittedChanges: true)
            let timeline = BotWorkTimeline(work, lead: "總監", developer: "主程", taskState: nil)
            XCTAssertEqual(timeline.nodes.first?.title, "總監派工")
            XCTAssertNil(timeline.nodes.first?.date, "缺少派工事件時不推算")
            XCTAssertEqual(timeline.nodes.first?.notes, ["總監 → 主程", "基底 main · 0123456789ab", "開工時的未提交修改未帶入。"])
            XCTAssertEqual(timeline.nodes[1].title, "開發完成")
            XCTAssertNil(timeline.nodes[1].date)
            XCTAssertEqual(timeline.nodes.first { $0.title == check.statusText }?.date, finish)
            XCTAssertEqual(timeline.nodes.suffix(2).map(\.title), ["總監審查通過", "等你決定"])
            let times = timeline.nodes.compactMap(\.date)
            XCTAssertEqual(times, times.sorted())
            let dispatchDate = start.addingTimeInterval(1)
            let dated = BotWorkTimeline(work, lead: "總監", developer: "主程", taskState: nil, dispatchedAt: dispatchDate)
            XCTAssertEqual(dated.nodes.first?.date, dispatchDate)
        }
    }

    func testDistinctReturnsKeepTheirOwnReasonsAndCleanupAppearsAtEnd() {
        let rounds = (1...3).map { index in
            var round = BotWorkTestSupport.round()
            round.verdict = .returnForChanges
            round.reason = "模擬退回理由 \(index)"
            return round
        }
        var work = BotWorkTestSupport.work(.needsAttention, in: .init(), taskID: .init(), rounds: rounds)
        work.reason = "已達自動退回上限。"
        let timeline = BotWorkTimeline(work, lead: "總監", developer: "主程",
                                       taskState: .cleanupFailed(step: .removeWorktree, message: "模擬清理失敗"))
        let returns = timeline.nodes.filter { $0.title.hasSuffix("次退回") }
        XCTAssertEqual(returns.map(\.title), (1...3).map { "第 \($0) 次退回" })
        XCTAssertEqual(returns.map(\.notes), (1...3).map { ["模擬退回理由 \($0)"] })
        XCTAssertEqual(timeline.nodes.compactMap(\.round), [1, 2, 3])
        XCTAssertEqual(timeline.nodes.last?.title, "需要你")
        XCTAssertEqual(timeline.nodes.last?.notes, ["已達自動退回上限。", "任務清理未完成，無法開啟審閱或繼續。"])
    }
}

extension BotWorkTimelineTests {
    func testDispatchAtPersistedRoundBoundaryBelongsToLaterRound() throws {
        let start = Date(timeIntervalSince1970: 200)
        for failures in [1, 2] {
            let rounds = (0...failures).map { number in
                BotWorkRound(startedAt: start.addingTimeInterval(Double(number)),
                             issue: number < failures ? "模擬派工失敗" : nil)
            }
            var work = BotWorkTestSupport.work(.developing, in: .init(), rounds: rounds)
            work.base = .init(branch: "main", commit: "0123456789abcdef", hasUncommittedChanges: false)
            let date = try XCTUnwrap(rounds.last?.startedAt)
            let nodes = BotWorkTimeline(work, lead: "總監", developer: "主程", taskState: .working, dispatchedAt: date).nodes
            let dispatch = try XCTUnwrap(nodes.firstIndex { $0.title == "總監派工" })
            XCTAssertEqual(nodes[dispatch].date, date)
            XCTAssertEqual(nodes[...dispatch].compactMap(\.round).last, failures + 1)
            XCTAssertEqual(nodes[..<dispatch].count { $0.title == "停下" }, failures)
        }
    }
}
