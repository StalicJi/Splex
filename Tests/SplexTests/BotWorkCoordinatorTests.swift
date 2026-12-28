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

extension BotWorkCoordinatorTests {
    func testManualCheckDuringDevelopmentCannotBeReusedAfterDevelopment() async throws {
        let check = ProjectCheck(id: CheckID(), name: "模擬檢查", command: "printf '成功\n'")
        let f = try await BotWorkFixture(settings: .init(checks: [check]))
        let id = try f.plan()
        let developer = try await f.runner(0)
        let task = try f.task(id)
        f.checks.toggleRun(task.id)
        try await f.wait { !f.checks.isRunningOrQueued(task.id) && f.tasks.task(task.id)?.lastCheck?.outcome == .passed }
        try developer.develop()
        let review = try await f.runner(1)
        defer { review.finish(.stopped) }
        guard case .finished(let run) = f.coordinator.work(id)?.rounds.last?.check else {
            return XCTFail("開發完應另跑一輪檢查")
        }
        XCTAssertEqual(run.outcome, .passed)
    }

    func testCheckOutputIsRedactedBeforeWritingBotHistory() async throws {
        let check = ProjectCheck(id: CheckID(), name: "模擬檢查", command: "printf 'GITHUB_TOKEN=fake-%s\n' 'history'; exit 1")
        let f = try await BotWorkFixture(settings: .init(checks: [check]))
        let id = try f.plan()
        try await f.runner(0).develop()
        let review = try await f.runner(1)
        defer { review.finish(.stopped) }
        guard case .loaded(let saved) = f.botStore.load() else { return XCTFail("無法讀取模擬 bot 紀錄") }
        let tail = try XCTUnwrap(saved.works.first { $0.id == id }?.rounds.last?.check?.run?.steps.first?.outputTail)
        XCTAssertTrue(tail.contains("GITHUB_TOKEN=[已遮蔽]"))
        XCTAssertFalse(tail.contains("fake-history"))
    }

    func testFailedReturnSaveStopsBeforeTheNextDeveloperTurn() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        try await f.runner(0).develop()
        let review = try await f.runner(1)
        let file = f.botStore.fileURL
        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("original"))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try review.review(.returnForChanges, reason: "模擬退回")
        try await f.wait { f.coordinator.work(id)?.state == .needsAttention || f.runners.count > 2 }
        XCTAssertEqual(f.coordinator.work(id)?.state, .needsAttention)
        XCTAssertEqual(f.runners.count, 2)
        XCTAssertTrue(f.center.persistenceError?.contains("無法儲存 bots.json") == true)
        if f.runners.count > 2 { f.coordinator.stop(id); f.runners.last?.finish(.stopped) }
    }
}

extension BotWorkCoordinatorTests {
    func testRecoveredTaskFileInterruptsWorkWithoutMarkingItFinished() async throws {
        let f = try await BotWorkFixture()
        let taskID = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬", prompt: "模擬", botName: "主程")
        let work = BotWorkTestSupport.work(.developing, in: f.group.id, taskID: taskID)
        f.center.updateWorks { $0.append(work) }
        try Data("模擬損毀".utf8).write(to: f.taskStore.fileURL)
        let loaded: Bool
        if case .loaded = f.taskStore.load() { loaded = true }
        else { loaded = false }
        XCTAssertFalse(loaded)
        f.reload()
        f.coordinator.reconcileOnLaunch(tasksLoaded: loaded)
        XCTAssertEqual(f.coordinator.work(work.id)?.state, .needsAttention)
        XCTAssertEqual(f.coordinator.work(work.id)?.reason, "工作已中斷。")
    }

    func testRecoveredBotFileDoesNotClearBotTaskName() async throws {
        let f = try await BotWorkFixture()
        let taskID = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬", prompt: "模擬", botName: "主程")
        try Data("模擬損毀".utf8).write(to: f.botStore.fileURL)
        f.reload()
        XCTAssertNotNil(f.center.persistenceError)
        f.coordinator.reconcileOnLaunch(tasksLoaded: true)
        XCTAssertEqual(f.tasks.task(taskID)?.botName, "主程")
    }

    func testPartiallyRecoveredBotFileInterruptsReadableWorkWithoutClearingBotName() async throws {
        let f = try await BotWorkFixture()
        let id = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬工作", prompt: "模擬", botName: "主程")
        let work = BotWorkTestSupport.work(.checking, in: f.group.id, taskID: TaskID())
        f.center.updateWorks { $0.append(work) }
        let file = f.botStore.fileURL
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        var json = try XCTUnwrap(object as? [String: Any])
        var works = try XCTUnwrap(json["works"] as? [Any])
        works.append(["broken": true])
        json["works"] = works
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        f.reload()
        XCTAssertNotNil(f.center.persistenceError)
        f.coordinator.reconcileOnLaunch(tasksLoaded: true)
        XCTAssertEqual(f.coordinator.work(work.id)?.state, .needsAttention)
        XCTAssertEqual(f.coordinator.work(work.id)?.reason, "工作已中斷。")
        XCTAssertEqual(f.tasks.task(id)?.botName, "主程")
    }

}

extension BotWorkCoordinatorTests {
    func testManualCheckOverlappingDevelopmentIsStaleAndDoesNotClaimBotChanges() async throws {
        let runner = FakeTaskCheckRunner()
        let settings = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "模擬檢查", command: "true")])
        let f = try await BotWorkFixture(settings: settings, makeCheck: { runner })
        let id = try f.plan()
        let developer = try await f.runner(0)
        defer { developer.finish(.stopped); runner.finish(.cancelled) }
        let task = try f.task(id)
        f.checks.toggleRun(task.id)
        try await f.wait { runner.isRunning }
        try f.write("sample.txt", "由模擬開發者修改\n", in: developer.request?.directory)
        runner.finish(.passed)
        try await f.wait { f.tasks.task(task.id)?.lastCheck?.outcome == .passed && !f.checks.isRunningOrQueued(task.id) }
        XCTAssertTrue(f.checks.status(of: task.id).isStale)
        XCTAssertEqual(f.tasks.task(task.id)?.lastCheck?.modifiedPaths, [])
    }

    func testRelaunchDoesNotReuseUnknownCheckButReusesNewCheck() async throws {
        let settings = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "模擬檢查", command: "true")])
        let f = try await BotWorkFixture(settings: settings)
        let id = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬工作", prompt: "模擬", botName: "主程")
        f.checks.toggleRun(id)
        try await f.wait { f.tasks.task(id)?.lastCheck?.outcome == .passed && !f.checks.isRunningOrQueued(id) }
        f.reload()
        let fresh = await f.checks.requestBotCheck(id).wait()
        guard case .finished(let run) = fresh.outcome else {
            return XCTFail("啟動前的檢查結果應重跑")
        }
        XCTAssertEqual(run.outcome, .passed)
        let reused = await f.checks.requestBotCheck(id).wait()
        XCTAssertEqual(reused.outcome, .reused(run))
    }

    func testEmptyTaskFileStillMarksDispatchInterrupted() async throws {
        let f = try await BotWorkFixture()
        guard case .empty = f.taskStore.load() else { return XCTFail("測試前提應為沒有 tasks.json") }
        let work = BotWorkTestSupport.work(.dispatching, in: f.group.id)
        f.center.updateWorks { $0.append(work) }
        f.reload()
        f.coordinator.reconcileOnLaunch(tasksLoaded: false)
        XCTAssertEqual(f.coordinator.work(work.id)?.state, .needsAttention)
        XCTAssertEqual(f.coordinator.work(work.id)?.reason, "工作已中斷。")
    }
}

extension BotWorkCoordinatorTests {
    func testBotCheckRerunsWhenNameCommandOrderOrTimeoutChanges() async throws {
        let one = ProjectCheck(id: CheckID(), name: "模擬一", command: "true")
        let two = ProjectCheck(id: CheckID(), name: "模擬二", command: ":")
        let original = ProjectCheckSettings(checks: [one, two])
        var renamed = original
        renamed.checks[0].name = "新名稱"
        var changedCommand = original
        changedCommand.checks[0].command = "false"
        var reordered = original
        reordered.checks.reverse()
        var changedTimeout = original
        changedTimeout.timeoutMinutes += 1

        for (change, next) in [("名稱", renamed), ("指令", changedCommand), ("順序", reordered), ("逾時", changedTimeout)] {
            let f = try await BotWorkFixture(settings: original)
            let id = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬工作", prompt: "模擬", botName: "主程")
            let first = await f.checks.requestBotCheck(id).wait()
            XCTAssertEqual(first.outcome.run?.outcome, .passed)
            f.workspaces.saveCheckSettings(next, forRepository: f.repository.path)

            let result = await f.checks.requestBotCheck(id).wait()
            guard case .finished(let run) = result.outcome else {
                XCTFail("改了\(change)應重跑檢查")
                continue
            }
            XCTAssertEqual(run.steps.map(\.name), next.checks.map(\.name))
            XCTAssertEqual(run.steps.map(\.command), next.checks.map(\.command))
            XCTAssertEqual(run.outcome, change == "指令" ? .failed(step: 0) : .passed)
            let unchanged = await f.checks.requestBotCheck(id).wait()
            XCTAssertEqual(unchanged.outcome, .reused(run))
        }
    }

    func testAutomaticCheckOverlappingEitherSideOfDevelopmentIsStaleButPostDevelopmentCheckIsValid() async throws {
        for checkFirst in [true, false] {
            let overlapping = FakeTaskCheckRunner()
            let fresh = FakeTaskCheckRunner()
            var runners = [overlapping, fresh].makeIterator()
            let settings = ProjectCheckSettings(checks: [.init(id: CheckID(), name: "模擬檢查", command: "true")])
            let f = try await BotWorkFixture(settings: settings, makeCheck: { runners.next() ?? FakeTaskCheckRunner() })
            let taskID = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬工作",
                                                         prompt: "模擬", botName: "主程")
            let plan = try f.plan(start: false, taskID: taskID)
            let earlier = checkFirst ? f.checks.requestBotCheck(taskID) : nil
            if checkFirst { try await f.wait { overlapping.isRunning } }
            try f.coordinator.start(plan)
            let developer = try await f.runner(0)
            defer { developer.finish(.stopped); overlapping.finish(.cancelled); fresh.finish(.cancelled) }
            let request = earlier ?? f.checks.requestBotCheck(taskID)
            try await f.wait { overlapping.isRunning }
            try f.write("sample.txt", "由模擬開發者修改\n", in: developer.request?.directory)
            overlapping.finish(.passed)
            let overlap = await request.wait()
            XCTAssertTrue(overlap.isStale, "先開檢查：\(checkFirst)")
            XCTAssertEqual(overlap.outcome.run?.modifiedPaths, [], "先開檢查：\(checkFirst)")

            try developer.develop()
            try await f.wait { fresh.isRunning || f.runners.count > 1 }
            XCTAssertTrue(fresh.isRunning, "重疊結果不能供開發後的檢查重用")
            fresh.finish(.passed)
            let reviewer = try await f.runner(1)
            defer { reviewer.finish(.stopped) }
            XCTAssertEqual(f.coordinator.work(plan)?.rounds.last?.checkWasStale, false)
            XCTAssertEqual(f.coordinator.work(plan)?.rounds.last?.checkApplies, true)
        }
    }
}
