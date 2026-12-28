import XCTest
@testable import Splex

@MainActor
final class BotWorkCoordinatorTests: XCTestCase {
    func testSimulatedAIFirstThreeReturnsStopAndEachResumeAddsOneRound() async throws {
        let f = try await BotWorkFixture()
        try f.coordinator.send("派工", in: f.group.id)
        try await f.runner(0).finish(reply: BotLeadReply(reply: "交辦", remember: "", work: BotWorkTestSupport.brief, plans: []))
        try await f.wait { !f.center.works.isEmpty }
        let id = try XCTUnwrap(f.center.works.first?.id)
        for round in 1...5 {
            if round > 3 { try f.coordinator.resume(id) }
            let developer = try await f.runner(round * 2 - 1)
            if round > 1 { XCTAssertTrue(developer.request?.prompt.contains("修正 \(round - 1)") == true) }
            try developer.develop()
            try await f.runner(round * 2).review(.returnForChanges, reason: "修正 \(round)")
            if round >= 3 {
                try await f.waitForState(.needsAttention, id)
                XCTAssertEqual(f.coordinator.work(id)?.rejectionCount, round)
                XCTAssertTrue(f.coordinator.work(id)?.reason?.contains("修正 \(round)") == true)
                XCTAssertEqual(f.runners.count, 1 + round * 2)
                if round == 3 {
                    XCTAssertEqual(f.center.messages(in: f.group.conversationID).count { $0.reply != nil }, 7)
                }
            }
        }
        XCTAssertEqual(f.tasks.tasks.count, 1)
    }

    func testSimulatedAIReturnThenPassLeavesTaskReviewing() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        try await f.runner(0).develop()
        try await f.runner(1).review(.returnForChanges, reason: "加一行")
        try await f.runner(2).develop()
        try await f.runner(3).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        let work = try XCTUnwrap(f.coordinator.work(id))
        XCTAssertEqual(work.rejectionCount, 1)
        XCTAssertEqual(work.rounds.map(\.verdict), [.returnForChanges, .pass])
        XCTAssertNotNil(work.approvedFingerprint)
        XCTAssertEqual(try f.task(id).state, .reviewing)
    }

    func testResumeNoteSurvivesInterruptedDevelopmentAndIsUsedInReview() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        let first = try await f.runner(0)
        f.coordinator.stop(id)
        first.finish(.stopped)
        let task = try f.task(id)
        await f.coordinator.willReleaseWorktree(task.id)
        let note = "續作時補上秒數換算"
        try f.coordinator.resume(id, note: note)
        let interrupted = try await f.runner(1)
        XCTAssertTrue(interrupted.request?.prompt.contains(note) == true)
        XCTAssertTrue(String(decoding: try Data(contentsOf: f.botStore.fileURL), as: UTF8.self).contains(note))

        f.center.prepareForTermination()
        interrupted.finish(.stopped)
        await f.coordinator.willReleaseWorktree(task.id)
        f.reload()
        f.coordinator.reconcileOnLaunch()
        try f.coordinator.resume(id)
        let continued = try await f.runner(2)
        XCTAssertTrue(continued.request?.prompt.contains(note) == true)
        try continued.develop()
        let review = try await f.runner(3)
        XCTAssertTrue(review.request?.prompt.contains(note) == true)
        try review.review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        XCTAssertEqual(try f.task(id).id, task.id)
    }

    func testInvalidReturnStaysInHistoryWithoutEnteringLaterPrompts() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        try await f.runner(0).develop()
        let review = try await f.runner(1)
        try f.write("sample.txt", "審查期間變更\n", in: review.request?.directory)
        let invalidReason = "過期審查要求：刪除既有內容"
        try review.finish(reply: BotReviewReply(reply: "原始審查回覆", verdict: .returnForChanges, reason: invalidReason))
        try await f.waitForState(.needsAttention, id)
        let round = try XCTUnwrap(f.coordinator.work(id)?.rounds.last)
        XCTAssertEqual(round.reviewReply, "原始審查回覆")
        XCTAssertEqual(round.reason, invalidReason)
        XCTAssertNil(round.verdict)
        XCTAssertEqual(f.coordinator.work(id)?.rejectionCount, 0)

        try f.coordinator.resume(id, note: "保留現有內容")
        let developer = try await f.runner(2)
        XCTAssertFalse(developer.request?.prompt.contains(invalidReason) ?? true)
        try developer.develop()
        let nextReview = try await f.runner(3)
        XCTAssertFalse(nextReview.request?.prompt.contains(invalidReason) ?? true)
        try nextReview.review(.pass)
        try await f.waitForState(.awaitingDecision, id)
    }

    func testReturnAfterApprovalRevokesMergeFingerprint() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        try await f.runner(0).develop()
        try await f.runner(1).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        XCTAssertNotNil(f.coordinator.work(id)?.approvedFingerprint)

        try f.coordinator.resume(id, note: "重新核對")
        try await f.runner(2).develop()
        try await f.runner(3).review(.returnForChanges, reason: "補一項")
        let developer = try await f.runner(4)
        XCTAssertNil(f.coordinator.work(id)?.approvedFingerprint)
        f.coordinator.stop(id)
        developer.finish(.stopped)
        let task = try f.task(id)
        await f.coordinator.willReleaseWorktree(task.id)
        _ = try await f.tasks.beginMerge(task.id)
        let result = await f.coordinator.reviewBeforeMerge(task.id)
        XCTAssertEqual(result, .neverApproved)
        try await f.tasks.cancelMerge(task.id)
    }

    func testStartupReconcilesFromTasksFileAndResumesTheRecordedStep() async throws {
        let f = try await BotWorkFixture()
        var interrupted: [BotWork] = []
        for (state, step) in [(BotWork.State.developing, BotWork.Step.develop), (.checking, .check), (.reviewing, .review)] {
            let taskID = try await f.tasks.createBotTask(repository: f.repository.path, name: "中斷", prompt: "描述", botName: "主程")
            interrupted.append(BotWorkTestSupport.work(state, in: f.group.id, taskID: taskID, nextStep: step))
        }
        let orphan = try await f.tasks.createBotTask(repository: f.repository.path, name: "孤立", prompt: "描述", botName: "主程")
        let missing = BotWorkTestSupport.work(.reviewing, in: f.group.id, taskID: TaskID(), rounds: [BotWorkTestSupport.round()])
        let finished = BotWorkTestSupport.work(.finished, in: f.group.id, taskID: TaskID(), rounds: [BotWorkTestSupport.round()])
        let planned = BotWorkTestSupport.work(.planned, in: f.group.id)
        let waiting = BotWorkTestSupport.work(.awaitingDecision, in: f.group.id, taskID: try await f.tasks.createBotTask(
            repository: f.repository.path, name: "通過", prompt: "描述", botName: "主程"))
        f.center.updateWorks { $0 = interrupted + [missing, finished, planned, waiting] }

        await f.tasks.reconcileOnLaunch()
        f.reload()
        f.coordinator.reconcileOnLaunch()
        XCTAssertEqual(interrupted.map { f.coordinator.work($0.id)?.state }, Array(repeating: .needsAttention, count: 3))
        XCTAssertEqual(f.coordinator.work(missing.id)?.reason, "任務已不在")
        XCTAssertEqual(f.coordinator.work(missing.id)?.rounds.first?.reviewReply, "已核對")
        XCTAssertNil(f.coordinator.work(finished.id)?.reason)
        XCTAssertEqual(f.coordinator.work(planned.id)?.state, .planned)
        XCTAssertEqual(f.coordinator.work(waiting.id)?.state, .awaitingDecision)
        XCTAssertNil(f.tasks.task(orphan)?.botName)
        XCTAssertTrue(f.runners.isEmpty)
        XCTAssertFalse(f.tasks.tasks.contains { f.checks.isRunningOrQueued($0.id) })

        for (index, work) in interrupted.enumerated() {
            try f.coordinator.resume(work.id)
            if index == 0 {
                let developer = try await f.runner(0)
                XCTAssertEqual(developer.request?.permission, .workspaceWrite)
                try developer.develop()
            }
            let review = try await f.runner(index + 1)
            XCTAssertEqual(review.request?.permission, .readOnly)
            if index != 2 {
                XCTAssertEqual(f.coordinator.work(work.id)?.rounds.last?.check, .unconfigured)
            }
            try review.review(.pass)
            try await f.waitForState(.awaitingDecision, work.id)
            XCTAssertEqual(f.coordinator.work(work.id)?.taskID, work.taskID)
        }
        XCTAssertEqual(f.tasks.tasks.count, 5)
    }
}
