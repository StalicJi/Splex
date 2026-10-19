import Foundation

/// 定時讀取 Agent Supervisor 快照，對應到所有正在跑 Claude Code 的終端機（不只畫面上的那個）。
///
/// - 窗格標題列用 `badge(for:)` 顯示子代理計數。
/// - 快照出現新的需要處理事項（主對話在等你、子代理失敗）時，交給 `WorkspaceManager` 進「需要注意」；
///   同一件事只提示一次，使用者看過、清掉之後不會每次讀取又冒出來。主對話不再等待時撤掉還沒看到的等待提示。
/// - 第一次對應到某個終端機時，只記下當時已有的事項、不提示：那些多半是很久以前的失敗，不是剛發生的事。
@MainActor
final class SupervisorMonitor {
    static let refreshInterval: TimeInterval = 2

    /// 標題列的計數改變時呼叫，讓畫面重繪。
    var onBadgesChange: (() -> Void)?

    private let manager: WorkspaceManager
    private let store: SupervisorSnapshotStore
    private var timer: Timer?
    private var pendingRead: Task<Void, Never>?
    private var badges: [SessionID: SupervisorBadge] = [:]
    /// 每個終端機上次讀到的需要處理事項，用來找出新出現的。
    private var knownAlerts: [SessionID: Set<SupervisorAlert>] = [:]
    /// 上一輪讀到的快照；這一輪讀到寫一半的檔案時沿用。
    private var lastSnapshots: [SupervisorSnapshot] = []

    init(manager: WorkspaceManager, store: SupervisorSnapshotStore = .standard) {
        self.manager = manager
        self.store = store
    }

    func badge(for sessionID: SessionID) -> SupervisorBadge? {
        badges[sessionID]
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = Self.refreshInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pendingRead?.cancel()
    }

    /// 讀檔在背景執行；沒有 Claude Code 終端機時不讀檔。
    func refresh(completion: (() -> Void)? = nil) {
        let targets = claudeSessions()
        pendingRead?.cancel()
        guard !targets.isEmpty else {
            apply([:], targets: [])
            completion?()
            return
        }
        let store = store
        let previous = lastSnapshots
        pendingRead = Task { [weak self] in
            let snapshots = await Task.detached(priority: .utility) { store.snapshots(keeping: previous) }.value
            guard let self, !Task.isCancelled else { return }
            self.lastSnapshots = snapshots
            let matches = SupervisorSnapshotStore.assign(
                snapshots, to: targets.map { (key: $0.sessionID, pane: $0.pane) }, now: Date())
            self.apply(matches, targets: targets.map(\.sessionID))
            completion?()
        }
    }

    // MARK: - 私有輔助

    private struct Target {
        let sessionID: SessionID
        let pane: SupervisorPane
    }

    private func claudeSessions() -> [Target] {
        manager.workspaces.flatMap { workspace in
            workspace.tabs.flatMap(\.paneSessions.values).compactMap { sessionID -> Target? in
                guard let session = manager.liveSession(sessionID), session.codingAgent == .claude else { return nil }
                return Target(sessionID: sessionID, pane: SupervisorPane(
                    pid: session.foregroundProcessID,
                    directory: session.workingDirectory ?? workspace.sessions[sessionID]?.lastWorkingDirectory))
            }
        }
    }

    private func apply(_ matches: [SessionID: SupervisorSnapshot], targets: [SessionID]) {
        let newBadges = matches.compactMapValues(\.badge)
        // 不再是 Claude Code 的終端機：忘掉它的事項，下次對應到時重新記錄。
        knownAlerts = knownAlerts.filter { targets.contains($0.key) }
        for sessionID in targets {
            let alerts = matches[sessionID]?.alerts ?? []
            defer { knownAlerts[sessionID] = alerts }
            guard let known = knownAlerts[sessionID] else { continue }
            for alert in alerts.subtracting(known).sorted(by: { $0.summary < $1.summary }) {
                manager.raiseSupervisorAlert(alert, for: sessionID)
            }
            if !alerts.contains(where: \.isWaiting) {
                manager.withdrawSupervisorWaiting(for: sessionID)
            }
        }
        if newBadges != badges {
            badges = newBadges
            onBadgesChange?()
        }
    }
}

extension SupervisorAlert {
    var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}
