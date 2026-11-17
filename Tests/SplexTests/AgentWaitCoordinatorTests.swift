import XCTest
@testable import Splex

/// `splex task wait`／`splex tab wait` 的等待登記：何時回應、回應什麼，以及每筆等待只回應一次（spec 6.5）。
@MainActor
final class AgentWaitCoordinatorTests: XCTestCase {
    private final class FakeActivity: ActivityHolding {
        var begins = 0
        var ends = 0
        var isHeld: Bool { begins > ends }
        func begin() { begins += 1 }
        func end() { ends += 1 }
    }

    /// 觀察結果 Task：完成幾次、拿到什麼。
    private final class Outcome {
        var results: [WaitOutcome<ControlTaskSummary>] = []
    }

    private struct ScheduledDeadline {
        let date: Date
        let fire: @MainActor () -> Void
    }

    private let start = Date(timeIntervalSince1970: 1_792_000_000)
    private lazy var clock = start
    private var tasks: [TaskID: TaskModel] = [:]
    private var stopped: Set<TaskID> = []
    private var evaluated: [TaskID] = []
    private var deadlines: [ScheduledDeadline] = []
    private let activity = FakeActivity()

    private func addTask(stopped isStopped: Bool = false) -> TaskModel {
        let task = TaskModel(
            id: TaskID(), name: "Fix", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix", worktreePath: "/w.worktrees/fix",
            workspaceID: WorkspaceID(), state: .working, createdAt: start)
        tasks[task.id] = task
        if isStopped { stopped.insert(task.id) }
        return task
    }

    private typealias TaskWaits = AgentWaitCoordinator<TaskID, ControlTaskSummary>

    private func makeCoordinator() -> TaskWaits {
        TaskWaits(
            poll: { id in
                guard let task = self.tasks[id] else { return nil }
                self.evaluated.append(id)
                let hasStopped = self.stopped.contains(id)
                let summary = ControlTaskSummary(
                    id: task.id.description, name: task.name, agentType: task.agentType, branch: task.branch, worktreePath: task.worktreePath,
                    state: "working", agent: hasStopped ? "idle" : "running", reason: nil, openedBy: nil, createdAt: task.createdAt)
                return (summary, hasStopped)
            },
            now: { self.clock },
            scheduleDeadline: { date, fire in self.deadlines.append(ScheduledDeadline(date: date, fire: fire)) },
            activity: activity)
    }

    private func observe(_ task: Task<WaitOutcome<ControlTaskSummary>, Never>) -> Outcome {
        let outcome = Outcome()
        Task { outcome.results.append(await task.value) }
        return outcome
    }

    /// 讓已 resume 的 continuation 與觀察用的 Task 有機會跑完。
    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    func testCompletesImmediatelyWhenAllStopped() async {
        let task = addTask(stopped: true)
        let (_, result) = makeCoordinator().register(ids: [task.id, task.id], timeout: 60)

        let value = await result.value
        XCTAssertFalse(value.timedOut)
        XCTAssertEqual(value.summaries.map(\.id), [task.id.description], "重複的 ID 只列一次")
        XCTAssertEqual(value.summaries.first?.agent, "idle")
        XCTAssertEqual(value.gone, [])
        XCTAssertTrue(deadlines.isEmpty, "立刻完成就不排計時器")
        XCTAssertEqual(activity.begins, 0)
    }

    func testZeroTimeoutChecksOnce() async {
        let task = addTask()
        let (_, result) = makeCoordinator().register(ids: [task.id], timeout: 0)

        let value = await result.value
        XCTAssertTrue(value.timedOut)
        XCTAssertEqual(value.summaries.first?.agent, "running")
        XCTAssertEqual(evaluated, [task.id])
        XCTAssertTrue(deadlines.isEmpty)
        XCTAssertEqual(activity.begins, 0)
    }

    func testRunningTaskDoesNotComplete() async {
        let task = addTask()
        let coordinator = makeCoordinator()
        let first = observe(coordinator.register(ids: [task.id], timeout: 60).1)
        let second = observe(coordinator.register(ids: [task.id], timeout: 60).1)
        evaluated = []

        coordinator.check(now: clock)
        XCTAssertEqual(evaluated, [task.id], "兩筆等待同一個 ID，一輪只評估一次")
        clock = clock.addingTimeInterval(2)
        coordinator.check(now: clock)
        await settle()

        XCTAssertTrue(first.results.isEmpty)
        XCTAssertTrue(second.results.isEmpty)
        XCTAssertTrue(activity.isHeld)
    }

    func testCompletesOnCheckAfterStop() async {
        let task = addTask()
        let coordinator = makeCoordinator()
        let (_, result) = coordinator.register(ids: [task.id], timeout: 60)
        coordinator.check(now: clock)

        stopped.insert(task.id)
        clock = clock.addingTimeInterval(2)
        coordinator.check(now: clock)

        let value = await result.value
        XCTAssertFalse(value.timedOut)
        XCTAssertEqual(value.summaries.first?.agent, "idle")
        XCTAssertFalse(activity.isHeld)
    }

    func testTimesOutAtDeadline() async {
        let task = addTask()
        let coordinator = makeCoordinator()
        let (_, result) = coordinator.register(ids: [task.id], timeout: 60)
        XCTAssertEqual(deadlines.map(\.date), [start.addingTimeInterval(60)])

        clock = clock.addingTimeInterval(60)
        deadlines[0].fire()

        let value = await result.value
        XCTAssertTrue(value.timedOut)
        XCTAssertEqual(value.summaries.first?.agent, "running", "逾時仍回報每個任務當下的狀態")
        XCTAssertFalse(activity.isHeld)
    }

    func testCheckAfterDeadlineTimesOutWhenTimerIsLate() async {
        let task = addTask()
        let coordinator = makeCoordinator()
        let (_, result) = coordinator.register(ids: [task.id], timeout: 60)

        coordinator.check(now: start.addingTimeInterval(61))

        let value = await result.value
        XCTAssertTrue(value.timedOut)
    }

    func testMissingIDsAreGone() async {
        let task = addTask()
        let missing = TaskID()
        let coordinator = makeCoordinator()
        let outcome = observe(coordinator.register(ids: [missing, task.id], timeout: 60).1)
        coordinator.check(now: clock)
        await settle()
        XCTAssertTrue(outcome.results.isEmpty, "還有任務在跑就不回應")

        tasks[task.id] = nil
        coordinator.check(now: clock)
        await settle()

        XCTAssertEqual(outcome.results.count, 1)
        XCTAssertEqual(outcome.results.first?.summaries.count, 0)
        XCTAssertEqual(outcome.results.first?.gone, [missing.description, task.id.description], "等待期間被移除的任務也列入 gone")
        XCTAssertEqual(outcome.results.first?.timedOut, false)
    }

    func testAllMissingIsOkAndGone() async {
        let first = TaskID()
        let second = TaskID()
        let (_, result) = makeCoordinator().register(ids: [first, second], timeout: 60)

        let value = await result.value
        XCTAssertEqual(value.summaries.count, 0)
        XCTAssertEqual(value.gone, [first.description, second.description])
        XCTAssertFalse(value.timedOut)
        XCTAssertTrue(deadlines.isEmpty)
    }

    func testCancelAndTimeoutRespondOnce() async {
        let task = addTask()
        let coordinator = makeCoordinator()
        let (waiterID, result) = coordinator.register(ids: [task.id], timeout: 60)
        let outcome = observe(result)

        coordinator.cancel(waiterID)
        evaluated = []
        deadlines[0].fire()
        stopped.insert(task.id)
        coordinator.check(now: clock)
        coordinator.cancel(waiterID)
        await settle()

        XCTAssertEqual(outcome.results.count, 1)
        XCTAssertEqual(outcome.results.first?.timedOut, true, "取消回固定的 timedOut")
        XCTAssertEqual(outcome.results.first?.summaries.first?.agent, "running", "取消當下的狀態")
        XCTAssertEqual(evaluated, [], "取消之後逾時與 check 都不再碰這筆等待")
        XCTAssertEqual(activity.begins, 1)
        XCTAssertEqual(activity.ends, 1)
    }

    func testHoldsActivityOnlyWhileWaiting() async {
        let running = addTask()
        let other = addTask()
        let done = addTask(stopped: true)
        let coordinator = makeCoordinator()

        _ = coordinator.register(ids: [done.id], timeout: 60)
        XCTAssertEqual(activity.begins, 0, "立刻完成的等待不持有 activity")

        let (firstID, _) = coordinator.register(ids: [running.id], timeout: 60)
        _ = coordinator.register(ids: [other.id], timeout: 60)
        XCTAssertEqual(activity.begins, 1)
        XCTAssertEqual(activity.ends, 0)

        coordinator.cancel(firstID)
        XCTAssertTrue(activity.isHeld, "還有一筆在等")

        stopped.insert(other.id)
        coordinator.check(now: clock)
        XCTAssertEqual(activity.begins, 1)
        XCTAssertEqual(activity.ends, 1)
    }

    func testWorksWithTabAgentKeys() async {
        let stoppedTab = TabAgentID()
        let missing = TabAgentID()
        let coordinator = AgentWaitCoordinator<TabAgentID, String>(
            poll: { $0 == stoppedTab ? ("A", true) : nil },
            scheduleDeadline: { date, fire in self.deadlines.append(ScheduledDeadline(date: date, fire: fire)) },
            activity: activity)

        let (_, mixed) = coordinator.register(ids: [stoppedTab, missing], timeout: 60)
        let mixedValue = await mixed.value
        XCTAssertEqual(mixedValue.summaries, ["A"])
        XCTAssertEqual(mixedValue.gone, [missing.description])
        XCTAssertFalse(mixedValue.timedOut)

        let (_, allMissing) = coordinator.register(ids: [missing], timeout: 60)
        let missingValue = await allMissing.value
        XCTAssertEqual(missingValue.summaries, [])
        XCTAssertEqual(missingValue.gone, [missing.description])
        XCTAssertFalse(missingValue.timedOut)
        XCTAssertTrue(deadlines.isEmpty)
    }
}
