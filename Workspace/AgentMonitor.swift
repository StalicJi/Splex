import Foundation

/// 定時讀取 Claude Code 自己寫的狀態與對話紀錄（`ClaudeActivityReader`），對應到所有正在跑 Claude Code 的終端機
/// （不只畫面上的那個）。不需要 mod、hook 或改使用者的設定。
///
/// - 窗格標題列用 `badge(for:)` 顯示執行中的子代理數與 WAIT；Inspector 用 `activity(for:)` 顯示細節。
/// - 新出現的提示（主對話在等你、子代理失敗、回答完成）交給 `WorkspaceManager` 進「需要注意」；
///   同一件事只提示一次，使用者看過、清掉之後不會每次讀取又冒出來。主對話不再等待時撤掉還沒看到的等待提示。
/// - 第一次對應到某個終端機時，只記下當時已有的提示、不提示：那些多半是很久以前的事，不是剛發生的。
@MainActor
final class AgentMonitor {
    static let refreshInterval: TimeInterval = 2

    /// 標題列的計數改變時呼叫，讓畫面重繪。
    var onBadgesChange: (() -> Void)?
    /// 每一輪讀完都呼叫（Inspector 更新經過時間與子代理）。
    var onRefresh: (() -> Void)?

    private let manager: WorkspaceManager
    private let reader: ClaudeActivityReader
    private var timer: Timer?
    private var pendingRead: Task<Void, Never>?
    private var activities: [SessionID: AgentActivity] = [:]
    private var badges: [SessionID: AgentBadge] = [:]
    /// 每個終端機上次讀到的提示，用來找出新出現的。
    private var knownAlerts: [SessionID: Set<AgentAlert>] = [:]

    init(manager: WorkspaceManager, reader: ClaudeActivityReader = ClaudeActivityReader()) {
        self.manager = manager
        self.reader = reader
    }

    func badge(for sessionID: SessionID) -> AgentBadge? {
        badges[sessionID]
    }

    func activity(for sessionID: SessionID) -> AgentActivity? {
        activities[sessionID]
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

    /// 讀檔在 `ClaudeActivityReader`（actor）裡執行，不佔主執行緒；沒有 Claude Code 終端機時不讀檔。
    func refresh(completion: (() -> Void)? = nil) {
        let targets = claudeSessions()
        pendingRead?.cancel()
        guard !targets.isEmpty else {
            apply([:], targets: [])
            completion?()
            return
        }
        let reader = reader
        pendingRead = Task { [weak self] in
            let byPid = await reader.activities(forPids: targets.map(\.pid))
            guard let self, !Task.isCancelled else { return }
            let matches = targets.reduce(into: [SessionID: AgentActivity]()) { matches, target in
                matches[target.sessionID] = byPid[target.pid]
            }
            self.apply(matches, targets: targets.map(\.sessionID))
            completion?()
        }
    }

    // MARK: - 私有輔助

    private struct Target {
        let sessionID: SessionID
        let pid: Int32
    }

    /// Claude Code 登記檔以 pid 命名，用窗格前景程序的 pid 直接對應，不需要比對目錄。
    private func claudeSessions() -> [Target] {
        manager.workspaces.flatMap { workspace in
            workspace.tabs.flatMap(\.paneSessions.values).compactMap { sessionID -> Target? in
                guard let session = manager.liveSession(sessionID), session.codingAgent == .claude,
                      let pid = session.foregroundProcessID else { return nil }
                return Target(sessionID: sessionID, pid: pid)
            }
        }
    }

    private func apply(_ matches: [SessionID: AgentActivity], targets: [SessionID]) {
        let previous = activities
        activities = matches
        let newBadges = matches.compactMapValues(\.badge)
        // 不再是 Claude Code 的終端機：忘掉它的提示，下次對應到時重新記錄。
        knownAlerts = knownAlerts.filter { targets.contains($0.key) }
        for sessionID in targets {
            guard let activity = matches[sessionID] else {
                // 讀不到登記檔：Claude Code 已結束，或剛啟動還沒寫出來。忘掉已知的提示，
                // 下次讀到時當成第一次看到，舊的回答與失敗才不會被當成剛發生。
                knownAlerts.removeValue(forKey: sessionID)
                manager.withdrawAgentWaiting(for: sessionID)
                continue
            }
            let alerts = activity.alerts(after: previous[sessionID])
            defer { knownAlerts[sessionID] = alerts }
            guard let known = knownAlerts[sessionID] else { continue }
            for alert in alerts.subtracting(known).sorted(by: { $0.summary < $1.summary }) {
                manager.raiseAgentAlert(alert, for: sessionID)
            }
            if !alerts.contains(where: \.isWaiting) {
                manager.withdrawAgentWaiting(for: sessionID)
            }
        }
        if newBadges != badges {
            badges = newBadges
            onBadgesChange?()
        }
        onRefresh?()
    }
}

extension AgentAlert {
    var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}
