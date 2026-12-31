import Darwin
import os
import XCTest
@testable import Splex

@MainActor
final class BotLiveHandoffTests: XCTestCase {
    func testRealClaudeHandsOffToCodexWithinThreeStarts() async throws {
        guard ProcessInfo.processInfo.environment["SPLEX_BOT_LIVE"] == "1" else {
            throw XCTSkip("SPLEX_BOT_LIVE 未啟用。")
        }
        let f = try BotDiscussionFixture()
        let starts = OSAllocatedUnfairLock(initialState: 0)
        let groups = OSAllocatedUnfairLock(initialState: Set<pid_t>())
        let signals = ProcessGroupSignals(send: { pid, signal in
            groups.withLock { _ = $0.insert(pid) }
            ProcessGroupSignals.system.send(pid, signal)
        }, hasLiveMembers: ProcessGroupSignals.system.hasLiveMembers)
        let discussion = f.makeDiscussion(center: f.center, runner: {
            CappedLiveDiscussionRunner(runner: BotTurnRunner(temporaryRoot: f.directory.url, group: signals),
                                       starts: starts, maximumStarts: 3)
        })
        defer { stopLiveDiscussionAndWait(discussion) }
        let host = try f.bot("甲助理", agent: .claude)
        let peer = try f.bot("乙助理", agent: .codex)
        var config = host.configuration
        config.responsibility = "先問乙助理他專案的決定，再總結"
        try f.center.edit(host.id, configuration: config)
        let group = try discussion.create(name: "合成規格交接", members: [host.id, peer.id], hostID: host.id)
        let samples = ["主持人專案代號是山雀三號。", "本專案的決定是設計代號海豚四號。"]
        for (member, sample) in zip(group.members, samples) {
            try Data(sample.utf8).write(to: URL(fileURLWithPath: member.projectRoot).appendingPathComponent("notes.md"))
        }
        try discussion.send("""
        甲助理，第一次請用 next 交接給乙助理，請他讀取自己專案的 notes.md，把決定的代號填入 reply。
        乙助理寫出決定後可以結束。若有交回甲助理總結，甲助理應總結並結束。
        """, in: group.id)
        let deadline = ContinuousClock.now + .seconds(100)
        while discussion.state(group.id) == .answering, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let messages = discussion.messages(group.id)
        guard messages.count >= 2, messages.allSatisfy({ $0.state == .completed }) else {
            return XCTFail("真 AI 交接未完成（\(messages.last?.state.rawValue ?? "無訊息")）。\n\(botLiveFailureNote(messages.last?.note))")
        }
        XCTAssertEqual(discussion.state(group.id), .idle)
        XCTAssertEqual(messages[0].botID, host.id)
        XCTAssertEqual(messages[1].botID, peer.id)
        XCTAssertEqual(messages[1].sender.id, host.id.description)
        XCTAssertTrue(messages[1].reply?.contains("海豚四號") == true)
        XCTAssertTrue((2...3).contains(starts.withLock { $0 }))
        for (member, sample) in zip(group.members, samples) {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: member.projectRoot), ["notes.md"])
            XCTAssertEqual(try String(contentsOfFile: member.projectRoot + "/notes.md", encoding: .utf8), sample)
        }
        let cleaned = groups.withLock { $0 }
        XCTAssertFalse(cleaned.isEmpty)
        XCTAssertTrue(cleaned.allSatisfy { !signals.hasLiveMembers($0) && kill($0, 0) == -1 })
    }
}

struct CappedLiveDiscussionRunner: BotTurnRunning {
    let runner: any BotTurnRunning
    let starts: OSAllocatedUnfairLock<Int>
    let maximumStarts: Int

    func run(_ request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void) async -> BotTurnResult {
        let allowed = starts.withLock { count in
            guard count < maximumStarts else { return false }
            count += 1
            return true
        }
        guard allowed else { return .failed("真 AI 測試已用完 \(maximumStarts) 次啟動額度。") }
        return await runner.run(request, onTimeout: onTimeout)
    }

    func stop(force: Bool) { runner.stop(force: force) }
    func requestForceStop() -> DispatchGroup? { runner.requestForceStop() }
}

extension BotDiscussionTests {
    func testSimulatedLiveCapsRejectAnotherStart() async {
        struct MustNotStart: BotTurnRunning {
            func run(_ request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void) async -> BotTurnResult {
                XCTFail("超過額度仍啟動 runner。")
                return .stopped
            }
            func stop(force: Bool) {}
        }
        let request = BotTurnRequest(agent: .claude, directory: FileManager.default.temporaryDirectory, prompt: "")
        for maximum in [2, 3] {
            let runner = CappedLiveDiscussionRunner(runner: MustNotStart(), starts: .init(initialState: maximum), maximumStarts: maximum)
            let result = await runner.run(request, onTimeout: {})
            XCTAssertEqual(result, .failed("真 AI 測試已用完 \(maximum) 次啟動額度。"))
        }
    }
}
