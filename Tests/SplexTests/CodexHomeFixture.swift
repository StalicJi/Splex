import Foundation

/// 暫存的家目錄，照 codex-cli 0.163.0 的格式寫出 `~/.codex/state_N.sqlite` 與對話紀錄（rollout）。
struct CodexHomeFixture {
    let home: URL
    let databaseVersion: Int

    init(databaseVersion: Int = 5) throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("SplexCodexHome #?%-\(UUID().uuidString)")
        self.databaseVersion = databaseVersion
        try FileManager.default.createDirectory(at: sessionsFolder, withIntermediateDirectories: true)
        try sqlite("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT NOT NULL, created_at_ms INTEGER,
              updated_at INTEGER NOT NULL, updated_at_ms INTEGER, source TEXT NOT NULL, cwd TEXT NOT NULL,
              archived INTEGER NOT NULL DEFAULT 0, thread_source TEXT, agent_nickname TEXT, agent_role TEXT, originator TEXT);
            CREATE TABLE thread_spawn_edges (parent_thread_id TEXT NOT NULL, child_thread_id TEXT NOT NULL, status TEXT NOT NULL);
            """)
    }

    /// 回傳這個 thread 的 rollout 路徑（已建立空檔）。
    @discardableResult
    func addThread(id: String, cwd: String, source: String = "cli", threadSource: String? = "user", originator: String? = "codex-tui",
                   createdAt: Date, updatedAt: Date, nickname: String? = nil, role: String? = nil) throws -> URL {
        let rollout = sessionsFolder.appendingPathComponent("rollout-\(id).jsonl")
        FileManager.default.createFile(atPath: rollout.path, contents: nil)
        let created = Int64(createdAt.timeIntervalSince1970 * 1000)
        let updated = Int64(updatedAt.timeIntervalSince1970 * 1000)
        try sqlite("""
            INSERT INTO threads
              (id, rollout_path, created_at_ms, updated_at, updated_at_ms, source, cwd, archived, thread_source,
               agent_nickname, agent_role, originator)
            VALUES ('\(id)', '\(rollout.path)', \(created), \(updated / 1000), \(updated), '\(source)',
              '\(cwd)', 0, \(Self.literal(threadSource)), \(Self.literal(nickname)), \(Self.literal(role)), \(Self.literal(originator)));
            """)
        return rollout
    }

    func addSpawnEdge(parent: String, child: String) throws {
        try sqlite("INSERT INTO thread_spawn_edges VALUES ('\(parent)', '\(child)', 'open');")
    }

    /// 執行任意 SQL（測試資料庫壞掉、升版等情境）。
    func sqlite(_ sql: String, version: Int? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [databaseURL(version: version).path, sql]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func databaseURL(version: Int? = nil) -> URL {
        home.appendingPathComponent(".codex/state_\(version ?? databaseVersion).sqlite")
    }

    func checkpointAndRemoveWALSidecars() throws {
        try sqlite("PRAGMA wal_checkpoint(TRUNCATE);")
        for suffix in ["-wal", "-shm"] {
            let path = databaseURL().path + suffix
            // 系統的 sqlite3 關閉後可能仍保留輔助檔，先 checkpoint 再模擬 Codex 移除它們。
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
        }
    }

    func writeCorruptDatabase(version: Int) throws {
        try Data("這不是 SQLite 資料庫".utf8).write(to: databaseURL(version: version), options: .atomic)
    }

    func appendRollout(_ url: URL, _ lines: [String]) throws {
        guard !lines.isEmpty else { return }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
    }

    // MARK: - rollout 的一行

    static func taskStarted(at: String) -> String {
        line(at: at, type: "event_msg", payload: ["type": "task_started", "turn_id": "t"])
    }

    static func taskComplete(at: String, lastMessage: String?) -> String {
        var payload: [String: Any] = ["type": "task_complete", "turn_id": "t"]
        payload["last_agent_message"] = lastMessage ?? NSNull()
        return line(at: at, type: "event_msg", payload: payload)
    }

    /// 使用者按 Esc 中斷一輪時，Codex 寫的是 turn_aborted，不是 task_complete。
    static func turnAborted(at: String) -> String {
        line(at: at, type: "event_msg", payload: ["type": "turn_aborted", "reason": "interrupted"])
    }

    /// `codex resume` 接回閒置的對話時，啟動當下會寫這一行；它不是這一輪的進度。
    static func threadSettingsApplied(at: String) -> String {
        line(at: at, type: "event_msg", payload: ["type": "thread_settings_applied", "thread_id": "th"])
    }

    static func toolCall(_ name: String, at: String) -> String {
        line(at: at, type: "response_item", payload: ["type": "function_call", "name": name, "arguments": "{}", "call_id": "c"])
    }

    // MARK: - 私有輔助

    private var sessionsFolder: URL { home.appendingPathComponent(".codex/sessions") }

    private static func line(at: String, type: String, payload: [String: Any]) -> String {
        // JSONSerialization 一定能處理這些字典；失敗表示測試本身寫錯。
        let object: [String: Any] = ["timestamp": at, "type": type, "payload": payload]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private static func literal(_ value: String?) -> String {
        value.map { "'\($0)'" } ?? "NULL"
    }
}
