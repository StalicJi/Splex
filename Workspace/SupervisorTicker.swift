import Foundation

/// 主管窗格目前的狀態：判斷能不能敲門只需要這兩項。
struct SupervisorPaneState: Equatable {
    var agent: AgentPaneStatus
    var hasUnsentInput: Bool
}

/// 每隔 `pollMinutes` 對閒置的主管 claude 貼上「執行一輪」並送出；
/// 使用者有未送出的草稿、或正在看那個窗格時不打擾（下一個 30 秒再試）。
@MainActor
final class SupervisorTicker {
    typealias Sleep = @Sendable (Duration) async throws -> Void
    typealias Deliver = @MainActor (String, WorkspaceID) async -> ReviewFeedbackDelivery.Outcome

    /// 第一次敲門等到 ticker 啟動後這麼久，讓 claude 先載入完。
    static let firstKnockDelay: TimeInterval = 30

    private let supervisors: SupervisorManager
    private let paneState: @MainActor (WorkspaceID) -> SupervisorPaneState
    private let deliver: Deliver
    private let isUserWatching: @MainActor (WorkspaceID) -> Bool
    private let interval: Duration
    private let sleep: Sleep
    private let now: () -> Date
    private var startedAt: Date
    private var lastKnockAt: [WorkspaceID: Date] = [:]
    private var lastSkips: [WorkspaceID: KnockSkipReason] = [:]
    /// 正在貼上的主管；貼上期間 tick 與手動執行可能同時進來，不能對同一窗格敲兩次。
    private var inFlight: Set<WorkspaceID> = []
    private var loop: Task<Void, Never>?

    /// 排程狀態有變（敲過門或跳過原因變了）時通知，UI 據此更新。
    var onChange: (() -> Void)?

    init(
        supervisors: SupervisorManager,
        paneState: @escaping @MainActor (WorkspaceID) -> SupervisorPaneState,
        deliver: @escaping Deliver,
        isUserWatching: @escaping @MainActor (WorkspaceID) -> Bool,
        interval: Duration = .seconds(30),
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.supervisors = supervisors
        self.paneState = paneState
        self.deliver = deliver
        self.isUserWatching = isUserWatching
        self.interval = interval
        self.sleep = sleep
        self.now = now
        startedAt = now()
    }

    func start() {
        guard loop == nil else { return }
        startedAt = now()
        let sleep = sleep
        let interval = interval
        loop = Task { [weak self] in
            do {
                while self != nil {
                    try await sleep(interval)
                    await self?.tick()
                }
            } catch {
                // 只會是取消，結束迴圈即可。
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// 檢查每個主管，該敲門的就敲。
    func tick() async {
        for workspaceID in supervisors.supervisorWorkspaceIDs {
            _ = await evaluate(workspaceID, isManual: false)
        }
        onChange?()
    }

    /// 手動立即執行一輪；暫停中的主管照樣擋下（先恢復再執行）。
    @discardableResult
    func runNow(_ workspaceID: WorkspaceID) async -> KnockDecision {
        let decision = await evaluate(workspaceID, isManual: true)
        onChange?()
        return decision
    }

    /// 下次預定敲門的時間；不是主管 Workspace、或主管設定讀不到時為 nil。
    func nextRunAt(_ workspaceID: WorkspaceID) -> Date? {
        guard let config = supervisors.supervisor(forWorkspace: workspaceID)?.config else { return nil }
        guard let last = lastKnockAt[workspaceID] else { return startedAt.addingTimeInterval(Self.firstKnockDelay) }
        return last.addingTimeInterval(TimeInterval(config.pollMinutes * 60))
    }

    /// 最近一次沒敲門的原因；上次有敲門或還沒判斷過為 nil。
    func lastSkip(_ workspaceID: WorkspaceID) -> KnockSkipReason? {
        lastSkips[workspaceID]
    }

    private func evaluate(_ workspaceID: WorkspaceID, isManual: Bool) async -> KnockDecision {
        guard let supervisor = supervisors.supervisor(forWorkspace: workspaceID) else { return .skip(.notRunning) }
        let state = paneState(workspaceID)
        // 設定讀不到時主管這輪也讀不到 supervisor.json，和資料夾不見一樣不敲門，等使用者「重新產生」。
        let folderUsable = supervisor.config != nil
            && SupervisorFolder(url: URL(fileURLWithPath: supervisor.binding.directory)).isPresent
        let input = KnockInput(
            isPaused: supervisor.binding.isPaused, folderExists: folderUsable,
            agent: state.agent, hasUnsentInput: state.hasUnsentInput,
            isUserWatching: isUserWatching(workspaceID), isDue: nextRunAt(workspaceID).map { $0 <= now() } ?? false,
            isManual: isManual)
        let decision = SupervisorKnock.decide(input)
        guard decision == .knock else {
            lastSkips[workspaceID] = decision.skipReason
            return decision
        }
        guard inFlight.insert(workspaceID).inserted else {
            lastSkips[workspaceID] = .busy
            return .skip(.busy)
        }
        defer { inFlight.remove(workspaceID) }
        let outcome = await deliver(SupervisorKnock.message(at: now()), workspaceID)
        if outcome == .pasted {
            lastKnockAt[workspaceID] = now()
            lastSkips[workspaceID] = nil
            return .knock
        }
        // 判斷到貼上之間狀態變了（例如剛好開始忙），記成對應原因，下一輪再試。
        // 窗格有未送出的輸入時貼上也回 busy（手動執行不先看草稿），要照實記成草稿，主管列才不會說成主管在忙。
        let skip = outcome == .busy && paneState(workspaceID).hasUnsentInput ? .unsentInput : Self.skipReason(of: outcome)
        lastSkips[workspaceID] = skip
        return .skip(skip)
    }

    private static func skipReason(of outcome: ReviewFeedbackDelivery.Outcome) -> KnockSkipReason {
        switch outcome {
        case .pasted, .noAgent: .notRunning
        case .busy: .busy
        case .waiting: .waiting
        case .statusUnknown: .unknown
        }
    }
}

private extension KnockDecision {
    var skipReason: KnockSkipReason? {
        if case .skip(let reason) = self { return reason }
        return nil
    }
}
