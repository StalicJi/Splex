import Foundation

/// 用窗格前景程序的 pid，讀 Claude Code 自己寫在家目錄的檔案，組成 `AgentActivity`。
///
/// 這些都是 Claude Code 的內部格式（2.1.303 實測），不是公開介面；讀不到、格式不符時當作沒有資訊。
/// - `~/.claude/sessions/<pid>.json`：sessionId、status（busy／idle／waiting）、waitingFor、statusUpdatedAt（毫秒）。
///   Claude Code 結束時會刪掉。
/// - `~/.claude/projects/<資料夾>/<sessionId>.jsonl`：主對話紀錄，一行一筆 JSON，持續往後加。
///
/// 對話紀錄可能有好幾 MB，用 `TranscriptFollower` 只讀新增的行，解析結果累積在快取裡。
actor ClaudeActivityReader {
    private let home: URL
    /// sessionId → 主對話紀錄累積下來的內容。這一輪沒問到的 session 會被移除。
    private var transcripts: [String: MainTranscript] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// 只回傳讀得到登記檔的 pid。
    func activities(forPids pids: [Int32]) -> [Int32: AgentActivity] {
        var activities: [Int32: AgentActivity] = [:]
        var activeSessions: Set<String> = []
        for pid in pids {
            guard let registration = registration(pid: pid) else { continue }
            activeSessions.insert(registration.sessionId)
            let transcript = updatedTranscript(sessionId: registration.sessionId)
            activities[pid] = AgentActivity(
                sessionId: registration.sessionId,
                status: registration.activityStatus,
                statusChangedAt: registration.statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) },
                lastAnswer: transcript.lastAnswer,
                subagents: [])
        }
        transcripts = transcripts.filter { activeSessions.contains($0.key) }
        return activities
    }

    // MARK: - 私有輔助

    private func registration(pid: Int32) -> Registration? {
        let file = home.appendingPathComponent(".claude/sessions/\(pid).json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Registration.self, from: data)
    }

    private func updatedTranscript(sessionId: String) -> MainTranscript {
        var transcript = transcripts[sessionId] ?? MainTranscript()
        if transcript.follower == nil, let file = transcriptFile(sessionId: sessionId) {
            transcript.follower = TranscriptFollower(url: file)
        }
        transcript.readNewLines()
        transcripts[sessionId] = transcript
        return transcript
    }

    /// 主對話紀錄放在以工作目錄命名的資料夾裡；不推算資料夾名稱，直接找有這個檔案的資料夾。
    private func transcriptFile(sessionId: String) -> URL? {
        let projects = home.appendingPathComponent(".claude/projects")
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        return folders.lazy
            .map { projects.appendingPathComponent($0).appendingPathComponent("\(sessionId).jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// `~/.claude/sessions/<pid>.json` 裡用得到的欄位。
private struct Registration: Decodable {
    let sessionId: String
    let status: String?
    let waitingFor: String?
    let statusUpdatedAt: Double?

    /// 不認得的 status（Claude Code 之後新增的）當作沒有資訊。
    var activityStatus: AgentActivity.Status? {
        switch status {
        case "busy": .busy
        case "idle": .idle
        case "waiting": .waiting(waitingFor ?? "")
        default: nil
        }
    }
}

/// 主對話紀錄累積下來、Splex 用得到的部分。
private struct MainTranscript {
    /// 還找不到對話紀錄時為 nil（Claude Code 剛啟動、還沒寫出第一筆）。
    var follower: TranscriptFollower?
    var lastAnswer: String?

    mutating func readNewLines() {
        guard var follower else { return }
        for line in follower.newLines() {
            // 壞掉的行（例如被截斷）直接略過，不影響其他行。
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if entry["type"] as? String == "assistant", let answer = AgentActivity.preview(Self.text(of: entry)) {
                lastAnswer = answer
            }
        }
        self.follower = follower
    }

    /// assistant 訊息裡所有文字區塊接起來；只有工具呼叫時是空字串。
    private static func text(of entry: [String: Any]) -> String {
        let blocks = (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        return blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: " ")
    }
}
