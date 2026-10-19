import Foundation

/// 一個 Claude Code 窗格目前的狀態，全部來自 Claude Code 自己寫的檔案（見 `ClaudeActivityReader`），
/// 不需要 mod、hook 或改使用者的設定。
struct AgentActivity: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case busy
        case idle
        /// 在等使用者；附上 Claude Code 寫的 waitingFor 原文（例如 `permission prompt`）。
        case waiting(String)

        /// 這一輪還沒結束（在忙或在等你）；從這裡變成閒置就是一輪回答完成。
        var isWorking: Bool { self != .idle }
    }

    static let answerPreviewLength = 200

    let sessionId: String
    /// 舊版 Claude Code 沒有 status 欄位時為 nil。
    let status: Status?
    let statusChangedAt: Date?
    /// 主對話最後一則有文字的 assistant 訊息，已整理成預覽（`preview(_:)`）。
    let lastAnswer: String?
    let subagents: [Subagent]

    /// 通知用的預覽：連續空白（含換行）合併成一個空格、去掉控制字元，太長時截斷加「…」。空字串回傳 nil。
    static func preview(_ text: String) -> String? {
        let collapsed = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\x00-\x1f\x7f]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count <= answerPreviewLength ? collapsed : collapsed.prefix(answerPreviewLength) + "…"
    }
}

/// Claude Code 派出的子代理。
struct Subagent: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case running
        case completed
        /// 附上失敗原因（背景子代理的通知摘要，或工具結果的錯誤文字）；可能沒有。
        case failed(String?)
        /// 被使用者或 Claude Code 停止。
        case stopped
    }

    let id: String
    /// 派出時的描述；沒有時是「子代理」。
    let name: String
    let state: State
    /// 最後一個工具呼叫的摘要（例如 `Read App.swift`）；還沒有工具呼叫時是「思考中」。
    let activity: String
    /// 子代理紀錄第一行的時間。
    let startedAt: Date?
    /// 子代理紀錄最後一行的時間；結束的子代理用它當結束時間。
    let lastActivityAt: Date?
}

extension AgentActivity {
    struct Event: Equatable, Sendable {
        let at: Date
        let text: String
    }

    /// 依時間由舊到新：「<name> 開始」，結束的再加「<name> 完成／失敗／停止」（時間用 lastActivityAt）。
    /// 時間相同時「開始」排在結束前面，其餘依 subagents 的順序。
    var events: [Event] {
        typealias Ordered = (event: Event, isEnd: Bool, index: Int)
        let ordered = subagents.enumerated().flatMap { index, subagent -> [Ordered] in
            var events: [Ordered] = []
            if let start = subagent.startedAt {
                events.append((Event(at: start, text: "\(subagent.name) 開始"), false, index))
            }
            if let end = subagent.lastActivityAt, let verb = subagent.state.endVerb {
                events.append((Event(at: end, text: "\(subagent.name) \(verb)"), true, index))
            }
            return events
        }
        return ordered.sorted { lhs, rhs in
            if lhs.event.at != rhs.event.at { return lhs.event.at < rhs.event.at }
            if lhs.isEnd != rhs.isEnd { return !lhs.isEnd }
            return lhs.index < rhs.index
        }.map(\.event)
    }
}

/// 窗格標題列 AI icon 旁的計數。
struct AgentBadge: Equatable, Sendable {
    /// 執行中的子代理數。
    let running: Int
    /// 主對話在等使用者（授權、回答問題等）。
    let isWaitingForUser: Bool

    var isEmpty: Bool { running == 0 && !isWaitingForUser }
}

/// 需要使用者處理或知道的事，會進「需要注意」（Sidebar、Dock 數字、⌘⇧U、系統通知）。
enum AgentAlert: Hashable, Sendable {
    /// 主對話在等使用者；附上顯示用的文字（例如「等你授權」）。
    case waiting(String)
    /// 子代理失敗；reason 可能沒有。
    case failed(agentID: String, name: String, reason: String?)
    /// 一輪回答結束：回答預覽與 status 變成 idle 的時間（同一次回答只提示一次）。
    case answered(String, at: Date)

    var summary: String {
        switch self {
        case .waiting(let text):
            return "在等你：\(text)"
        case .failed(_, let name, let reason):
            return reason.map { "子代理失敗：\(name)（\($0)）" } ?? "子代理失敗：\(name)"
        case .answered(let preview, _):
            return "回答完成：\(preview)"
        }
    }
}

extension AgentActivity {
    /// 沒有執行中的子代理、也沒有在等使用者時為 nil，不顯示。
    var badge: AgentBadge? {
        let badge = AgentBadge(
            running: subagents.filter { $0.state == .running }.count,
            isWaitingForUser: { if case .waiting = status { return true } else { return false } }())
        return badge.isEmpty ? nil : badge
    }

    /// 目前成立的提示。`AgentMonitor` 比對前後兩輪，只提示新出現的。
    ///
    /// 回答完成要看到上一輪還在忙（或在等你）、這一輪變成閒置才算：只看「現在閒置」的話，
    /// 重開 App 接回對話、或第一次讀到登記檔時，很久以前的回答也會被當成剛完成。
    func alerts(after previous: AgentActivity?) -> Set<AgentAlert> {
        var alerts = Set(subagents.compactMap { subagent -> AgentAlert? in
            guard case .failed(let reason) = subagent.state else { return nil }
            return .failed(agentID: subagent.id, name: subagent.name, reason: reason)
        })
        switch status {
        case .waiting(let waitingFor):
            alerts.insert(.waiting(Self.waitingText(waitingFor)))
        case .idle:
            if previous?.status?.isWorking == true, let lastAnswer, let statusChangedAt {
                alerts.insert(.answered(lastAnswer, at: statusChangedAt))
            }
        case .busy, nil:
            break
        }
        return alerts
    }

    /// Claude Code 的 waitingFor 原文轉成提示文字；不認得的保留原文。
    static func waitingText(_ waitingFor: String) -> String {
        switch waitingFor {
        case "permission prompt": "等你授權"
        case "input needed": "等你回覆"
        case "": "等你處理"
        default: "等你處理（\(waitingFor)）"
        }
    }
}

private extension Subagent.State {
    /// 結束事件的動詞；還在執行時為 nil。
    var endVerb: String? {
        switch self {
        case .running: nil
        case .completed: "完成"
        case .failed: "失敗"
        case .stopped: "停止"
        }
    }
}
