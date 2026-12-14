import Foundation

/// 一份 Codex 對話紀錄（rollout JSONL）累積下來的內容；每次 `readNewLines()` 只讀新增的行。
///
/// 格式是 codex-cli 0.163.0 的內部格式，不是公開介面：每行有頂層 `timestamp`、`type`、`payload`。
/// 一輪回答以 `event_msg` 的 `task_started` 開始、`task_complete` 結束（附 `last_agent_message`），
/// 使用者中斷時結束在 `turn_aborted`；
/// 工具呼叫是 `response_item` 的 `function_call`／`custom_tool_call`。紀錄裡沒有「等授權」事件。
struct CodexRollout: Sendable {
    private var follower: TranscriptFollower
    /// 最後一個 `task_started` 是 `.busy`，`task_complete` 或 `turn_aborted` 是 `.idle`；都還沒有時為 nil。
    private(set) var status: AgentActivity.Status?
    private(set) var statusChangedAt: Date?
    private(set) var lastAnswer: String?
    /// 最近做完的那一輪完整的回覆（`last_agent_message` 去掉前後空白，保留換行與 Markdown）；
    /// 新的一輪開始或被中斷時清掉，不會拿上一輪的回覆當成這一輪的結果。`splex tab wait` 回給開 Tab 的 agent。
    private(set) var lastReply: String?
    /// 最後一個工具呼叫的名稱。
    private(set) var activity: String?
    private(set) var startedAt: Date?
    private(set) var lastActivityAt: Date?
    /// 最後一筆對話進度的時間。`codex resume` 接回閒置的對話時，啟動當下會寫 `thread_settings_applied`，
    /// 那不是任何一輪的進度，不算在內。
    private(set) var lastProgressAt: Date?
    /// 最後一輪是被中斷的（`turn_aborted`）。
    private(set) var wasAborted = false

    /// 子代理用：好好做完一輪才算完成，被中斷的不算。
    var isFinished: Bool { status == .idle && !wasAborted }

    init(url: URL) {
        follower = TranscriptFollower(url: url)
    }

    mutating func readNewLines() {
        for line in follower.newLines() {
            // 壞掉的行（例如被截斷）直接略過，不影響其他行。
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            let time = (entry["timestamp"] as? String).flatMap(Date.init(transcriptTimestamp:))
            if let time {
                if startedAt == nil { startedAt = time }
                lastActivityAt = time
            }
            let payload = entry["payload"] as? [String: Any] ?? [:]
            if let time, payload["type"] as? String != "thread_settings_applied" { lastProgressAt = time }
            switch (entry["type"] as? String, payload["type"] as? String) {
            case ("event_msg", "task_started"):
                status = .busy
                statusChangedAt = time
                wasAborted = false
                lastReply = nil
            case ("event_msg", "task_complete"):
                status = .idle
                statusChangedAt = time
                wasAborted = false
                let message = payload["last_agent_message"] as? String
                lastAnswer = message.flatMap(AgentActivity.preview)
                lastReply = message.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            case ("event_msg", "turn_aborted"):
                // 被中斷的一輪沒有回答；清掉上一輪的，busy → idle 才不會拿舊回答發「回答完成」。
                status = .idle
                statusChangedAt = time
                wasAborted = true
                lastAnswer = nil
                lastReply = nil
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                activity = payload["name"] as? String ?? activity
            default:
                break
            }
        }
    }
}
