import Foundation

/// 用前景程序的 PID 或 attach 的工作 ID 讀 Claude Code 自己寫在家目錄的檔案，組成 `AgentActivity`。
///
/// 這些都是 Claude Code 的內部格式（2.1.303 實測），不是公開介面；讀不到、格式不符時當作沒有資訊。
/// - `~/.claude/sessions/<pid>.json`：sessionId、status（busy／idle／waiting）、waitingFor、statusUpdatedAt（毫秒）。
///   Claude Code 結束時會刪掉。
///   2.1.319 會把對話停放（park）成背景 job：前景程序的登記檔停在 idle、多了 `parkedJobId`，
///   對話 fork 成新 session，交給 daemon 底下的背景程序（`kind: bg`、`jobId` 相同）繼續跑，前景只負責顯示。
///   這時窗格的狀態、對話與子代理都改讀背景 job 的登記檔；找不到（job 已結束）才用前景自己的。
///   2.1.358 的 attach client 沒有自己的登記檔，直接以工作 ID 找背景 worker。
/// - `~/.claude/projects/<資料夾>/<sessionId>.jsonl`：主對話紀錄，一行一筆 JSON，持續往後加。
///   背景子代理結束時會有一行帶 `<task-notification>`（`<tool-use-id>`、`<status>`、`<summary>`）。
/// - `~/.claude/projects/<資料夾>/<sessionId>/subagents/agent-<id>.meta.json`（description、toolUseId、finished）
///   與 `agent-<id>.jsonl`（子代理自己的紀錄）。
///
/// 對話紀錄可能有好幾 MB，用 `TranscriptFollower` 只讀新增的行，解析結果累積在快取裡。
actor ClaudeActivityReader {
    private let home: URL
    /// sessionId → 這個 session 累積下來的內容。這一輪沒問到的 session 會被移除。
    private var sessions: [String: SessionLog] = [:]
    /// pid → 上一次讀成功的登記檔；讀到寫一半的內容時沿用。窗格的前景程序與它停放的背景 job 程序都記在這裡。
    private var registrations: [Int32: Registration] = [:]
    /// 背景 job 的 jobId → 上一輪找到它的程序 pid；下一輪直接讀那個檔，不用再掃整個登記檔資料夾。
    private var jobPids: [String: Int32] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    enum Source: Hashable, Sendable {
        case process(Int32)
        case backgroundJob(String)
    }

    /// 只回傳讀得到登記檔的 pid。
    func activities(forPids pids: [Int32]) -> [Int32: AgentActivity] {
        let activities = activities(for: pids.map(Source.process))
        return pids.reduce(into: [:]) { $0[$1] = activities[.process($1)] }
    }

    func activities(for sources: [Source]) -> [Source: AgentActivity] {
        var activities: [Source: AgentActivity] = [:]
        var activeSessions: Set<String> = []
        var activePids: Set<Int32> = []
        var activeJobs: Set<String> = []
        for source in Set(sources) {
            let registration: Registration
            switch source {
            case .process(let pid):
                activePids.insert(pid)
                guard let own = self.registration(pid: pid) else { continue }
                if let jobID = own.parkedJobId, let job = jobRegistration(jobId: jobID) {
                    registration = job.registration
                    activePids.insert(job.pid)
                    activeJobs.insert(jobID)
                } else {
                    registration = own
                }
            case .backgroundJob(let jobID):
                guard let job = jobRegistration(jobId: jobID) else { continue }
                registration = job.registration
                activePids.insert(job.pid)
                activeJobs.insert(jobID)
            }
            activeSessions.insert(registration.sessionId)
            let log = updatedLog(sessionId: registration.sessionId, processStartedAt: registration.processStartedAt)
            activities[source] = AgentActivity(
                sessionId: registration.sessionId,
                status: registration.activityStatus,
                statusChangedAt: registration.statusUpdatedAt.map { Date(timeIntervalSince1970: $0 / 1000) },
                lastAnswer: log.main.lastAnswer,
                subagents: log.subagents,
                lastReply: log.main.lastReply)
        }
        sessions = sessions.filter { activeSessions.contains($0.key) }
        registrations = registrations.filter { activePids.contains($0.key) }
        jobPids = jobPids.filter { activeJobs.contains($0.key) }
        return activities
    }

    // MARK: - 私有輔助

    /// 檔案不在（Claude Code 已結束或還沒寫出）時回傳 nil；檔案在但解析失敗時沿用上一次讀成功的，
    /// 避免讀到寫一半的內容時 WAIT 被撤掉、下一輪又重新提示。
    private func registration(pid: Int32) -> Registration? {
        let file = home.appendingPathComponent(".claude/sessions/\(pid).json")
        guard let data = try? Data(contentsOf: file) else {
            registrations.removeValue(forKey: pid)
            return nil
        }
        guard let registration = try? JSONDecoder().decode(Registration.self, from: data) else {
            return registrations[pid]
        }
        registrations[pid] = registration
        return registration
    }

    /// 背景 job 程序的登記檔。先試上一輪找到的 pid（寫一半時 `registration(pid:)` 會沿用上一輪的內容，
    /// 不會退回前景的 idle）；對不上（job 結束、換了程序）才掃一次登記檔資料夾。
    private func jobRegistration(jobId: String) -> (pid: Int32, registration: Registration)? {
        if let pid = jobPids[jobId], let job = registration(pid: pid), job.kind == "bg", job.jobId == jobId {
            return (pid, job)
        }
        for pid in registeredPids() {
            if let job = registration(pid: pid), job.kind == "bg", job.jobId == jobId {
                jobPids[jobId] = pid
                return (pid, job)
            }
        }
        jobPids[jobId] = nil
        return nil
    }

    /// 登記檔資料夾裡所有 `<pid>.json` 的 pid。
    private func registeredPids() -> [Int32] {
        let folder = home.appendingPathComponent(".claude/sessions")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".json") else { return nil }
            return Int32(name.dropLast(".json".count))
        }
    }

    private func updatedLog(sessionId: String, processStartedAt: Date?) -> SessionLog {
        var log = sessions[sessionId] ?? SessionLog()
        if log.main.follower == nil, let file = transcriptFile(sessionId: sessionId) {
            log.main.follower = TranscriptFollower(url: file)
        }
        log.main.readNewLines()
        if let transcript = log.main.follower?.url {
            let folder = transcript.deletingLastPathComponent()
                .appendingPathComponent(sessionId).appendingPathComponent("subagents")
            log.readSubagents(in: folder, processStartedAt: processStartedAt)
        }
        sessions[sessionId] = log
        return log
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
    let kind: String?
    let status: String?
    let waitingFor: String?
    let statusUpdatedAt: Double?
    /// Claude Code 程序啟動的時間（毫秒）。
    let startedAt: Double?
    /// 前景程序把對話停放成背景 job 時，那個 job 的 id。
    let parkedJobId: String?
    /// 背景 job 程序自己的 job id；與前景的 `parkedJobId` 相同時，就是它停放出去的對話。
    let jobId: String?

    var processStartedAt: Date? { startedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// 不認得的 status（Claude Code 之後新增的）當作沒有資訊。"shell" 是正在執行 Bash 指令，仍在工作。
    var activityStatus: AgentActivity.Status? {
        if kind == "bg", let waitingFor, !waitingFor.isEmpty { return .waiting(waitingFor) }
        return switch status {
        case "busy", "shell": .busy
        case "idle": .idle
        case "waiting": .waiting(waitingFor ?? "")
        default: nil
        }
    }
}

/// 一個 session 累積下來的主對話與子代理紀錄。
private struct SessionLog {
    var main = MainTranscript()
    /// 子代理 id → 它的紀錄。
    private var subagentLogs: [String: SubagentLog] = [:]
    private(set) var subagents: [Subagent] = []

    /// `processStartedAt`：這次 Claude Code 程序啟動的時間，用來認出上一次執行留下、沒跑完的子代理。
    mutating func readSubagents(in folder: URL, processStartedAt: Date?) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let ids = names.compactMap { name -> String? in
            guard name.hasPrefix("agent-"), name.hasSuffix(".meta.json") else { return nil }
            return String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
        }
        subagents = ids.compactMap { id in
            // meta 很小，每輪重讀，才看得到 finished 的變化。
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("agent-\(id).meta.json")),
                  let meta = try? JSONDecoder().decode(SubagentMeta.self, from: data) else { return nil }
            var log = subagentLogs[id] ?? SubagentLog(follower: TranscriptFollower(url: folder.appendingPathComponent("agent-\(id).jsonl")))
            log.readNewLines()
            subagentLogs[id] = log
            let name = meta.description.flatMap { $0.isEmpty ? nil : $0 } ?? "子代理"
            return Subagent(
                id: id, name: name, state: state(of: meta, log: log, processStartedAt: processStartedAt),
                activity: log.activity ?? "思考中",
                startedAt: log.startedAt, lastActivityAt: log.lastActivityAt)
        }.sorted { lhs, rhs in
            switch (lhs.startedAt, rhs.startedAt) {
            case let (left?, right?) where left != right: left < right
            case (nil, _?): false
            case (_?, nil): true
            default: lhs.id < rhs.id
            }
        }
    }
}

extension SessionLog {
    /// 判斷順序：主對話裡的結束通知或錯誤結果 → 最後交回報告（SubagentHandback）或 meta 的 finished 算完成 →
    /// 最後一筆紀錄早於這次程序啟動，是上一次執行沒跑完的，算停止 → 其餘在執行。
    /// Claude Code 2.1.29x 的子代理結束時不一定寫 finished，所以也看最後一個工具。
    fileprivate func state(of meta: SubagentMeta, log: SubagentLog, processStartedAt: Date?) -> Subagent.State {
        if let reported = main.reportedState(of: meta.toolUseId) { return reported }
        if log.lastToolName == SubagentLog.handbackTool || meta.finished == true { return .completed }
        if let start = processStartedAt, let last = log.lastActivityAt, last < start { return .stopped }
        return .running
    }
}

/// `agent-<id>.meta.json` 裡用得到的欄位。
private struct SubagentMeta: Decodable {
    let description: String?
    let toolUseId: String?
    let finished: Bool?
}

/// 主對話紀錄累積下來、Splex 用得到的部分。
private struct MainTranscript {
    /// 還找不到對話紀錄時為 nil（Claude Code 剛啟動、還沒寫出第一筆）。
    var follower: TranscriptFollower?
    var lastAnswer: String?
    /// 最後一筆 user（工具結果或新的提問）之後所有 assistant 的文字區塊。Claude Code 每個內容區塊各寫一行，
    /// 一輪的最後回覆是最後一次工具結果之後的文字；工具呼叫之前的過程文字遇到工具結果就清掉。
    private var replyTexts: [String] = []
    /// 背景子代理結束的通知：toolUseId → （status、summary）。
    private var notifications: [String: (status: String, summary: String?)] = [:]
    /// 回報錯誤的工具結果：toolUseId → 錯誤文字。
    private var errors: [String: String] = [:]

    static let failureReasonLength = 120

    mutating func readNewLines() {
        guard var follower else { return }
        for line in follower.newLines() {
            // 壞掉的行（例如被截斷）直接略過，不影響其他行。
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            switch entry["type"] as? String {
            case "assistant":
                let texts = TranscriptEntry.texts(in: entry)
                if let answer = AgentActivity.preview(texts.joined(separator: " ")) {
                    lastAnswer = answer
                }
                replyTexts += texts
            case "user":
                replyTexts = []
                for block in TranscriptEntry.blocks(in: entry) where block["type"] as? String == "tool_result" {
                    guard block["is_error"] as? Bool == true, let id = block["tool_use_id"] as? String else { continue }
                    errors[id] = String(TranscriptEntry.resultText(of: block).prefix(Self.failureReasonLength))
                }
            default:
                break
            }
            if line.range(of: Data("<task-notification>".utf8)) != nil {
                for notification in TaskNotification.all(in: entry) {
                    notifications[notification.toolUseId] = (notification.status, notification.summary)
                }
            }
        }
        self.follower = follower
    }

    /// 最後一筆 user 之後的 assistant 文字，區塊之間空一行；沒有文字時是 nil（`splex tab wait`／`status` 用）。
    var lastReply: String? {
        let reply = replyTexts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return reply.isEmpty ? nil : reply
    }

    /// 主對話記下的結果：背景子代理的結束通知優先，其次是回報錯誤的工具結果；都沒有時回傳 nil。
    func reportedState(of toolUseId: String?) -> Subagent.State? {
        guard let toolUseId else { return nil }
        if let notification = notifications[toolUseId] {
            switch notification.status {
            case "failed": return .failed(notification.summary)
            case "killed": return .stopped
            case "completed": return .completed
            default: break
            }
        }
        if let error = errors[toolUseId] { return .failed(error.isEmpty ? nil : error) }
        return nil
    }
}

/// 子代理紀錄累積下來的時間與最後一個工具呼叫。
private struct SubagentLog {
    var follower: TranscriptFollower
    var startedAt: Date?
    var lastActivityAt: Date?
    var activity: String?
    /// 最後一個工具呼叫的名稱。
    var lastToolName: String?

    static let detailLength = 60
    /// 子代理把結果交回主對話的工具；最後一個工具是它，代表已經做完。
    static let handbackTool = "SubagentHandback"

    mutating func readNewLines() {
        for line in follower.newLines() {
            guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let time = (entry["timestamp"] as? String).flatMap(Date.init(transcriptTimestamp:)) {
                if startedAt == nil { startedAt = time }
                lastActivityAt = time
            }
            if entry["type"] as? String == "assistant",
               let toolUse = TranscriptEntry.blocks(in: entry).last(where: { $0["type"] as? String == "tool_use" }) {
                lastToolName = toolUse["name"] as? String
                activity = Self.summary(of: toolUse)
            }
        }
    }

    /// 例如 `Read App.swift`、`Bash 執行測試`：工具名稱加上最能說明在做什麼的一個參數。
    private static func summary(of toolUse: [String: Any]) -> String {
        let name = toolUse["name"] as? String ?? "工具"
        let input = toolUse["input"] as? [String: Any] ?? [:]
        let candidates: [String?] = [
            input["description"] as? String,
            (input["file_path"] as? String).map { ($0 as NSString).lastPathComponent },
            input["pattern"] as? String,
            input["command"] as? String,
        ]
        guard let detail = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return name }
        let oneLine = detail.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let short = oneLine.count <= detailLength ? oneLine : oneLine.prefix(detailLength) + "…"
        return "\(name) \(short)"
    }
}

/// 對話紀錄一行的共用解析。
private enum TranscriptEntry {
    static func blocks(in entry: [String: Any]) -> [[String: Any]] {
        (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
    }

    static func texts(in entry: [String: Any]) -> [String] {
        blocks(in: entry).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
    }

    /// tool_result 的 content 可能是字串，也可能是文字區塊陣列。
    static func resultText(of block: [String: Any]) -> String {
        if let text = block["content"] as? String { return text }
        let parts = (block["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        return parts.joined(separator: " ")
    }
}

/// 背景工作結束時，Claude Code 放進主對話的 `<task-notification>`。
private struct TaskNotification {
    let toolUseId: String
    let status: String
    let summary: String?

    /// 通知出現在哪個欄位不固定（例如 attachment 的 prompt），所以找遍這一行所有字串。
    static func all(in entry: Any) -> [TaskNotification] {
        strings(in: entry).filter { $0.contains("<task-notification>") }.compactMap(parse)
    }

    private static func parse(_ text: String) -> TaskNotification? {
        guard let id = tag("tool-use-id", in: text), let status = tag("status", in: text) else { return nil }
        return TaskNotification(toolUseId: id, status: status, summary: tag("summary", in: text))
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"),
              let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        let value = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func strings(in value: Any) -> [String] {
        switch value {
        case let text as String: [text]
        case let array as [Any]: array.flatMap(strings)
        case let dictionary as [String: Any]: dictionary.values.flatMap(strings)
        default: []
        }
    }
}
