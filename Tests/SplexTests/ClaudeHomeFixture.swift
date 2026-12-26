import Foundation

/// 暫存的家目錄，照 Claude Code 2.1.303 的格式寫出登記檔、對話紀錄與子代理紀錄。
struct ClaudeHomeFixture {
    let home: URL
    /// 對話紀錄所在的 projects 子資料夾（Claude Code 用工作目錄轉成的名稱，這裡固定）。
    static let projectFolder = "-w"

    init(
        home: URL = FileManager.default.temporaryDirectory.appendingPathComponent("SplexClaudeHome-\(UUID().uuidString)")
    ) throws {
        self.home = home
        try FileManager.default.createDirectory(at: sessionsFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectFolder, withIntermediateDirectories: true)
    }

    /// `startedAt`：Claude Code 程序啟動的時間（毫秒）；nil 時不寫這個欄位。
    /// `parkedJobId`／`jobId`：對話停放成背景 job 時，前景程序寫前者、背景 job 程序寫後者（2.1.319）；nil 時不寫。
    func register(pid: Int32, sessionId: String, status: String?, waitingFor: String? = nil,
                  statusUpdatedAt: Double = 1_792_000_000_000, startedAt: Double? = nil,
                  parkedJobId: String? = nil, jobId: String? = nil) throws {
        var registration: [String: Any] = ["pid": pid, "sessionId": sessionId, "cwd": "/w", "updatedAt": statusUpdatedAt]
        if let startedAt { registration["startedAt"] = startedAt }
        if let parkedJobId { registration["parkedJobId"] = parkedJobId }
        if let jobId {
            registration["jobId"] = jobId
            registration["kind"] = "bg"
        }
        if let status {
            registration["status"] = status
            registration["statusUpdatedAt"] = statusUpdatedAt
        }
        if let waitingFor { registration["waitingFor"] = waitingFor }
        try JSONSerialization.data(withJSONObject: registration).write(to: sessionsFolder.appendingPathComponent("\(pid).json"))
    }

    func unregister(pid: Int32) throws {
        try FileManager.default.removeItem(at: sessionsFolder.appendingPathComponent("\(pid).json"))
    }

    /// 附加到 `projects/-w/<id>.jsonl`；檔案不存在時建立。
    func appendTranscript(sessionId: String, _ lines: [String]) throws {
        try append(lines, to: projectFolder.appendingPathComponent("\(sessionId).jsonl"))
    }

    func addSubagent(sessionId: String, id: String, description: String, toolUseId: String,
                     finished: Bool, lines: [String]) throws {
        let folder = projectFolder.appendingPathComponent(sessionId).appendingPathComponent("subagents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let meta: [String: Any] = ["agentType": "general-purpose", "description": description,
                                   "toolUseId": toolUseId, "finished": finished]
        try JSONSerialization.data(withJSONObject: meta).write(to: folder.appendingPathComponent("agent-\(id).meta.json"))
        try append(lines, to: folder.appendingPathComponent("agent-\(id).jsonl"))
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: - 紀錄的一行

    static func assistantText(_ text: String, at: String = "2026-10-19T10:00:00.000Z") -> String {
        line(["type": "assistant", "timestamp": at,
              "message": ["role": "assistant", "content": [["type": "text", "text": text]]]])
    }

    static func toolUse(_ name: String, input: [String: String], id: String = "t0",
                        at: String = "2026-10-19T10:00:00.000Z") -> String {
        line(["type": "assistant", "timestamp": at,
              "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
    }

    /// 使用者送出的一則訊息（新的一輪）。
    static func userPrompt(_ text: String) -> String {
        line(["type": "user", "timestamp": "2026-10-19T10:00:00.000Z", "message": ["role": "user", "content": text]])
    }

    static func toolResult(for toolUseId: String, isError: Bool, text: String) -> String {
        line(["type": "user", "timestamp": "2026-10-19T10:00:00.000Z",
              "message": ["role": "user", "content": [
                  ["type": "tool_result", "tool_use_id": toolUseId, "is_error": isError,
                   "content": [["type": "text", "text": text]]],
              ]]])
    }

    /// 背景子代理結束時，Claude Code 放進主對話的通知。
    static func taskNotification(toolUseId: String, status: String, summary: String) -> String {
        let prompt = """
            <task-notification>
            <task-id>x</task-id>
            <tool-use-id>\(toolUseId)</tool-use-id>
            <status>\(status)</status>
            <summary>\(summary)</summary>
            </task-notification>
            """
        return line(["type": "attachment", "timestamp": "2026-10-19T10:00:00.000Z",
                     "attachment": ["type": "queued_command", "prompt": prompt]])
    }

    // MARK: - 私有輔助

    private var sessionsFolder: URL { home.appendingPathComponent(".claude/sessions") }
    private var projectFolder: URL { home.appendingPathComponent(".claude/projects/\(Self.projectFolder)") }

    private static func line(_ object: [String: Any]) -> String {
        // JSONSerialization 一定能處理這些字典；失敗表示測試本身寫錯。
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func append(_ lines: [String], to file: URL) throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        guard !lines.isEmpty else { return }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}
