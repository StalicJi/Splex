import Foundation

/// Agent Supervisor mod（Claude Code 的 mod）寫出的 session 快照，Inspector 依此顯示子代理、任務、阻塞與建議。
///
/// 檔案在 `~/.claude/agent-supervisor/sessions/<session id>.json`，格式見 mod 的 `hooks/snapshot.ts`
/// （`SupervisorSnapshot`）。時間都是毫秒。只解碼 Splex 會用到的欄位，mod 新增欄位不影響讀取。
struct SupervisorSnapshot: Decodable, Equatable, Sendable {
    /// mod 的格式版本；不認得的版本不顯示。
    static let supportedVersion = 1

    struct Agent: Decodable, Equatable, Sendable {
        let id: String
        let name: String
        /// RUNNING／IDLE／BLOCKED／COMPLETED／FAILED／UNKNOWN，跟 mod 面板的狀態字一樣。
        let status: String
        let isInferred: Bool
        let activity: String
        let failureReason: String?
        let startedAt: Double?
        let endedAt: Double?
        /// 最近一次活動的時間；mod 0.2.1 之前的快照沒有這個欄位。
        let activityAt: Double?
    }

    struct Task: Decodable, Equatable, Sendable {
        let id: String
        let title: String
        /// pending／in_progress／completed。
        let status: String
        let owner: String
        let blockedBy: [String]
    }

    struct Progress: Decodable, Equatable, Sendable {
        let completed: Int
        let total: Int
        let percent: Int
    }

    struct Waiting: Decodable, Equatable, Sendable {
        let reporter: String
        let text: String
        /// 主對話回報的等待：子代理不能直接問使用者，只有這種代表在等使用者。mod 0.2.2 之前沒有這個欄位，當作 false。
        let isMain: Bool?
        let at: Double?
    }

    struct Attention: Decodable, Equatable, Sendable {
        let subject: String
        let dependsOn: String?
        let reason: String
        /// confirmed 是確認的阻塞，possible 是推測的。
        let certainty: String
    }

    struct Event: Decodable, Equatable, Sendable {
        let at: Double
        let text: String
    }

    struct Main: Decodable, Equatable, Sendable {
        let isRunning: Bool
        let activity: String
        /// 最近一次活動的時間；mod 0.2.1 之前的快照沒有這個欄位。
        let activityAt: Double?
    }

    let version: Int
    let sessionId: String
    /// Claude Code 的 pid；mod 取不到時是 nil。
    let pid: Int32?
    let cwd: String
    let updatedAt: Double
    /// session 已結束，不會再更新。
    let ended: Bool
    let main: Main
    let agents: [Agent]
    let tasks: [Task]
    let progress: Progress?
    let waiting: [Waiting]
    let attention: [Attention]
    let suggestions: [String]
    let events: [Event]

    var updatedDate: Date { Date(timeIntervalSince1970: updatedAt / 1000) }

    /// 窗格標題列的計數；已結束或沒有執行中、被擋住、在等使用者的事項時為 nil，不顯示。
    var badge: SupervisorBadge? {
        guard !ended else { return nil }
        let badge = SupervisorBadge(
            running: agents.filter { $0.status == "RUNNING" }.count,
            blocked: agents.filter { $0.status == "BLOCKED" }.count,
            waitingForUser: waiting.filter { $0.isMain == true }.count)
        return badge.isEmpty ? nil : badge
    }

    /// 需要使用者處理的事項：主對話在等使用者、子代理失敗。代理之間互相等待不算，只顯示在標題列與 Inspector。
    /// 「回答完成」不在這裡：由 Claude Code 的 Stop hook 送 OSC 777，當成終端機通知處理（~/.claude/hooks/splex-notify.py）。
    var alerts: Set<SupervisorAlert> {
        guard !ended else { return [] }
        let waits = waiting.filter { $0.isMain == true }.map { SupervisorAlert.waiting($0.text) }
        let failures = agents.filter { $0.status == "FAILED" }
            .map { SupervisorAlert.failed(agentID: $0.id, name: $0.name, reason: $0.failureReason) }
        return Set(waits + failures)
    }

    /// 最後一次有動作的時間：主對話、子代理的活動與事件中最新的；都沒有時用快照的更新時間。
    var lastActionDate: Date {
        let times = [main.activityAt] + agents.map(\.activityAt) + events.map { Optional($0.at) }
        return Date(timeIntervalSince1970: (times.compactMap { $0 }.max() ?? updatedAt) / 1000)
    }
}

/// 窗格標題列上的子代理計數。
struct SupervisorBadge: Equatable, Sendable {
    let running: Int
    let blocked: Int
    let waitingForUser: Int

    var isEmpty: Bool { running == 0 && blocked == 0 && waitingForUser == 0 }
}

/// Agent Supervisor 回報、需要使用者處理的事項，會進「需要注意」（Sidebar、Dock 數字、⌘⇧U）。
enum SupervisorAlert: Hashable, Sendable {
    /// 主對話在等使用者，附上它在等什麼。
    case waiting(String)
    /// 子代理失敗；reason 是 mod 給的失敗原因，可能沒有。
    case failed(agentID: String, name: String, reason: String?)

    var summary: String {
        switch self {
        case .waiting(let text):
            return "在等你：\(text)"
        case .failed(_, let name, let reason):
            return reason.map { "子代理失敗：\(name)（\($0)）" } ?? "子代理失敗：\(name)"
        }
    }
}

/// 讀取快照資料夾，並找出某個終端機窗格對應的快照。目錄可以注入，測試時指向暫存目錄。
struct SupervisorSnapshotStore: Sendable {
    let directory: URL

    static let standard = SupervisorSnapshotStore(
        directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/agent-supervisor/sessions"))

    /// 只比對這段時間內更新過的快照，太舊的多半是早就結束、沒寫到 ended 的 session（例如 Claude Code 被強制結束）。
    static let directoryMatchWindow: TimeInterval = 24 * 60 * 60

    /// 讀取所有快照；不認得的版本直接略過。
    ///
    /// mod 直接覆寫檔案（不是原子寫入），可能讀到寫一半的內容。這時沿用 `previous`（上一輪讀到的結果）裡
    /// 同一個 session 的快照，避免那一輪看起來像快照消失，把提示撤掉、下一輪又重新提示。
    func snapshots(keeping previous: [SupervisorSnapshot] = []) -> [SupervisorSnapshot] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let snapshot = try? JSONDecoder().decode(SupervisorSnapshot.self, from: data)
            else {
                let sessionId = file.deletingPathExtension().lastPathComponent
                return previous.first { $0.sessionId == sessionId }
            }
            return snapshot.version == SupervisorSnapshot.supportedVersion ? snapshot : nil
        }
    }

    /// 找出單一窗格對應的快照，規則同 `assign`；不知道其他窗格，所以不排除已被別的窗格認領的快照。
    static func match(_ snapshots: [SupervisorSnapshot], pid: Int32?, directory: String?, now: Date) -> SupervisorSnapshot? {
        assign(snapshots, to: [(key: 0, pane: SupervisorPane(pid: pid, directory: directory))], now: now)[0]
    }

    /// 一次替所有窗格找出對應的快照，同一份快照只給一個窗格。
    ///
    /// 1. 窗格前景程序的 pid 對得上就是它，優先認領。
    /// 2. 對不上時退回比對目錄：同目錄、還沒結束、`directoryMatchWindow` 內更新過、沒被別的窗格認領，取最近更新的。
    ///    窗格有 pid 時只考慮快照沒有 pid 的（mod 取不到 pid）：帶 pid 的快照屬於別的 Claude Code，
    ///    借用的話，剛開還沒寫出快照的窗格會顯示別人的 RUN 與提示。
    ///    窗格沒有 pid 時，略過程式已經結束、沒寫到 ended 的快照（例如 Claude Code 被強制結束）。
    static func assign<Key: Hashable>(
        _ snapshots: [SupervisorSnapshot], to panes: [(key: Key, pane: SupervisorPane)], now: Date,
        isProcessRunning: (Int32) -> Bool = isProcessRunning
    ) -> [Key: SupervisorSnapshot] {
        var assigned: [Key: SupervisorSnapshot] = [:]
        for (key, pane) in panes {
            guard let pid = pane.pid,
                  let found = snapshots.filter({ $0.pid == pid }).max(by: { $0.updatedAt < $1.updatedAt })
            else { continue }
            assigned[key] = found
        }
        var claimed = Set(assigned.values.map(\.sessionId))
        for (key, pane) in panes where assigned[key] == nil {
            guard let directory = pane.directory else { continue }
            let normalized = (directory as NSString).standardizingPath
            let found = snapshots
                .filter { !$0.ended && !claimed.contains($0.sessionId) }
                .filter { ($0.cwd as NSString).standardizingPath == normalized }
                .filter { now.timeIntervalSince($0.updatedDate) < directoryMatchWindow }
                .filter { snapshot in
                    guard let snapshotPid = snapshot.pid else { return true }
                    return pane.pid == nil && isProcessRunning(snapshotPid)
                }
                .max { $0.updatedAt < $1.updatedAt }
            if let found {
                assigned[key] = found
                claimed.insert(found.sessionId)
            }
        }
        return assigned
    }

    /// 程序還在不在：送 signal 0 只做權限與存在檢查；EPERM 代表程序存在、只是不屬於這個使用者。
    static func isProcessRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}

/// 用來找快照的窗格資訊：前景程序的 pid 與目前目錄。
struct SupervisorPane: Equatable, Sendable {
    let pid: Int32?
    let directory: String?
}
