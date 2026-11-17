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
            options: .userInitiatedAllowingIdleSystemSleep, reason: "等待 splex wait")
    }

    func end() {
        guard holders > 0 else { return }
        holders -= 1
        guard holders == 0, let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}

/// 一筆等待的結果：每個還在的對象一份摘要、已不在的 ID，以及是否逾時（或被取消）。
struct WaitOutcome<Summary: Sendable>: Sendable {
    var summaries: [Summary]
    var gone: [String]
    var timedOut: Bool
}

/// 逾時排程放在非泛型型別上：泛型型別的 static 成員呼叫時得寫型別參數。
enum WaitDeadline {
    /// 正式版的逾時排程：`RunLoop.main` 的 `.common` 模式，`runModal` 期間也會觸發。
    nonisolated static func scheduleOnMainRunLoop(_ deadline: Date, _ fire: @escaping @MainActor () -> Void) {
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { fire() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// `splex task wait`、`splex tab wait` 的等待登記（spec 6.1、6.5）；任務與 Tab agent 各用一個實例。
///
/// 每筆等待在全部對象停下來（或已不在）、逾時、或連線斷掉被取消時回應。
/// 四條完成路徑（登記當下、`check`、逾時、取消）都先從 `waiters` 移除，只有取到值的那條路徑會回應，
/// 所以同一筆等待不會被回應兩次。
@MainActor
final class AgentWaitCoordinator<Key: Hashable & Sendable & CustomStringConvertible, Summary: Sendable> {
    typealias WaiterID = UUID
    typealias Outcome = WaitOutcome<Summary>

    private struct Waiter {
        let ids: [Key]
        let deadline: Date
        let slot: ResultSlot
    }

    /// 結果 Task 開始執行前就可能已經有結果，所以先放在這裡，等 continuation 來再交出去。
    @MainActor
    private final class ResultSlot {
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var result: Outcome?

        func attach(_ continuation: CheckedContinuation<Outcome, Never>) {
            if let result {
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
            }
        }

        func deliver(_ result: Outcome) {
            guard self.result == nil else { return }
            self.result = result
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    private let poll: (Key) -> (summary: Summary, hasStopped: Bool)?
    private let now: () -> Date
    private let scheduleDeadline: (Date, @escaping @MainActor () -> Void) -> Void
    private let activity: ActivityHolding
    private var waiters: [WaiterID: Waiter] = [:]

    /// `poll` 回 nil 表示對象已不在，結果列入 `gone`（字串用 `Key.description`）。
    init(
        poll: @escaping (Key) -> (summary: Summary, hasStopped: Bool)?,
        now: @escaping () -> Date = Date.init,
        scheduleDeadline: @escaping (Date, @escaping @MainActor () -> Void) -> Void,
        activity: ActivityHolding
    ) {
        self.poll = poll
        self.now = now
        self.scheduleDeadline = scheduleDeadline
        self.activity = activity
    }

    /// 先判斷一次：全部停下來或 `timeout` 不大於 0 就立刻完成，否則登記並排逾時。
    func register(ids: [Key], timeout: TimeInterval) -> (WaiterID, Task<Outcome, Never>) {
        let waiterID = WaiterID()
        let slot = ResultSlot()
        let result = Task { await withCheckedContinuation { slot.attach($0) } }
        let uniqueIDs = ids.reduce(into: [Key]()) { unique, id in
            if !unique.contains(id) { unique.append(id) }
        }

        let snapshot = makeSnapshot(of: uniqueIDs, polled: pollEach(uniqueIDs))
        if snapshot.allStopped || timeout <= 0 {
            slot.deliver(snapshot.outcome(timedOut: !snapshot.allStopped))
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
        let polled = pollEach(Array(allIDs))
        for (waiterID, waiter) in waiters {
            let snapshot = makeSnapshot(of: waiter.ids, polled: polled)
            if snapshot.allStopped {
                complete(waiterID, with: snapshot.outcome(timedOut: false))
            } else if current >= waiter.deadline {
                // 計時器被延後時（例如 App Nap），由刷新補上逾時。
                complete(waiterID, with: snapshot.outcome(timedOut: true))
            }
        }
    }

    /// 對方已斷線：以當下狀態、`timedOut` 為 true 結束這筆等待（server 不會寫出這個結果）。
    func cancel(_ id: WaiterID) {
        guard let waiter = waiters[id] else { return }
        let snapshot = makeSnapshot(of: waiter.ids, polled: pollEach(waiter.ids))
        complete(id, with: snapshot.outcome(timedOut: true))
    }

    private func expire(_ id: WaiterID) {
        guard let waiter = waiters[id] else { return }
        let snapshot = makeSnapshot(of: waiter.ids, polled: pollEach(waiter.ids))
        complete(id, with: snapshot.outcome(timedOut: !snapshot.allStopped))
    }

    private func complete(_ id: WaiterID, with outcome: Outcome) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        if waiters.isEmpty { activity.end() }
        waiter.slot.deliver(outcome)
    }

    private struct Snapshot {
        var summaries: [Summary] = []
        var gone: [String] = []
        var allStopped = true

        func outcome(timedOut: Bool) -> WaitOutcome<Summary> {
            WaitOutcome(summaries: summaries, gone: gone, timedOut: timedOut)
        }
    }

    /// 不在的 ID 不會出現在結果中，之後列入 `gone`。
    private func pollEach(_ ids: [Key]) -> [Key: (summary: Summary, hasStopped: Bool)] {
        var polled: [Key: (summary: Summary, hasStopped: Bool)] = [:]
        for id in ids {
            guard let entry = poll(id) else { continue }
            polled[id] = entry
        }
        return polled
    }

    private func makeSnapshot(of ids: [Key], polled: [Key: (summary: Summary, hasStopped: Bool)]) -> Snapshot {
        var snapshot = Snapshot()
        for id in ids {
            guard let entry = polled[id] else {
                snapshot.gone.append(id.description)
                continue
            }
            snapshot.summaries.append(entry.summary)
            if !entry.hasStopped { snapshot.allStopped = false }
        }
        return snapshot
    }
}
