import XCTest
@testable import Splex

@MainActor
final class BotWorkIntegrationTests: XCTestCase {
    func testSimulatedAIDispatchCreatesDateBranchesAndGivesWaitingUserPriority() async throws {
        let f = try await BotWorkFixture()
        let start = try await f.run("rev-parse", "HEAD")
        try f.write("sample.txt", "還沒提交")
        let userMessage = try f.coordinator.send(
            "@總監 Modbus 設備設定加一個「延遲」欄位，單位毫秒。你派給 @主程 寫，審過沒問題再跟我說。", in: f.group.id)
        let lead = try await f.runner(0)
        XCTAssertEqual(lead.request?.agent, .claude)
        XCTAssertEqual(lead.request?.permission, .readOnly)
        try lead.finish(reply: BotLeadReply(
            reply: "交辦", remember: "", work: BotWorkTestSupport.brief, plans: [BotWorkTestSupport.brief]))
        let developer = try await f.runner(1)
        let work = try XCTUnwrap(f.center.works.first)
        let task = try f.task(work.id)
        XCTAssertNotNil(task.branch.range(of: #"^task/[0-9]{8}-1$"#, options: .regularExpression))
        XCTAssertEqual(task.name, BotWorkTestSupport.brief.title)
        XCTAssertEqual(task.botName, "主程")
        XCTAssertNil(task.origin)
        XCTAssertEqual(task.baseBranch, "main")
        XCTAssertEqual(task.baseCommit, start)
        XCTAssertEqual(developer.request?.directory.path, task.worktreePath)
        XCTAssertEqual(developer.request?.permission, .workspaceWrite)
        XCTAssertTrue(developer.request?.prompt.contains(start) == true)
        XCTAssertTrue(developer.request?.prompt.contains("你的 worktree 沒有這些修改") == true)
        let branchStart = try await f.run("rev-parse", "HEAD", in: developer.request?.directory)
        XCTAssertEqual(branchStart, start)
        XCTAssertEqual(f.workspaces.selectedWorkspace?.id, f.selected)
        XCTAssertNil(f.engine.createdSessions.last?.configuration.command)
        guard case .loaded(let stored) = f.botStore.load() else { return XCTFail("工作未存檔") }
        XCTAssertEqual(stored.works.first?.taskID, task.id)
        let history = f.center.messages(in: f.group.conversationID)
        XCTAssertEqual(history.first { $0.id == userMessage }?.responder?.id, f.group.leadID.description)
        XCTAssertTrue(history.contains { $0.workID == work.id && $0.content.contains(start) && $0.content.contains("拿不到") })

        try f.coordinator.send("@主程 現在狀態？", in: f.group.id)
        XCTAssertTrue(f.center.status(in: f.group.conversationID).hasQueuedMessage)
        try developer.develop()
        let userReply = try await f.runner(2)
        XCTAssertEqual(userReply.request?.agent, .codex)
        XCTAssertEqual(userReply.request?.permission, .readOnly)
        XCTAssertEqual(f.runners.count, 3)
        try userReply.reply("正在審查")
        try await f.runner(3).review(.pass)
        try await f.waitForState(.awaitingDecision, work.id)
        let planned = try XCTUnwrap(f.coordinator.works(in: f.group.id, section: .planned).first)
        try f.coordinator.start(planned.id)
        let second = try await f.runner(4)
        XCTAssertEqual(try f.task(planned.id).name, task.name)
        XCTAssertEqual(try f.task(planned.id).branch, String(task.branch.dropLast()) + "2")
        f.coordinator.stop(planned.id)
        second.finish(.stopped)
        await f.coordinator.willReleaseWorktree(try f.task(planned.id).id)
    }

    func testWorkNoticesPersistFiveKindsInConversation() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        try await f.runner(0).develop()
        try await f.runner(1).review(.returnForChanges, reason: "補上一行")
        let retry = try await f.runner(2)
        f.coordinator.stop(id)
        retry.finish(.stopped)
        await f.coordinator.willReleaseWorktree(try f.task(id).id)
        try f.coordinator.resume(id)
        try await f.runner(3).develop()
        try await f.runner(4).review(.pass)
        try await f.waitForState(.awaitingDecision, id)

        let file = try Data(contentsOf: f.botStore.fileURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: file) as? [String: Any])
        let conversations = try XCTUnwrap(root["conversations"] as? [String: [[String: Any]]])
        let messages = try XCTUnwrap(conversations[f.group.conversationID.description])
        XCTAssertEqual(messages.compactMap { $0["workNoticeKind"] as? String },
                       ["dispatch", "check", "returned", "needsAttention", "check", "approved"])
        XCTAssertTrue(messages.filter { $0["workNoticeKind"] != nil }.allSatisfy { $0["workID"] as? String == id.description })
        f.reload()
        let loaded = f.center.messages(in: f.group.conversationID)
        XCTAssertEqual(loaded.compactMap(\.workNoticeKind),
                       [.dispatch, .check, .returned, .needsAttention, .check, .approved])
        XCTAssertTrue(loaded.contains { $0.workID == id && $0.workNoticeKind == nil })
    }

    func testDetachedAndFailedPersistenceDoNotStartDevelopment() async throws {
        let f = try await BotWorkFixture()
        try await f.run("checkout", "--detach", "-q")
        let detached = try f.plan()
        try await f.waitForState(.needsAttention, detached)
        XCTAssertTrue(f.coordinator.work(detached)?.reason?.contains("detached HEAD") == true)
        XCTAssertTrue(f.tasks.tasks.isEmpty)
        let branches = try await f.run("branch", "--list", "task/*")
        XCTAssertEqual(branches, "")
        try await f.run("checkout", "-q", "main")

        let path = f.botStore.fileURL
        let backup = f.directory.url.appendingPathComponent("original.json")
        f.tasks.onChange = {
            guard f.tasks.tasks.count == 1 else { return }
            f.tasks.onChange = nil
            do {
                try FileManager.default.moveItem(at: path, to: backup)
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            } catch { XCTFail(error.localizedDescription) }
        }
        let failed = try f.plan()
        try await f.waitForState(.needsAttention, failed)
        XCTAssertTrue(f.coordinator.work(failed)?.reason?.contains("無法儲存") == true)
        XCTAssertTrue(f.runners.isEmpty)
        let task = try f.task(failed)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: backup, to: path)
        try f.coordinator.resume(failed)
        let developer = try await f.runner(0)
        XCTAssertEqual(developer.request?.directory.path, task.worktreePath)
        XCTAssertEqual(f.tasks.tasks.map(\.id), [task.id])
        guard case .loaded(let stored) = f.botStore.load() else { return XCTFail("任務連結未儲存") }
        XCTAssertEqual(stored.works.first { $0.id == failed }?.taskID, task.id)
        try developer.develop()
        try await f.runner(1).review(.pass)
        try await f.waitForState(.awaitingDecision, failed)
    }

    func testResumeDoesNotStartDevelopmentWhileSavingIsBlocked() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        let developer = try await f.runner(0)
        let task = try f.task(id)
        f.coordinator.stop(id)
        developer.finish(.stopped)
        await f.coordinator.willReleaseWorktree(task.id)

        let path = f.botStore.fileURL
        let backup = path.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: path, to: backup)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        try f.coordinator.resume(id, note: "存好再開工")
        try await f.wait { f.coordinator.work(id)?.state == .needsAttention || f.runners.count > 1 }
        XCTAssertEqual(f.runners.count, 1)
        if f.runners.count > 1 {
            let unexpected = try await f.runner(1)
            f.coordinator.stop(id)
            unexpected.finish(.stopped)
            await f.coordinator.willReleaseWorktree(task.id)
            return
        }
        XCTAssertTrue(f.coordinator.work(id)?.reason?.contains("無法儲存") == true)
        XCTAssertEqual(f.tasks.tasks.map(\.id), [task.id])
        XCTAssertFalse(f.coordinator.actions(for: id).contains(.deletePlan))
        XCTAssertThrowsError(try f.coordinator.deletePlan(id))

        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: backup, to: path)
        try await f.wait { f.coordinator.actions(for: id).contains(.resume) }
        try f.coordinator.resume(id)
        let resumed = try await f.runner(1)
        XCTAssertTrue(resumed.request?.prompt.contains("存好再開工") == true)
        XCTAssertEqual(resumed.request?.directory.path, task.worktreePath)
        try resumed.develop()
        try await f.runner(2).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
    }

    func testSimulatedAISerializesDispatchAndWaitsForProcessBeforeRelease() async throws {
        let f = try await BotWorkFixture()
        let first = try f.plan()
        let second = try f.plan(start: false)
        XCTAssertThrowsError(try f.coordinator.start(first))
        XCTAssertThrowsError(try f.coordinator.start(second))
        let runner = try await f.runner(0)
        let task = try f.task(first)
        f.coordinator.stop(first)
        f.coordinator.stop(first)
        XCTAssertEqual(runner.stops, [false])
        XCTAssertThrowsError(try f.coordinator.resume(first))
        XCTAssertThrowsError(try f.coordinator.start(second))
        let removal = Task { await f.tasks.discard(task.id) }
        try await f.wait { f.tasks.isBusy(task.id) }
        XCTAssertNotNil(f.tasks.task(task.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: task.worktreePath))
        runner.finish(.stopped)
        await removal.value
        XCTAssertEqual(f.tasks.tasks.count, 0)
        XCTAssertEqual(f.coordinator.work(first)?.removalReason, .discarded)
        XCTAssertEqual(f.runners.count, 1)
        try f.coordinator.start(second)
        let next = try await f.runner(1)
        XCTAssertThrowsError(try f.coordinator.resume(first))
        f.coordinator.stop(second)
        next.finish(.stopped)
        await f.coordinator.willReleaseWorktree(try f.task(second).id)
    }

    func testActiveGroupRejectsResumeAndStoresNewLeadDispatchAsPlan() async throws {
        let f = try await BotWorkFixture()
        let stopped = try f.plan()
        let first = try await f.runner(0)
        f.coordinator.stop(stopped)
        first.finish(.stopped)
        await f.coordinator.willReleaseWorktree(try f.task(stopped).id)
        let active = try f.plan()
        let second = try await f.runner(1)
        XCTAssertThrowsError(try f.coordinator.resume(stopped))
        try f.coordinator.send("另外派一件", in: f.group.id)
        try second.develop()
        let lead = try await f.runner(2)
        try lead.finish(reply: BotLeadReply(reply: "已交辦", remember: "", work: BotWorkTestSupport.brief, plans: []))
        let review = try await f.runner(3)
        try await f.wait { f.coordinator.works(in: f.group.id, section: .planned).count == 1 }
        XCTAssertNil(f.coordinator.works(in: f.group.id, section: .planned).first?.taskID)
        XCTAssertEqual(f.coordinator.work(stopped)?.state, .needsAttention)
        try review.review(.pass)
        try await f.waitForState(.awaitingDecision, active)
        XCTAssertEqual(f.tasks.tasks.count, 2)
    }

    func testStagedMergeChecksCommitAndPreservesHistoryAcrossCleanupRetry() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        let developer = try await f.runner(0)
        try f.write("sample.txt", "審過的內容\n", in: developer.request?.directory)
        try developer.develop()
        try await f.runner(1).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        let task = try f.task(id)
        let initialMain = try await f.run("rev-parse", "HEAD")
        _ = try await f.tasks.beginMerge(task.id)
        let matches = await f.coordinator.reviewBeforeMerge(task.id)
        XCTAssertEqual(matches, .matches)
        XCTAssertThrowsError(try f.coordinator.resume(id, note: "試著繼續"))
        XCTAssertEqual(f.tasks.task(task.id)?.state, .reviewing)
        try await f.tasks.cancelMerge(task.id)
        XCTAssertNotNil(f.coordinator.work(id)?.approvedFingerprint)

        try f.write("sample.txt", "審查後改了\n", in: developer.request?.directory)
        _ = try await f.tasks.beginMerge(task.id)
        let differs = await f.coordinator.reviewBeforeMerge(task.id)
        XCTAssertEqual(differs, .differs)
        try await f.tasks.cancelMerge(task.id)
        try f.write("sample.txt", "審過的內容\n", in: developer.request?.directory)
        _ = try await f.tasks.beginMerge(task.id)
        try f.write("sample.txt", "收進 squash 後才改\n", in: developer.request?.directory)
        let lateChange = await f.coordinator.reviewBeforeMerge(task.id)
        XCTAssertEqual(lateChange, .matches)
        let mainDuringSheet = try await f.run("rev-parse", "HEAD")
        XCTAssertEqual(initialMain, mainDuringSheet)
        try await f.tasks.finishMerge(task.id, message: "使用者合併")
        guard case .cleanupFailed? = f.tasks.task(task.id)?.state else { return XCTFail("應先保留合併後變更") }
        await f.tasks.retryCleanup(task.id)
        XCTAssertNil(f.tasks.task(task.id))
        XCTAssertEqual(f.coordinator.work(id)?.removalReason, .merged)
        XCTAssertEqual(f.coordinator.work(id)?.rounds.last?.reviewReply, "審查完成")
        let mainContent = try await f.run("show", "HEAD:sample.txt")
        let commitCount = try await f.run("rev-list", "--count", "\(initialMain)..HEAD")
        XCTAssertEqual(mainContent, "審過的內容")
        XCTAssertEqual(commitCount, "1")
    }

    func testMergeWaitsForReviewCleanupAndForgetAfterMergeKeepsMergedReason() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        let developer = try await f.runner(0)
        try f.write("sample.txt", "修改\n", in: developer.request?.directory)
        try developer.develop()
        let review = try await f.runner(1)
        let task = try f.task(id)

        let merge = Task { try await f.tasks.beginMerge(task.id) }
        try await f.wait { f.tasks.isBusy(task.id) && review.stops == [false] }
        XCTAssertNil(f.tasks.stagedTaskCommit(task.id))
        XCTAssertThrowsError(try f.coordinator.resume(id))
        try review.review(.pass)
        _ = try await merge.value
        XCTAssertNotNil(f.tasks.stagedTaskCommit(task.id))
        XCTAssertEqual(f.coordinator.work(id)?.state, .needsAttention)
        XCTAssertNil(f.coordinator.work(id)?.approvedFingerprint)
        let premergeReview = await f.coordinator.reviewBeforeMerge(task.id)
        XCTAssertEqual(premergeReview, .neverApproved)

        try f.write("sample.txt", "合併開始後才加\n", in: developer.request?.directory)
        try await f.tasks.finishMerge(task.id, message: "使用者合併")
        guard case .cleanupFailed? = f.tasks.task(task.id)?.state else { return XCTFail("應保留合併後修改") }
        f.tasks.forget(task.id)
        XCTAssertNil(f.tasks.task(task.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: task.worktreePath))
        XCTAssertEqual(f.coordinator.work(id)?.removalReason, .merged)
        XCTAssertEqual(f.runners.count, 2)
    }

    func testResumeReturnsTaskToWorkingAndForgetMarksMissingTask() async throws {
        let f = try await BotWorkFixture()
        let id = try f.plan()
        try await f.runner(0).develop()
        try await f.runner(1).review(.pass)
        try await f.waitForState(.awaitingDecision, id)
        try f.coordinator.resume(id, note: "補充一行")
        let resumed = try await f.runner(2)
        XCTAssertEqual(try f.task(id).state, .working)
        XCTAssertTrue(resumed.request?.prompt.contains("補充一行") == true)
        f.coordinator.stop(id)
        resumed.finish(.stopped)
        let task = try f.task(id)
        await f.coordinator.willReleaseWorktree(task.id)
        try FileManager.default.moveItem(atPath: task.worktreePath, toPath: f.directory.url.appendingPathComponent("moved").path)
        await f.tasks.reconcileOnLaunch()
        XCTAssertEqual(f.tasks.task(task.id)?.state, .missing)
        f.tasks.forget(task.id)
        XCTAssertEqual(f.coordinator.work(id)?.removalReason, .forgotten)
        XCTAssertEqual(f.coordinator.work(id)?.rounds.first?.verdict, .pass)
    }
}

extension BotWorkIntegrationTests {
    private enum CheckCase: String, CaseIterable {
        case passed, failed, timedOut, unconfigured, disabled, runningStopped, queuedStopped, queuedDisabled, reused, missing

        var isQueued: Bool { self == .queuedStopped || self == .queuedDisabled }

        var settings: ProjectCheckSettings {
            let tick = "printf x >> .check-count"
            let first = isQueued ? "case \"$PWD\" in *hold) sleep 30;; esac; " + tick : tick
            let commands: [String] = switch self {
            case .unconfigured: []
            case .failed: [first, tick + "; exit 7"]
            case .timedOut, .runningStopped: [tick + "; sleep 30"]
            default: [first, tick]
            }
            return ProjectCheckSettings(checks: commands.enumerated().map {
                ProjectCheck(id: CheckID(), name: "檢查 \($0.offset + 1)", command: $0.element)
            }, runsAutomatically: self != .disabled)
        }

        var invocations: Int {
            switch self {
            case .passed, .failed: 2
            case .timedOut, .runningStopped: 1
            default: 0
            }
        }
    }

    func testSimulatedAIRecordsEachRealCheckRequestWithAnOldPassPresent() async throws {
        for scenario in CheckCase.allCases {
            let f = try await BotWorkFixture(settings: scenario.settings,
                                            makeCheck: { BotTestCheckRunner(timeout: scenario == .timedOut ? 0.3 : nil) })
            var queuedBehind: TaskID?
            if scenario.isQueued {
                let peer = try await f.tasks.create(.init(repositoryRoot: f.repository.path, baseBranch: "main",
                                                          name: "hold", prompt: "佔用檢查"))
                f.checks.toggleRun(peer)
                queuedBehind = peer
            }
            let id: BotWorkID
            let old: TaskCheckRun
            var earlierInvocations = 0
            if scenario == .reused {
                let taskID = try await f.tasks.createBotTask(repository: f.repository.path, name: "模擬", prompt: "模擬", botName: "主程")
                f.checks.toggleRun(taskID)
                try await f.wait { f.tasks.task(taskID)?.lastCheck?.outcome == .passed && !f.checks.isRunningOrQueued(taskID) }
                let task = try XCTUnwrap(f.tasks.task(taskID))
                old = try XCTUnwrap(task.lastCheck)
                earlierInvocations = try Data(contentsOf: URL(fileURLWithPath: task.worktreePath).appendingPathComponent(".check-count")).count
                XCTAssertEqual(earlierInvocations, 2)
                id = try f.plan(taskID: taskID)
            } else {
                id = try f.plan()
                _ = try await f.runner(0)
                old = TaskCheckRun(startFingerprint: "old-tree", endFingerprint: "old-tree",
                                   startedAt: Date(timeIntervalSince1970: 1), finishedAt: Date(timeIntervalSince1970: 2),
                                   steps: [], outcome: .passed)
                f.tasks.recordCheck(old, for: try f.task(id).id)
            }
            let developer = try await f.runner(0)
            let task = try f.task(id)
            let directory = try XCTUnwrap(developer.request?.directory)
            let countFile = directory.appendingPathComponent(".check-count")
            if scenario == .missing {
                try FileManager.default.moveItem(at: directory, to: f.directory.url.appendingPathComponent("moved"))
            }
            try developer.develop()

            if scenario.isQueued {
                try await f.wait { f.checks.status(of: task.id).phase == .queued }
                if scenario == .queuedStopped {
                    f.checks.stop(task.id)
                } else {
                    var disabled = scenario.settings
                    disabled.runsAutomatically = false
                    f.workspaces.saveCheckSettings(disabled, forRepository: f.repository.path)
                }
                await f.checks.stopAndWait(try XCTUnwrap(queuedBehind))
            } else if scenario == .runningStopped {
                try await f.wait { FileManager.default.fileExists(atPath: countFile.path) }
                await f.checks.stopAndWait(task.id)
            }

            let review: BotFakeRunner?
            if scenario == .missing {
                try await f.waitForState(.needsAttention, id)
                review = nil
            } else {
                review = try await f.runner(1)
            }
            let result = try XCTUnwrap(f.coordinator.work(id)?.rounds.last?.check)
            switch (scenario, result) {
            case (.passed, .finished(let run)):
                XCTAssertEqual(run.outcome, .passed)
                XCTAssertNotEqual(run, old)
            case (.failed, .finished(let run)):
                XCTAssertEqual(run.outcome, .failed(step: 1))
                XCTAssertEqual(run.steps.map(\.state), [.passed, .failed(exitCode: 7)])
            case (.timedOut, .finished(let run)):
                XCTAssertEqual(run.outcome, .failed(step: 0))
                XCTAssertEqual(run.steps.first?.state, .timedOut)
            case (.reused, .reused(let run)): XCTAssertEqual(run, old)
            case (.unconfigured, .unconfigured), (.disabled, .automaticDisabled), (.queuedDisabled, .automaticDisabled),
                 (.runningStopped, .stopped), (.queuedStopped, .stopped), (.missing, .couldNotStart): break
            default: XCTFail("\(scenario.rawValue) 的結局不符：\(result.statusText)")
            }
            let actual = (try? Data(contentsOf: countFile).count) ?? 0
            XCTAssertEqual(actual - earlierInvocations, scenario.invocations, scenario.rawValue)
            if let review {
                XCTAssertTrue(review.request?.prompt.contains(result.statusText) == true)
                XCTAssertEqual(review.request?.permission, .readOnly)
                try review.review(.pass)
                try await f.waitForState(.awaitingDecision, id)
            }
        }
    }

    func testStoppingWorkDuringCheckCompletionPreventsTheNextTurn() async throws {
        let setting = ProjectCheckSettings(checks: [ProjectCheck(id: CheckID(), name: "檢查", command: "true")])
        let f = try await BotWorkFixture(settings: setting)
        let id = try f.plan()
        let developer = try await f.runner(0)
        let task = try f.task(id)
        f.tasks.onChange = {
            if f.tasks.task(task.id)?.lastCheck?.outcome == .passed {
                f.tasks.onChange = nil
                f.coordinator.stop(id)
            }
        }
        try developer.develop()
        try await f.waitForState(.needsAttention, id)
        await f.coordinator.willReleaseWorktree(task.id)
        XCTAssertEqual(f.coordinator.work(id)?.rounds.last?.check, .stopped)
        XCTAssertEqual(f.runners.count, 1)
    }
}

extension BotWorkIntegrationTests {
    func testDispatchRetryKeepsItsRoundBeforeAndAfterReload() async throws {
        for failures in [1, 2] {
            let f = try await BotWorkFixture()
            let id = try f.plan(start: false)
            try await assertDispatchAfterRetries(id, failures: failures, in: f)
        }
    }

    func testPlanSavedWhileBusyUsesActualDispatchBeforeAndAfterReload() async throws {
        for failures in [0, 1] {
            let f = try await BotWorkFixture()
            let active = try f.plan()
            let developer = try await f.runner(0)
            try f.coordinator.send("再派一件工作", in: f.group.id)
            try developer.develop()
            try await f.runner(1).finish(reply: BotLeadReply(reply: "再交辦一件", remember: "",
                                                             work: BotWorkTestSupport.brief, plans: []))
            let review = try await f.runner(2)
            let planned = try XCTUnwrap(f.coordinator.works(in: f.group.id, section: .planned).first)
            let notice = try XCTUnwrap(f.center.messages(in: f.group.conversationID).last {
                $0.workID == planned.id && $0.workNoticeKind == .dispatch
            })
            XCTAssertTrue(notice.content.contains("已儲存為規劃"))
            XCTAssertNil(planned.taskID)
            try review.review(.pass)
            try await f.wait { f.coordinator.work(active)?.state == .awaitingDecision
                && f.coordinator.actions(for: planned.id).contains(.start) }
            try await Task.sleep(for: .milliseconds(1_100))
            try await assertDispatchAfterRetries(planned.id, failures: failures, in: f)
        }
    }

    private func assertDispatchAfterRetries(_ id: BotWorkID, failures: Int, in f: BotWorkFixture) async throws {
        if failures > 0 { try await f.run("checkout", "--detach", "-q") }
        for attempt in 0..<failures {
            if attempt == 0 { try f.coordinator.start(id) } else { try f.coordinator.resume(id) }
            try await f.wait { f.coordinator.actions(for: id).contains(.resume) }
            XCTAssertNil(f.coordinator.work(id)?.taskID)
        }
        if failures > 0 { try await f.run("checkout", "-q", "main") }
        let runnerIndex = f.runners.count
        if failures == 0 { try f.coordinator.start(id) } else { try f.coordinator.resume(id) }
        let developer = try await f.runner(runnerIndex)

        func assertTimeline() throws {
            let work = try XCTUnwrap(f.coordinator.work(id))
            let dispatches = f.center.messages(in: f.group.conversationID).filter {
                $0.workID == id && $0.workNoticeKind == .dispatch
            }
            let notice = try XCTUnwrap(dispatches.last)
            XCTAssertTrue(notice.content.hasPrefix("已派工至"))
            if dispatches.count > 1 { XCTAssertLessThan(dispatches[0].time, notice.time) }
            let actual = f.coordinator.dispatchedAt(for: id, in: f.group)
            XCTAssertEqual(actual, notice.time)
            let timeline = BotWorkTimeline(work, lead: "總監", developer: "主程", taskState: .working, dispatchedAt: actual)
            let dispatch = try XCTUnwrap(timeline.nodes.firstIndex { $0.title == "總監派工" })
            XCTAssertEqual(timeline.nodes[dispatch].date, notice.time)
            XCTAssertEqual(timeline.nodes[...dispatch].compactMap(\.round).last, failures == 0 ? nil : failures + 1)
            XCTAssertEqual(timeline.nodes[..<dispatch].count { $0.title == "停下" }, failures)
            let times = timeline.nodes.compactMap(\.date)
            XCTAssertEqual(times, times.sorted())
        }
        f.coordinator.stop(id)
        developer.finish(.stopped)
        await f.coordinator.willReleaseWorktree(try f.task(id).id)
        try assertTimeline()
        f.reload()
        try assertTimeline()
    }

    func testStoppingTwoCheckAttemptsDoesNotClaimCarryover() async throws {
        let settings = ProjectCheckSettings(checks: [.init(id: .init(), name: "模擬檢查", command: "true")])
        let first = FakeTaskCheckRunner()
        let second = FakeTaskCheckRunner()
        let third = FakeTaskCheckRunner()
        var runners = [first, second, third]
        let f = try await BotWorkFixture(settings: settings, makeCheck: { runners.removeFirst() })
        let id = try f.plan()
        try await f.runner(0).develop()
        for (index, runner) in [first, second].enumerated() {
            try await f.wait { runner.isRunning }
            f.coordinator.stop(id)
            try await f.wait { f.coordinator.actions(for: id).contains(.resume) }
            if index == 0 { try f.coordinator.resume(id) }
        }
        let work = try XCTUnwrap(f.coordinator.work(id))
        XCTAssertEqual(work.rounds.map(\.check), [.stopped, .stopped])
        let timeline = BotWorkTimeline(work, lead: "總監", developer: "主程", taskState: .working)
        XCTAssertFalse(timeline.nodes.flatMap(\.notes).contains("這一輪沿用上一輪的檢查結果。"))

        try f.coordinator.resume(id)
        try await f.wait { third.isRunning }
        f.checks.stop(try f.task(id).id)
        let review = try await f.runner(1)
        f.coordinator.stop(id)
        review.finish(.stopped)
        try await f.wait { f.coordinator.actions(for: id).contains(.resume) }
        try f.coordinator.resume(id)
        let resumedReview = try await f.runner(2)
        defer { f.coordinator.stop(id); resumedReview.finish(.stopped) }
        let resumed = BotWorkTimeline(try XCTUnwrap(f.coordinator.work(id)), lead: "總監", developer: "主程", taskState: .working)
        XCTAssertEqual(resumed.nodes.flatMap(\.notes).filter { $0 == "這一輪沿用上一輪的檢查結果。" }.count, 1)
    }
}
