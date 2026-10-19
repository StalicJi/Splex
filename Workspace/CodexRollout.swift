import Foundation

/// 一份 Codex 對話紀錄（rollout JSONL）累積下來的內容；每次 `readNewLines()` 只讀新增的行。
///
/// 格式是 codex-cli 0.163.0 的內部格式，不是公開介面：每行有頂層 `timestamp`、`type`、`payload`。
/// 一輪回答以 `event_msg` 的 `task_started` 開始、`task_complete` 結束（附 `last_agent_message`）；
/// 工具呼叫是 `response_item` 的 `function_call`／`custom_tool_call`。紀錄裡沒有「等授權」事件。
struct CodexRollout: Sendable {
    private var follower: TranscriptFollower
    /// 最後一個 `task_started` 是 `.busy`、`task_complete` 是 `.idle`；都還沒有時為 nil。
    private(set) var status: AgentActivity.Status?
    private(set) var statusChangedAt: Date?
    private(set) var lastAnswer: String?
    /// 最後一個工具呼叫的名稱。
    private(set) var activity: String?
    private(set) var startedAt: Date?
    private(set) var lastActivityAt: Date?

    /// 子代理用：做完一輪就算完成。
    var isFinished: Bool { status == .idle }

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
            switch (entry["type"] as? String, payload["type"] as? String) {
            case ("event_msg", "task_started"):
                status = .busy
                statusChangedAt = time
            case ("event_msg", "task_complete"):
                status = .idle
                statusChangedAt = time
                lastAnswer = (payload["last_agent_message"] as? String).flatMap(AgentActivity.preview)
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                activity = payload["name"] as? String ?? activity
            default:
                break
            }
        }
    }
}
