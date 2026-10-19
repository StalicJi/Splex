import Foundation
import SQLite3

/// 執行中的 AI CLI 程序，用來對應它目前的對話。
struct AgentProcess: Equatable, Sendable {
    let pid: Int32
    let startedAt: Date
    let workingDirectory: String

    /// 讀不到程序資訊（已結束、權限不足）時回傳 nil。
    static func inspect(pid: Int32) -> AgentProcess? {
        guard let startedAt = ProcessDetails.startDate(pid: pid),
              let directory = ProcessDetails.workingDirectory(pid: pid) else { return nil }
        return AgentProcess(pid: pid, startedAt: startedAt, workingDirectory: directory)
    }
}

/// 找出 AI CLI 程序目前的對話，讓重新開啟 App 時能接回。
///
/// 讀的是各 CLI 自己寫在家目錄的狀態檔，不是公開介面：讀不到、對不上，或對話還沒有任何內容時回傳 nil，
/// 重開後就是一般 Shell，不會接到別的對話。
/// - Claude Code：`~/.claude/sessions/<pid>.json` 記著 sessionId；對話檔是 `~/.claude/projects/*/<id>.jsonl`。
/// - Copilot：`~/.copilot/session-state/<id>/inuse.<pid>.lock`；送出過訊息才有 `events.jsonl`。
/// - Codex：對話由背景的 app-server daemon 寫入，用 pid 對不上；改從 `~/.codex/state_N.sqlite` 找同一個目錄、
///   程序啟動後有更新的對話。只有一段時接回；有好幾段分不出來時回傳不帶 id 的對話，接回時開 Codex 的選單。
struct AgentConversationLocator: Sendable {
    var homeDirectory = FileManager.default.homeDirectoryForCurrentUser

    /// Codex 的對話時間與程序啟動時間之間的誤差容許值。
    static let codexClockTolerance: TimeInterval = 2

    func conversation(of agent: CodingAgent, in process: AgentProcess) -> AgentConversation? {
        let id: String?? = switch agent {
        case .claude: claudeConversation(pid: process.pid).map { .some($0) }
        case .copilot: copilotConversation(pid: process.pid).map { .some($0) }
        case .codex: codexConversation(in: process)
        }
        return id.map { AgentConversation(agent: agent, id: $0) }
    }

    // MARK: - Claude Code

    private func claudeConversation(pid: Int32) -> String? {
        struct Registration: Decodable { let sessionId: String }
        let file = home(".claude/sessions/\(pid).json")
        guard let data = try? Data(contentsOf: file),
              let id = (try? JSONDecoder().decode(Registration.self, from: data))?.sessionId else { return nil }
        let projects = home(".claude/projects")
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        let hasTranscript = folders.contains { folder in
            FileManager.default.fileExists(atPath: projects.appendingPathComponent(folder).appendingPathComponent("\(id).jsonl").path)
        }
        return hasTranscript ? id : nil
    }

    // MARK: - Copilot

    private func copilotConversation(pid: Int32) -> String? {
        let states = home(".copilot/session-state")
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: states.path)) ?? []
        return ids.first { id in
            let folder = states.appendingPathComponent(id)
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent("inuse.\(pid).lock").path)
                && FileManager.default.fileExists(atPath: folder.appendingPathComponent("events.jsonl").path)
        }
    }

    // MARK: - Codex

    /// nil：沒有可以接回的對話；.some(nil)：有好幾段分不出來。
    private func codexConversation(in process: AgentProcess) -> String?? {
        guard let database = codexStateDatabase() else { return nil }
        let since = Int64((process.startedAt.timeIntervalSince1970 - Self.codexClockTolerance) * 1000)
        // exec 是非互動的 `codex exec`，subagent 是子代理；都不是使用者在終端機裡的對話。
        let query = """
            SELECT id, rollout_path FROM threads
            WHERE cwd = ?1 AND archived = 0 AND COALESCE(updated_at_ms, updated_at * 1000) >= ?2
              AND source <> 'exec' AND source NOT LIKE '{%' AND COALESCE(thread_source, '') <> 'subagent'
            """
        let rows = SQLiteReader.rows(in: database, query: query, text: process.workingDirectory, integer: since)
        let candidates = rows.filter { FileManager.default.fileExists(atPath: $0.rolloutPath) }
        switch candidates.count {
        case 0: return nil
        case 1: return .some(candidates[0].id)
        default: return .some(nil)
        }
    }

    /// 資料庫檔名帶著結構版本（`state_5.sqlite`），Codex 升級後版本號會變，取最新的。
    private func codexStateDatabase() -> URL? {
        let folder = home(".codex")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let latest = names.compactMap { name -> (version: Int, name: String)? in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let version = Int(name.dropFirst("state_".count).dropLast(".sqlite".count)) else { return nil }
            return (version, name)
        }.max { $0.version < $1.version }
        return latest.map { folder.appendingPathComponent($0.name) }
    }

    private func home(_ path: String) -> URL {
        homeDirectory.appendingPathComponent(path)
    }
}

/// 以唯讀方式查詢 Codex 的狀態資料庫。
private enum SQLiteReader {
    struct Thread {
        let id: String
        let rolloutPath: String
    }

    /// 查詢失敗（檔案不存在、結構不同、被鎖住）時回傳空陣列。
    static func rows(in database: URL, query: String, text: String, integer: Int64) -> [Thread] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return []
        }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 200)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, text, -1, transient)
        sqlite3_bind_int64(statement, 2, integer)

        var threads: [Thread] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let path = sqlite3_column_text(statement, 1) else { continue }
            threads.append(Thread(id: String(cString: id), rolloutPath: String(cString: path)))
        }
        return threads
    }
}

extension AgentConversation {
    static let resumeEnvironmentKey = "SPLEX_RESUME_CONVERSATION"

    /// 重新開啟 App 時窗格的第一個指令：接回對話，AI CLI 結束後回到一般 Shell。
    /// 對話 ID 用環境變數傳入，不拼進指令字串；用 `-i` 啟動，使用者為 CLI 設的 alias 也會生效。
    ///
    /// 開頭不能寫 `exec`：Ghostty 在 macOS 會把指令包成 `bash -c "exec -l <指令>"`，
    /// 再加一個 `exec` 會變成去執行名為 exec 的程式而失敗（`exec: exec: not found`）。
    var resumeLaunch: SessionLaunch {
        let resume = switch (agent, id) {
        case (.claude, .some): #"claude --resume "$SPLEX_RESUME_CONVERSATION""#
        case (.claude, nil): "claude --resume"
        case (.copilot, .some): #"copilot --resume "$SPLEX_RESUME_CONVERSATION""#
        case (.copilot, nil): "copilot --resume"
        case (.codex, .some): #"codex resume "$SPLEX_RESUME_CONVERSATION""#
        case (.codex, nil): "codex resume"
        }
        let command = #""${SHELL:-/bin/zsh}" -lic '\#(resume); unset SPLEX_RESUME_CONVERSATION; exec "${SHELL:-/bin/zsh}" -l'"#
        return SessionLaunch(command: command, environment: id.map { [Self.resumeEnvironmentKey: $0] } ?? [:])
    }
}
