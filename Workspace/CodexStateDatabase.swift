import Foundation
import SQLite3

/// Codex 的一段對話（thread）。
struct CodexThread: Equatable, Sendable {
    let id: String
    let rolloutPath: String
    let nickname: String?
    let role: String?

    /// 子代理顯示的名稱：「暱稱（角色）」；沒有角色時只有暱稱，都沒有時是「子代理」。
    var displayName: String {
        switch (nickname, role) {
        case let (nickname?, role?): "\(nickname)（\(role)）"
        case let (nickname?, nil): nickname
        default: "子代理"
        }
    }
}

/// 以唯讀方式查詢 Codex 的狀態資料庫 `~/.codex/state_N.sqlite`（codex-cli 0.163.0 的內部格式）。
///
/// 資料庫被鎖住、結構不同或檔案不存在時回傳空陣列，呼叫端當作沒有資訊。
struct CodexStateDatabase: Sendable {
    let home: URL

    /// Codex 的對話時間與程序啟動時間之間的誤差容許值。
    static let clockTolerance: TimeInterval = 2

    init(home: URL) {
        self.home = home
    }

    /// 這個 Codex 程序可能正在用的對話：同目錄、程序啟動後有更新、不是 `codex exec` 或子代理，對話紀錄檔存在。
    func candidateThreads(for process: AgentProcess) -> [CodexThread] {
        let since = Int64((process.startedAt.timeIntervalSince1970 - Self.clockTolerance) * 1000)
        // exec 是非互動的 `codex exec`，subagent 是子代理；都不是使用者在終端機裡的對話。
        // 只選用得到的欄位：暱稱與角色只有子代理需要，少依賴一些欄位，Codex 改結構時比較不會整個查不到。
        let query = """
            SELECT id, rollout_path, NULL, NULL FROM threads
            WHERE cwd = ?1 AND archived = 0 AND COALESCE(updated_at_ms, updated_at * 1000) >= ?2
              AND source <> 'exec' AND source NOT LIKE '{%' AND COALESCE(thread_source, '') <> 'subagent'
            """
        return threads(query: query, bindings: [.text(process.workingDirectory), .integer(since)])
    }

    /// 這段對話派出的子代理，依建立時間排序。
    func childThreads(of parentID: String) -> [CodexThread] {
        let query = """
            SELECT t.id, t.rollout_path, t.agent_nickname, t.agent_role
            FROM thread_spawn_edges e JOIN threads t ON t.id = e.child_thread_id
            WHERE e.parent_thread_id = ?1 ORDER BY COALESCE(t.created_at_ms, 0)
            """
        return threads(query: query, bindings: [.text(parentID)])
    }

    // MARK: - 私有輔助

    private enum Binding {
        case text(String)
        case integer(Int64)
    }

    private func threads(query: String, bindings: [Binding]) -> [CodexThread] {
        guard let database = newestDatabase() else { return [] }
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
        for (index, binding) in bindings.enumerated() {
            let position = Int32(index + 1)
            switch binding {
            case .text(let text): sqlite3_bind_text(statement, position, text, -1, transient)
            case .integer(let value): sqlite3_bind_int64(statement, position, value)
            }
        }

        var threads: [CodexThread] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = Self.text(statement, 0), let path = Self.text(statement, 1),
                  FileManager.default.fileExists(atPath: path) else { continue }
            threads.append(CodexThread(id: id, rolloutPath: path, nickname: Self.text(statement, 2), role: Self.text(statement, 3)))
        }
        return threads
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    /// 資料庫檔名帶著結構版本（`state_5.sqlite`），Codex 升級後版本號會變，取最新的。
    private func newestDatabase() -> URL? {
        let folder = home.appendingPathComponent(".codex")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let latest = names.compactMap { name -> (version: Int, name: String)? in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let version = Int(name.dropFirst("state_".count).dropLast(".sqlite".count)) else { return nil }
            return (version, name)
        }.max { $0.version < $1.version }
        return latest.map { folder.appendingPathComponent($0.name) }
    }
}
