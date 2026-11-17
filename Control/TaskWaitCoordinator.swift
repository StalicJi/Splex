import Foundation

/// 有等待中的請求時持有，避免 Splex 被遮住時 App Nap 延後計時器。
@MainActor
protocol ActivityHolding {
    func begin()
    func end()
}

/// 以 `ProcessInfo.beginActivity` 實作；可被多個呼叫端共用，最後一個 `end()` 才真的釋放。
@MainActor
final class ProcessActivityHolder: ActivityHolding {
    private var holders = 0
    private var token: NSObjectProtocol?

    func begin() {
        holders += 1
        guard token == nil else { return }
        token = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "等待 splex task wait")
    }

    func end() {
        guard holders > 0 else { return }
        holders -= 1
        guard holders == 0, let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}

/// `splex task wait` 的等待登記（spec 6.5）。
///
/// 每筆等待在全部任務停下來（或已不在清單）、逾時、或連線斷掉被取消時回應。
/// 四條完成路徑（登記當下、`check`、逾時、取消）都先從 `waiters` 移除，只有取到值的那條路徑會回應，
/// 所以同一筆等待不會被回應兩次。
@MainActor
final class TaskWaitCoordinator {
    typealias WaiterID = UUID

    private struct Waiter {
        let ids: [TaskID]
        let deadline: Date
        let slot: ResultSlot
    }

    /// 結果 Task 開始執行前就可能已經有結果，所以先放在這裡，等 continuation 來再交出去。
    @MainActor
    private final class ResultSlot {
        private var continuation: CheckedContinuation<ControlWaitResult, Never>?
        private var result: ControlWaitResult?

        func attach(_ continuation: CheckedContinuation<ControlWaitResult, Never>) {
            if let result {
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
            }
        }

        func deliver(_ result: ControlWaitResult) {
            guard self.result == nil else { return }
            self.result = result
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    private let tasks: (TaskID) -> TaskModel?
    private let evaluate: (TaskModel) -> AgentStopState.Evaluation
    private let summarize: (TaskModel) -> ControlTaskSummary
    private let now: () -> Date
    private let scheduleDeadline: (Date, @escaping @MainActor () -> Void) -> Void
    private let activity: ActivityHolding
    private var waiters: [WaiterID: Waiter] = [:]

    init(
        tasks: @escaping (TaskID) -> TaskModel?,
        evaluate: @escaping (TaskModel) -> AgentStopState.Evaluation,
        summarize: @escaping (TaskModel) -> ControlTaskSummary,
        now: @escaping () -> Date = Date.init,
        scheduleDeadline: @escaping (Date, @escaping @MainActor () -> Void) -> Void,
        activity: ActivityHolding
    ) {
        self.tasks = tasks
        self.evaluate = evaluate
        self.summarize = summarize
        self.now = now
        self.scheduleDeadline = scheduleDeadline
        self.activity = activity
    }

    /// 正式版的逾時排程：`RunLoop.main` 的 `.common` 模式，`runModal` 期間也會觸發。
    nonisolated static func scheduleOnMainRunLoop(_ deadline: Date, _ fire: @escaping @MainActor () -> Void) {
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { fire() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// 先判斷一次：全部停下來或 `timeout` 不大於 0 就立刻完成，否則登記並排逾時。
    func register(ids: [TaskID], timeout: TimeInterval) -> (WaiterID, Task<ControlWaitResult, Never>) {
        let waiterID = WaiterID()
        let slot = ResultSlot()
        let result = Task { await withCheckedContinuation { slot.attach($0) } }
        let uniqueIDs = ids.reduce(into: [TaskID]()) { unique, id in
            if !unique.contains(id) { unique.append(id) }
        }

        let snapshot = makeSnapshot(of: uniqueIDs, evaluations: evaluateEach(uniqueIDs))
        if snapshot.allStopped || timeout <= 0 {
            slot.deliver(snapshot.result(timedOut: !snapshot.allStopped))
            return (waiterID, result)
        }

        let deadline = now().addingTimeInterval(timeout)
        waiters[waiterID] = Waiter(ids: uniqueIDs, deadline: deadline, slot: slot)
        if waiters.count == 1 { activity.begin() }
        scheduleDeadline(deadline) { [weak self] in self?.expire(waiterID) }
        return (waiterID, result)
    }

    /// 每輪狀態刷新後呼叫：所有等待中的 ID 去重後各評估一次，再分發給各筆等待。
    func check(now current: Date) {
        guard !waiters.isEmpty else { return }
        let allIDs = Set(waiters.values.flatMap(\.ids))
        let evaluations = evaluateEach(Array(allIDs))
        for (waiterID, waiter) in waiters {
            let snapshot = makeSnapshot(of: waiter.ids, evaluations: evaluations)
            if snapshot.allStopped {
                complete(waiterID, with: snapshot.result(timedOut: false))
            } else if current >= waiter.deadline {
                // 計時器被延後時（例如 App Nap），由刷新補上逾時。
                complete(waiterID, with: snapshot.result(timedOut: true))
            }
        }
    }

    /// 對方已斷線：以當下狀態、`timedOut` 為 true 結束這筆等待（server 不會寫出這個結果）。
    func cancel(_ id: WaiterID) {
        guard let waiter = waiters[id] else { return }
        let snapshot = makeSnapshot(of: waiter.ids, evaluations: evaluateEach(waiter.ids))
        complete(id, with: snapshot.result(timedOut: true))
    }

    private func expire(_ id: WaiterID) {
        guard let waiter = waiters[id] else { return }
        let snapshot = makeSnapshot(of: waiter.ids, evaluations: evaluateEach(waiter.ids))
        complete(id, with: snapshot.result(timedOut: !snapshot.allStopped))
    }

    private func complete(_ id: WaiterID, with result: ControlWaitResult) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        if waiters.isEmpty { activity.end() }
        waiter.slot.deliver(result)
    }

    private struct Snapshot {
        var tasks: [ControlTaskSummary] = []
        var gone: [String] = []
        var allStopped = true

        func result(timedOut: Bool) -> ControlWaitResult {
            ControlWaitResult(tasks: tasks, gone: gone, timedOut: timedOut)
        }
    }

    private struct Evaluated {
        let task: TaskModel
        let evaluation: AgentStopState.Evaluation
    }

    /// 不在清單裡的 ID 不會出現在結果中，之後列入 `gone`。
    private func evaluateEach(_ ids: [TaskID]) -> [TaskID: Evaluated] {
        var evaluations: [TaskID: Evaluated] = [:]
        for id in ids {
            guard let task = tasks(id) else { continue }
            evaluations[id] = Evaluated(task: task, evaluation: evaluate(task))
        }
        return evaluations
    }

    private func makeSnapshot(of ids: [TaskID], evaluations: [TaskID: Evaluated]) -> Snapshot {
        var snapshot = Snapshot()
        for id in ids {
            guard let evaluated = evaluations[id] else {
                snapshot.gone.append(id.description)
                continue
            }
            var summary = summarize(evaluated.task)
            // 以這一輪的評估為準，同一輪不必為了摘要再評估一次。
            summary.agent = evaluated.evaluation.agent
            summary.reason = evaluated.evaluation.reason
            snapshot.tasks.append(summary)
            if !evaluated.evaluation.hasStopped { snapshot.allStopped = false }
        }
        return snapshot
    }
}
