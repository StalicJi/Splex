import Darwin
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
struct CodexStateDatabase: Sendable {
    enum ReadFailure: Error, Equatable, Sendable {
        case sqlite(databaseName: String, code: Int32)
        case directory(message: String)
    }

    let home: URL
    private let willOpen: (@Sendable (_ immutable: Bool) -> Void)?

    /// Codex 的對話時間與程序啟動時間之間的誤差容許值。
    static let clockTolerance: TimeInterval = 2

    init(home: URL, willOpen: (@Sendable (_ immutable: Bool) -> Void)? = nil) {
        self.home = home
        self.willOpen = willOpen
    }

    /// 這個 Codex 程序可能正在用的主對話：同目錄、程序啟動後有更新、對話紀錄檔存在，依最後更新時間由新到舊排序。
    func candidateThreads(for process: AgentProcess) -> Result<[CodexThread], ReadFailure> {
        let since = Int64((process.startedAt.timeIntervalSince1970 - Self.clockTolerance) * 1000)
        // exec、子代理、旁聊與 Claude Code 外掛都不是使用者在終端機裡的主對話。
        // 只選用得到的欄位：暱稱與角色只有子代理需要，少依賴一些欄位，Codex 改結構時比較不會整個查不到。
        let baseQuery = """
            SELECT id, rollout_path, NULL, NULL FROM threads
            WHERE cwd = ?1 AND archived = 0 AND COALESCE(updated_at_ms, updated_at * 1000) >= ?2
              AND source <> 'exec' AND source NOT LIKE '{%' AND COALESCE(thread_source, '') NOT IN ('subagent', 'tui_side_chat')
            """
        let order = " ORDER BY COALESCE(updated_at_ms, updated_at * 1000) DESC"
        let query = baseQuery + " AND (originator = 'codex-tui' OR originator IS NULL)" + order
        // 舊版資料庫沒有 originator 欄位，只有 prepare 回報缺少該欄位時才用舊查詢。
        return threads(query: query, bindings: [.text(process.workingDirectory), .integer(since)], fallbackQuery: baseQuery + order)
    }

    /// 這段對話派出的子代理，依建立時間排序。
    func childThreads(of parentID: String) -> Result<[CodexThread], ReadFailure> {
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

    private func threads(
        query: String, bindings: [Binding], fallbackQuery: String? = nil
    ) -> Result<[CodexThread], ReadFailure> {
        let database: URL
        do {
            guard let newest = try newestDatabase() else { return .success([]) }
            database = newest
        } catch {
            return .failure(.directory(message: error.localizedDescription))
        }
        // WAL 已消失時先讀檔頭，讓 WAL 資料庫直接走 immutable，避免一般開啟失敗寫入系統日誌。
        if walIsMissing(for: database), hasWALHeader(database) {
            return readThreads(at: database, query: query, bindings: bindings, fallbackQuery: fallbackQuery, immutable: true)
        }
        let result = readThreads(at: database, query: query, bindings: bindings, fallbackQuery: fallbackQuery)
        // WAL 也可能在預檢後消失。確認已消失才重試，以免略過正常連線的鎖定與變更偵測。
        guard case .failure(.sqlite(_, let code)) = result, (code & 0xFF) == SQLITE_CANTOPEN,
              walIsMissing(for: database) else { return result }
        return readThreads(at: database, query: query, bindings: bindings, fallbackQuery: fallbackQuery, immutable: true)
    }

    private func walIsMissing(for database: URL) -> Bool {
        var info = stat()
        return lstat(database.path + "-wal", &info) == -1 && errno == ENOENT
    }

    private func hasWALHeader(_ database: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: database) else { return false }
        defer { try? file.close() }
        // 檔頭的寫入與讀取格式版本各佔一個位元組，兩者為 2 表示 WAL。
        guard let header = try? file.read(upToCount: 20), header.count == 20 else { return false }
        return header[18] == 2 && header[19] == 2
    }

    private func readThreads(
        at database: URL, query: String, bindings: [Binding], fallbackQuery: String?, immutable: Bool = false
    ) -> Result<[CodexThread], ReadFailure> {
        var handle: OpaquePointer?
        func failure(_ code: Int32) -> Result<[CodexThread], ReadFailure> {
            let extendedCode = sqlite3_extended_errcode(handle)
            let reportedCode = (extendedCode & 0xFF) == (code & 0xFF) ? extendedCode : code
            return .failure(.sqlite(databaseName: database.lastPathComponent, code: reportedCode))
        }
        defer { sqlite3_close(handle) }
        let path = immutable ? database.absoluteString + "?immutable=1" : database.path
        let flags = immutable ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI : SQLITE_OPEN_READONLY
        willOpen?(immutable)
        let openCode = sqlite3_open_v2(path, &handle, flags, nil)
        guard openCode == SQLITE_OK else { return failure(openCode) }
        sqlite3_busy_timeout(handle, 200)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        var prepareCode = sqlite3_prepare_v2(handle, query, -1, &statement, nil)
        if prepareCode == SQLITE_ERROR, let fallbackQuery,
           String(cString: sqlite3_errmsg(handle)).hasPrefix("no such column: originator") {
            sqlite3_finalize(statement)
            statement = nil
            prepareCode = sqlite3_prepare_v2(handle, fallbackQuery, -1, &statement, nil)
        }
        guard prepareCode == SQLITE_OK else { return failure(prepareCode) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, binding) in bindings.enumerated() {
            let position = Int32(index + 1)
            let code = switch binding {
            case .text(let text): sqlite3_bind_text(statement, position, text, -1, transient)
            case .integer(let value): sqlite3_bind_int64(statement, position, value)
            }
            guard code == SQLITE_OK else { return failure(code) }
        }

        var threads: [CodexThread] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return .success(threads) }
            guard code == SQLITE_ROW else { return failure(code) }
            guard let id = Self.text(statement, 0), let path = Self.text(statement, 1),
                  FileManager.default.fileExists(atPath: path) else { continue }
            threads.append(CodexThread(id: id, rolloutPath: path, nickname: Self.text(statement, 2), role: Self.text(statement, 3)))
        }
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    /// 資料庫檔名帶著結構版本（`state_5.sqlite`），Codex 升級後版本號會變，取最新的。
    private func newestDatabase() throws -> URL? {
        let folder = home.appendingPathComponent(".codex")
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
        let latest = names.compactMap { name -> (version: Int, name: String)? in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let version = Int(name.dropFirst("state_".count).dropLast(".sqlite".count)) else { return nil }
            return (version, name)
        }.max { $0.version < $1.version }
        return latest.map { folder.appendingPathComponent($0.name) }
    }
}
