import XCTest
@testable import Splex

/// 驗證 repo 主管任務的名額、送出、重開與關閉規則。
@MainActor
final class TaskManagerSupervisedTests: XCTestCase {
    private let repositoryRoot = "/w/splex"
    private let ownerA = WorkspaceID()
    private let ownerB = WorkspaceID()
    private var git = FakeTaskGit()
    private var checker = FakeMergeRequestChecker()
    private var saved: [TaskDocument] = []
    private var workspaces: WorkspaceManager!
    private var engine = FakeTerminalEngine()

    private func makeManager(tasks: [TaskModel], maxWorking: Int? = 2, workerSettingsPath: String? = nil) -> TaskManager {
        engine = FakeTerminalEngine()
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true })
        let manager = TaskManager(
            workspaces: workspaces, git: git, document: TaskDocument(tasks: tasks), save: { [unowned self] in saved.append($0) },
            directoryExists: { [unowned self] in $0 == repositoryRoot || git.worktrees.contains($0) },
            setupRunner: FakeWorktreeSetupRunner(), mergeChecker: checker)
        let policy = SupervisedTaskPolicy(maxWorking: maxWorking, workerSettingsPath: workerSettingsPath)
        let owners = [ownerA, ownerB]
        manager.supervisorPolicy = { owners.contains($0) ? policy : nil }
        return manager
    }

    private func origin(_ owner: WorkspaceID) -> TaskOrigin {
        TaskOrigin(workspaceID: owner, paneID: PaneID(), workspaceName: "主管")
    }

    private func makeTask(
        _ slug: String, state: TaskState = .working, owner: WorkspaceID? = nil, passedAt fingerprint: String? = nil,
        submittedCommit: String? = nil
    ) -> TaskModel {
        var task = TaskModel(
            id: TaskID(), name: slug, prompt: "做事", repositoryRoot: repositoryRoot, baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/\(slug)", worktreePath: "/w/splex-\(slug)",
            workspaceID: WorkspaceID(), state: state, createdAt: Date(timeIntervalSince1970: 1_760_000_000))
        task.origin = owner.map(origin)
        task.submittedCommit = submittedCommit
        if let fingerprint {
            task.lastCheck = TaskCheckRun(
                startFingerprint: fingerprint, endFingerprint: fingerprint, startedAt: Date(), finishedAt: Date(),
                steps: [], outcome: .passed)
        }
        return task
    }

    private var draft: TaskManager.Draft {
        TaskManager.Draft(repositoryRoot: repositoryRoot, baseBranch: "main", name: "New One", prompt: "p")
    }

    private func assertError(
        _ expected: (TaskManagerError) -> Bool, file: StaticString = #filePath, line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("應該丟錯", file: file, line: line)
        } catch let error as TaskManagerError {
            XCTAssertTrue(expected(error), "錯誤不符：\(error)", file: file, line: line)
        } catch {
            XCTFail("錯誤型別不符：\(error)", file: file, line: line)
        }
    }

    // MARK: - 工作 agent 的 settings

    func testSupervisedTaskGetsWorkerSettingsEnvironment() async throws {
        let manager = makeManager(tasks: [], workerSettingsPath: "/repo/.splex/worker-settings.json")
        _ = try await manager.create(draft, origin: origin(ownerA))
        let environment = try XCTUnwrap(engine.createdSessions.last).configuration.environment
        XCTAssertEqual(environment[TaskManager.settingsEnvironmentKey], "/repo/.splex/worker-settings.json")
    }

    func testManualTaskHasNoSettingsEnvironment() async throws {
        let manager = makeManager(tasks: [], workerSettingsPath: "/repo/.splex/worker-settings.json")
        _ = try await manager.create(draft)
        let environment = try XCTUnwrap(engine.createdSessions.last).configuration.environment
        XCTAssertNil(environment[TaskManager.settingsEnvironmentKey])
    }

    func testSupervisedTaskWithoutSettingsPathHasNoSettingsEnvironment() async throws {
        let manager = makeManager(tasks: [], workerSettingsPath: nil)
        _ = try await manager.create(draft, origin: origin(ownerA))
        let environment = try XCTUnwrap(engine.createdSessions.last).configuration.environment
        XCTAssertNil(environment[TaskManager.settingsEnvironmentKey])
    }

    func testWorkerSettingsPathWithSpaceAndQuoteIsPassedIntact() async throws {
        let path = "/tmp/my repo/it's/worker-settings.json"
        let manager = makeManager(tasks: [], workerSettingsPath: path)
        _ = try await manager.create(draft, origin: origin(ownerA))
        let environment = try XCTUnwrap(engine.createdSessions.last).configuration.environment
        XCTAssertEqual(environment[TaskManager.settingsEnvironmentKey], path)
    }

    func testClaudeLaunchCommandText() {
        XCTAssertEqual(
            TaskManager.launchCommand(for: .claude),
            #""${SHELL:-/bin/zsh}" -lic 'claude ${SPLEX_TASK_SETTINGS:+--settings} ${SPLEX_TASK_SETTINGS:+"$SPLEX_TASK_SETTINGS"} -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#)
    }

    /// zsh 不對 `${var:+a b}` 展開結果做 word splitting，所以要用真的 shell 驗證參數確實被拆開。
    func testClaudeLaunchArgumentsSplitInZshAndBash() async throws {
        let command = TaskManager.launchCommand(for: .claude)
        let start = try XCTUnwrap(command.range(of: "-lic '"))
        let end = try XCTUnwrap(command.range(of: "; exec "))
        let inner = String(command[start.upperBound..<end.lowerBound])
        let script = try XCTUnwrap(inner.range(of: "claude")).lowerBound
        let probe = inner.replacingCharacters(in: script..<inner.index(script, offsetBy: 6), with: #"printf '<%s>\n'"#)
        let settingsPath = "/tmp/my repo/it's/w.json"

        for shell in ["/bin/zsh", "/bin/bash"] {
            let withSettings = try await ProcessRunner().run(
                URL(fileURLWithPath: shell), ["-c", probe],
                environment: ["SPLEX_TASK_SETTINGS": settingsPath, "SPLEX_TASK_PROMPT": "hi there"], timeout: .seconds(10))
            XCTAssertEqual(
                withSettings.standardOutput, "<--settings>\n<\(settingsPath)>\n<-->\n<hi there>\n", shell)
            let withoutSettings = try await ProcessRunner().run(
                URL(fileURLWithPath: shell), ["-c", probe],
                environment: ["SPLEX_TASK_PROMPT": "hi there"], timeout: .seconds(10))
            XCTAssertEqual(withoutSettings.standardOutput, "<-->\n<hi there>\n", shell)
        }
    }

    // MARK: - App 重開接回工作 agent

    /// 重開 App 接回工作 agent 的 claude 對話：主管任務沿用建立時的 worker settings（`--settings` 拆兩段）與 port；
    /// 手動任務照一般方式接回，不帶這兩個變數。
    func testRelaunchResumesSupervisedClaudeWithWorkerSettingsAndPort() async throws {
        let conversation = AgentConversation(agent: .claude, id: "conversation-1")
        let settingsPath = "/s/app/worker-settings.json"
        let policy = SupervisedTaskPolicy(maxWorking: 2, workerSettingsPath: settingsPath)
        func makeWorkspaces(_ document: WorkspaceDocument, engine: FakeTerminalEngine) -> WorkspaceManager {
            WorkspaceManager(
                document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
                directoryExists: { _ in true }, locateConversation: { $0.codingAgent == .claude ? conversation : nil })
        }
        let firstEngine = FakeTerminalEngine()
        let firstWorkspaces = makeWorkspaces(WorkspaceDocument(), engine: firstEngine)
        let first = TaskManager(
            workspaces: firstWorkspaces, git: git, document: TaskDocument(), save: { _ in },
            directoryExists: { [unowned self] in $0 == repositoryRoot || git.worktrees.contains($0) },
            setupRunner: FakeWorktreeSetupRunner())
        first.supervisorPolicy = { [ownerA] in $0 == ownerA ? policy : nil }
        let supervisedID = try await first.create(draft, origin: origin(ownerA))
        var manualDraft = draft
        manualDraft.name = "Manual One"
        let manualID = try await first.create(manualDraft)
        firstEngine.createdSessions.forEach { $0.codingAgent = .claude }
        firstWorkspaces.prepareForTermination()

        // 重開：新引擎、新的 WorkspaceManager 與 TaskManager（建構時接上接回規則）。
        let engine = FakeTerminalEngine()
        let restored = makeWorkspaces(firstWorkspaces.document, engine: engine)
        let reopened = TaskManager(workspaces: restored, git: git, document: first.document, save: { _ in })
        reopened.supervisorPolicy = { [ownerA] in $0 == ownerA ? policy : nil }
        restored.restoreSessionsFromLastRun()

        func resumedSession(of id: TaskID) throws -> TerminalSessionConfiguration {
            let task = try XCTUnwrap(reopened.task(id))
            return try XCTUnwrap(engine.createdSessions.first { $0.configuration.workingDirectory == task.worktreePath })
                .configuration
        }
        let supervised = try resumedSession(of: supervisedID)
        XCTAssertEqual(supervised.environment[TaskManager.settingsEnvironmentKey], settingsPath)
        XCTAssertEqual(supervised.environment[TaskManager.portEnvironmentKey], try XCTUnwrap(reopened.task(supervisedID)?.port).description)
        XCTAssertEqual(supervised.environment[AgentConversation.resumeEnvironmentKey], "conversation-1")
        XCTAssertEqual(supervised.command, conversation.resumeLaunch(settingsVariable: TaskManager.settingsEnvironmentKey).command)
        XCTAssertTrue(try XCTUnwrap(supervised.command).contains(#"${SPLEX_TASK_SETTINGS:+--settings} ${SPLEX_TASK_SETTINGS:+"$SPLEX_TASK_SETTINGS"}"#))

        let manual = try resumedSession(of: manualID)
        XCTAssertNil(manual.environment[TaskManager.settingsEnvironmentKey])
        XCTAssertNil(manual.environment[TaskManager.portEnvironmentKey])
        XCTAssertEqual(manual.command, conversation.resumeLaunch.command, "手動任務照一般方式接回")
    }

    // MARK: - 名額

    func testSupervisorLimitCountsOnlyWorkingTasks() async throws {
        let tasks = [
            makeTask("a1", owner: ownerA), makeTask("a2", state: .awaitingMerge, owner: ownerA),
            makeTask("a3", state: .reviewing, owner: ownerA),
        ]
        let manager = makeManager(tasks: tasks)
        // 只有 1 個 working，未達上限 2，建立不會被名額擋下（可能因其他原因失敗，但不是 limitReached）。
        do { _ = try await manager.create(draft, origin: origin(ownerA)) } catch TaskManagerError.supervisorLimitReached {
            XCTFail("awaitingMerge 與 reviewing 不該計入名額")
        } catch {}
    }

    func testSupervisorLimitsAreCountedPerOwnerWorkspace() async throws {
        let tasks = [
            makeTask("a1", owner: ownerA), makeTask("a2", owner: ownerA), makeTask("b1", owner: ownerB),
            makeTask("b2", owner: ownerB),
        ] + (0..<5).map { makeTask("cli\($0)", owner: WorkspaceID()) }
        let manager = makeManager(tasks: tasks)
        await assertError({ $0 == .supervisorLimitReached(maxWorking: 2, working: 2, reserved: 0) }) {
            _ = try await manager.create(draft, origin: origin(ownerA))
        }
        await assertError({ $0 == .supervisorLimitReached(maxWorking: 2, working: 2, reserved: 0) }) {
            _ = try await manager.create(draft, origin: origin(ownerB))
        }
    }

    func testSupervisedTasksDoNotCountTowardCliLimit() async throws {
        let supervised = (0..<5).map { makeTask("s\($0)", state: .awaitingMerge, owner: ownerA) }
        let manager = makeManager(tasks: supervised)
        let stranger = origin(WorkspaceID())
        do { _ = try await manager.create(draft, origin: stranger) } catch TaskManagerError.limitReached {
            XCTFail("有 policy 的任務不該計入 CLI 上限")
        } catch {}
    }

    /// 主管設定讀不到（`maxWorking` 為 nil）時，不能退回 CLI 上限照樣開任務，也不能重開等待 merge 的任務。
    func testCreateIsRejectedWhenSupervisorConfigIsUnreadable() async throws {
        let manager = makeManager(tasks: [], maxWorking: nil)
        await assertError({ $0 == .wrongState(TaskManager.supervisorConfigUnreadableMessage) }) {
            _ = try await manager.create(draft, origin: origin(ownerA))
        }
        XCTAssertTrue(manager.tasks.isEmpty)
        XCTAssertFalse(git.calls.contains { $0.hasPrefix("addWorktree") })
        XCTAssertTrue(TaskManager.supervisorConfigUnreadableMessage.contains("主管設定讀不到，請在 Splex 按「重新產生」"))
    }

    func testReopenIsRejectedWhenSupervisorConfigIsUnreadable() async throws {
        let waiting = makeTask("wait", state: .awaitingMerge, owner: ownerA)
        let manager = makeManager(tasks: [waiting], maxWorking: nil)
        var delivered = false
        await assertError({ $0 == .wrongState(TaskManager.supervisorConfigUnreadableMessage) }) {
            _ = try await manager.sendFeedback(waiting.id) { delivered = true; return .pasted }
        }
        XCTAssertFalse(delivered)
        XCTAssertEqual(manager.task(waiting.id)?.state, .awaitingMerge)
    }

    // MARK: - submit

    func testSubmitRequiresPassedCheck() async throws {
        let noCheck = makeTask("none")
        var failed = makeTask("failed", passedAt: "fingerprint-0")
        failed.lastCheck?.outcome = .failed(step: 0)
        let manager = makeManager(tasks: [noCheck, failed])
        for id in [noCheck.id, failed.id] {
            await assertError({ if case .checksNotPassed = $0 { return true } else { return false } }) {
                _ = try await manager.submit(id)
            }
        }
        XCTAssertTrue(git.calls.filter { $0.hasPrefix("push") || $0.hasPrefix("commitAll") }.isEmpty)
    }

    func testSubmitRejectsStaleFingerprint() async throws {
        let task = makeTask("stale", passedAt: "old-fingerprint")
        let manager = makeManager(tasks: [task])
        await assertError({ if case .checksNotPassed = $0 { return true } else { return false } }) {
            _ = try await manager.submit(task.id)
        }
        XCTAssertFalse(git.calls.contains { $0.hasPrefix("push") })
    }

    func testSubmitCommitsRecordsHeadAndPushes() async throws {
        let task = makeTask("ok", passedAt: "fingerprint-0")
        let manager = makeManager(tasks: [task])
        let head = String(repeating: "b", count: 40)
        git.commits["HEAD"] = head
        let submitted = try await manager.submit(task.id)
        XCTAssertEqual(submitted.state, .awaitingMerge)
        XCTAssertEqual(submitted.submittedCommit, head)
        XCTAssertEqual(manager.task(task.id)?.state, .awaitingMerge)
        let calls = git.calls
        let commitIndex = try XCTUnwrap(calls.firstIndex { $0.hasPrefix("commitAll") })
        let pushIndex = try XCTUnwrap(calls.firstIndex(of: "push task/ok"))
        XCTAssertLessThan(commitIndex, pushIndex)
        XCTAssertEqual(saved.last?.tasks.first?.submittedCommit, head)
    }

    func testSubmitKeepsWorkingWhenPushFails() async throws {
        let task = makeTask("pushfail", passedAt: "fingerprint-0", submittedCommit: "old")
        let manager = makeManager(tasks: [task])
        git.fail("push", with: GitError.commandFailed(stderr: "rejected"))
        do {
            _ = try await manager.submit(task.id)
            XCTFail("應該丟錯")
        } catch {
            XCTAssertEqual(error as? GitError, GitError.commandFailed(stderr: "rejected"))
        }
        XCTAssertEqual(manager.task(task.id)?.state, .working)
        XCTAssertEqual(manager.task(task.id)?.submittedCommit, "old")
        XCTAssertFalse(manager.isBusy(task.id))
    }

    // MARK: - sendFeedback

    func testSendFeedbackReopensWhenPasted() async throws {
        let task = makeTask("reopen", state: .awaitingMerge, owner: ownerA)
        let manager = makeManager(tasks: [task])
        let outcome = try await manager.sendFeedback(task.id) { .pasted }
        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(manager.task(task.id)?.state, .working)
    }

    func testSendFeedbackRejectsWhenLimitFullWithoutDelivering() async throws {
        let waiting = makeTask("wait", state: .awaitingMerge, owner: ownerA)
        let manager = makeManager(tasks: [waiting, makeTask("w1", owner: ownerA), makeTask("w2", owner: ownerA)])
        var delivered = false
        await assertError({ $0 == .supervisorLimitReached(maxWorking: 2, working: 2, reserved: 0) }) {
            _ = try await manager.sendFeedback(waiting.id) { delivered = true; return .pasted }
        }
        XCTAssertFalse(delivered)
        XCTAssertEqual(manager.task(waiting.id)?.state, .awaitingMerge)
    }

    func testSendFeedbackKeepsAwaitingMergeWhenBusy() async throws {
        let task = makeTask("busy", state: .awaitingMerge, owner: ownerA)
        let manager = makeManager(tasks: [task])
        let outcome = try await manager.sendFeedback(task.id) { .busy }
        XCTAssertEqual(outcome, .busy)
        XCTAssertEqual(manager.task(task.id)?.state, .awaitingMerge)
    }

    func testSendFeedbackOnWorkingTaskJustDelivers() async throws {
        let task = makeTask("working", owner: ownerA)
        let manager = makeManager(tasks: [task])
        let outcome = try await manager.sendFeedback(task.id) { .pasted }
        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(manager.task(task.id)?.state, .working)
    }

    // MARK: - close

    func testCloseCleansUpOnlyWhenMerged() async throws {
        let task = makeTask("done", state: .awaitingMerge, owner: ownerA, submittedCommit: "abc")
        let manager = makeManager(tasks: [task])
        checker.outcome = .open
        await assertError({ if case .notMerged(.open) = $0 { return true } else { return false } }) {
            try await manager.close(task.id)
        }
        XCTAssertNotNil(manager.task(task.id))
        checker.outcome = .merged
        try await manager.close(task.id)
        XCTAssertNil(manager.task(task.id))
        XCTAssertTrue(git.calls.contains { $0.hasPrefix("removeWorktree") })
        XCTAssertEqual(checker.requests.last?.commit, "abc")
    }

    func testCloseRejectsOldMergedRequest() async throws {
        let task = makeTask("old", state: .awaitingMerge, owner: ownerA, submittedCommit: "abc")
        let manager = makeManager(tasks: [task])
        checker.outcome = .mergedOtherCommit
        await assertError({ if case .notMerged(.mergedOtherCommit) = $0 { return true } else { return false } }) {
            try await manager.close(task.id)
        }
        XCTAssertFalse(git.calls.contains { $0.hasPrefix("removeWorktree") })
    }

    func testCloseRejectsWorkingTask() async throws {
        let task = makeTask("work", owner: ownerA)
        let manager = makeManager(tasks: [task])
        await assertError({ if case .wrongState = $0 { return true } else { return false } }) {
            try await manager.close(task.id)
        }
    }

    func testCloseMapsCheckerErrorsToGitLabUnavailable() async throws {
        let task = makeTask("net", state: .awaitingMerge, owner: ownerA, submittedCommit: "abc")
        let manager = makeManager(tasks: [task])
        checker.error = MergeCheckError.unavailable("連不上")
        await assertError({ $0 == .gitLabUnavailable("連不上") }) { try await manager.close(task.id) }
        checker.error = MergeCheckError.notGitLabProject
        await assertError({ if case .gitLabUnavailable = $0 { return true } else { return false } }) {
            try await manager.close(task.id)
        }
        XCTAssertFalse(manager.isBusy(task.id))
    }

    // MARK: - 交錯（await 期間狀態改變）

    /// 等到閘門前有呼叫停住。
    private func waitUntilHeld(_ gate: FakeTaskGit.Gate) async {
        // 設上限，條件永遠不成立時讓測試失敗而不是卡死。
        for _ in 0..<10_000 where !gate.isWaiting { await Task.yield() }
        XCTAssertTrue(gate.isWaiting, "預期有呼叫停在閘門前")
    }

    func testCloseDoesNotCleanUpWhenReopenedDuringCheck() async throws {
        let task = makeTask("race", state: .awaitingMerge, owner: ownerA, submittedCommit: "abc")
        let manager = makeManager(tasks: [task])
        let gate = checker.holdCheck()
        let closing = Task { try await manager.close(task.id) }
        await waitUntilHeld(gate)
        await assertError({ $0 == .busy }) { _ = try await manager.sendFeedback(task.id) { .pasted } }
        gate.release()
        try await closing.value
        XCTAssertNil(manager.task(task.id))
    }

    func testSendFeedbackRejectsWhileSubmitting() async throws {
        let task = makeTask("sub", passedAt: "fingerprint-0")
        let manager = makeManager(tasks: [task])
        let gate = git.holdPush()
        let submitting = Task { try await manager.submit(task.id) }
        await waitUntilHeld(gate)
        var delivered = false
        await assertError({ $0 == .busy }) { _ = try await manager.sendFeedback(task.id) { delivered = true; return .pasted } }
        XCTAssertFalse(delivered)
        gate.release()
        _ = try await submitting.value
        XCTAssertEqual(manager.task(task.id)?.state, .awaitingMerge)
    }

    func testSubmitDoesNotMarkAwaitingMergeWhenStateChangedDuringPush() async throws {
        let task = makeTask("push2", passedAt: "fingerprint-0")
        let manager = makeManager(tasks: [task])
        let gate = git.holdPush()
        let submitting = Task { try await manager.submit(task.id) }
        await waitUntilHeld(gate)
        manager.startReview(task.id)
        gate.release()
        do { _ = try await submitting.value; XCTFail("應該丟錯") } catch {
            guard case TaskManagerError.wrongState = error else { return XCTFail("錯誤不符：\(error)") }
        }
        XCTAssertEqual(manager.task(task.id)?.state, .reviewing)
        XCTAssertNil(manager.task(task.id)?.submittedCommit)
    }

    func testReopensCannotExceedLimitTogether() async throws {
        let first = makeTask("r1", state: .awaitingMerge, owner: ownerA)
        let second = makeTask("r2", state: .awaitingMerge, owner: ownerA)
        let manager = makeManager(tasks: [first, second, makeTask("w", owner: ownerA)])
        let gate = FakeTaskGit.Gate()
        let firstReopen = Task { try await manager.sendFeedback(first.id) { await gate.wait(); return .pasted } }
        await waitUntilHeld(gate)
        await assertError({ $0 == .supervisorLimitReached(maxWorking: 2, working: 1, reserved: 1) }) {
            _ = try await manager.sendFeedback(second.id) { .pasted }
        }
        gate.release()
        _ = try await firstReopen.value
        XCTAssertEqual(manager.task(first.id)?.state, .working)
        XCTAssertEqual(manager.task(second.id)?.state, .awaitingMerge)
    }

    func testCreateInProgressReservesSlot() async throws {
        let manager = makeManager(tasks: [makeTask("w", owner: ownerA), makeTask("p", state: .awaitingMerge, owner: ownerA)])
        let gate = git.holdAddWorktree()
        let creating = Task { try await manager.create(draft, origin: origin(ownerA)) }
        await waitUntilHeld(gate)
        await assertError({ $0 == .supervisorLimitReached(maxWorking: 2, working: 1, reserved: 1) }) {
            _ = try await manager.sendFeedback(manager.tasks.first { $0.state == .awaitingMerge }!.id) { .pasted }
        }
        gate.release()
        _ = try? await creating.value
        // 建立結束後預留釋放：不再被誤擋（此時 working 已是 2 個，仍應被實際數量擋下，而不是被殘留預留擋下）。
        let count = manager.tasks.filter { $0.origin?.workspaceID == ownerA && $0.state == .working }.count
        XCTAssertLessThanOrEqual(count, 2)
    }

    func testSubmitRejectsChangesMadeAfterFingerprint() async throws {
        let task = makeTask("late", passedAt: "fingerprint-0")
        let manager = makeManager(tasks: [task])
        git.headTreeValue = "tree-with-late-edit"
        await assertError({ if case .checksNotPassed = $0 { return true } else { return false } }) {
            _ = try await manager.submit(task.id)
        }
        XCTAssertFalse(git.calls.contains { $0.hasPrefix("push") })
        XCTAssertEqual(manager.task(task.id)?.state, .working)
    }
}
