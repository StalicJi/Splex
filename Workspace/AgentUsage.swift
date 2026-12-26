import Foundation

/// AI CLI 各用量時段的方案限制，顯示在標題列。
///
/// 只讀本機檔案，不連網、不需要憑證：
/// - Claude Code：由 Splex 接上的 statusline 轉接腳本經 `splex usage record-claude` 寫成 `~/.claude/splex-usage.json`，
///   或由使用者自己的 statusline 腳本寫入（把 Claude Code 傳入的 `rate_limits` 存成
///   `{"updated_at": 秒, "rate_limits": {"five_hour": {...}, "seven_day": {...}}}`，欄位見 Claude Code 的 statusline 文件）。
///   每個區間可以另外帶 `observed_at`（秒，該 session transcript 的修改時間），合併時用它分辨新舊，見 `AgentUsageWindow.fresher`。
/// - Codex：Codex CLI 每次回應都在 `~/.codex/sessions/年/月/日/rollout-*.jsonl` 寫一筆含 `rate_limits` 的事件
///   （`primary`、`secondary` 的長度由 `window_minutes` 指定）。這是 Codex 的內部紀錄格式，沒有公開文件，改版時可能要跟著調整。
enum AgentUsageProvider: String, CaseIterable, Sendable {
    case claude, codex

    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

struct AgentUsage: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        static let fiveHourMinutes: Double = 300
        static let weeklyMinutes: Double = 10_080

        let minutes: Double
        let usage: AgentUsageWindow
    }

    static let staleInterval: TimeInterval = 10 * 60
    let provider: AgentUsageProvider
    let windows: [Window]
    /// 數字最後一次更新的時間（快照或紀錄寫入的時間）。
    let updatedAt: Date

    var fiveHour: AgentUsageWindow? { windows.first { $0.minutes == Window.fiveHourMinutes }?.usage }
    var weekly: AgentUsageWindow? { windows.first { $0.minutes == Window.weeklyMinutes }?.usage }

    init(provider: AgentUsageProvider, fiveHour: AgentUsageWindow?, weekly: AgentUsageWindow?, updatedAt: Date) {
        let windows = [
            fiveHour.map { Window(minutes: Window.fiveHourMinutes, usage: $0) },
            weekly.map { Window(minutes: Window.weeklyMinutes, usage: $0) },
        ].compactMap { $0 }
        self.init(provider: provider, windows: windows, updatedAt: updatedAt)
    }

    fileprivate init(provider: AgentUsageProvider, windows: [Window], updatedAt: Date) {
        self.provider = provider
        self.windows = windows.sorted { $0.minutes < $1.minutes }
        self.updatedAt = updatedAt
    }

    func isStale(at now: Date) -> Bool {
        now.timeIntervalSince(updatedAt) > Self.staleInterval
    }

    /// 跟畫面上的數字合併，避免顯示退回比較舊的數字：同時開著好幾個 session 時，
    /// 很久沒對話的那個仍會把自己手上的舊數字寫進快照檔（見 statusline 腳本）。5 小時與每週各自用 `AgentUsageWindow.fresher` 比；
    /// 讀到的數字至少有一個區間被採用才算有更新，否則沿用畫面上的更新時間，太久沒更新時照樣變淡。
    ///
    /// Codex 不逐區間合併：每筆紀錄都列出目前方案的全部區間（Plus 有 5 小時與每週，Pro 只有每週），
    /// 較新的那筆整份採用，換方案後才不會留著前一個方案的區間。
    func keepingFresher(than displayed: AgentUsage?) -> AgentUsage {
        guard let displayed, displayed.provider == provider else { return self }
        if provider == .codex {
            return updatedAt >= displayed.updatedAt ? self : displayed
        }
        let merged = claudeWindows.keepingFresher(than: displayed.claudeWindows)
        return AgentUsage(provider: provider, fiveHour: merged.fiveHour, weekly: merged.weekly, updatedAt: merged.updatedAt)
    }

    private var claudeWindows: AgentUsageWindows {
        AgentUsageWindows(fiveHour: fiveHour, weekly: weekly, updatedAt: updatedAt)
    }
}

enum AgentUsageParser {
    /// Claude Code 快照檔：statusline 傳入的 `rate_limits` 原封不動加上寫入時間。
    static func claude(from data: Data, fileDate: Date) -> AgentUsage? {
        guard let windows = ClaudeUsageSnapshot.decode(data, fileDate: fileDate) else { return nil }
        return AgentUsage(provider: .claude, fiveHour: windows.fiveHour, weekly: windows.weekly, updatedAt: windows.updatedAt)
    }

    /// Codex rollout 紀錄：從檔尾往前找最後一筆有 `rate_limits` 的事件。`primary`／`secondary` 依
    /// `window_minutes` 保留時段長度，沒有分鐘數時照順序當成 5 小時與每週。
    static func codex(fromRolloutTail text: String, fileDate: Date) -> AgentUsage? {
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let limits = findRateLimits(in: object),
                  (limits["limit_id"] as? String ?? "codex") == "codex"
            else { continue }
            let timestamp = (object["timestamp"] as? String).flatMap { ISO8601DateFormatter.withFractionalSeconds.date(from: $0) }
            let observedAt = timestamp ?? fileDate
            let slots = [("primary", AgentUsage.Window.fiveHourMinutes), ("secondary", AgentUsage.Window.weeklyMinutes)]
            let windows = slots.compactMap { key, defaultMinutes -> AgentUsage.Window? in
                guard let raw = limits[key] as? [String: Any],
                      let parsed = window(raw, observedAt: observedAt)
                else { return nil }
                let minutes = raw["window_minutes"] as? Double ?? defaultMinutes
                return AgentUsage.Window(minutes: minutes, usage: parsed)
            }
            guard !windows.isEmpty else { continue }
            return AgentUsage(provider: .codex, windows: windows, updatedAt: observedAt)
        }
        return nil
    }

    /// `rate_limits` 在事件裡的位置不固定（例如 `payload.rate_limits`），往下找第一個。
    private static func findRateLimits(in object: [String: Any]) -> [String: Any]? {
        if let limits = object["rate_limits"] as? [String: Any] { return limits }
        for value in object.values {
            if let nested = value as? [String: Any], let found = findRateLimits(in: nested) { return found }
        }
        return nil
    }

    private static func window(_ raw: [String: Any], observedAt: Date) -> AgentUsageWindow? {
        guard let percent = raw["used_percent"] as? Double else { return nil }
        let resetsAt = (raw["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:))
        return AgentUsageWindow(usedPercent: percent, resetsAt: resetsAt, observedAt: observedAt)
    }
}

/// 狀態列與設定視窗共用的用量來源，讓快照、對話紀錄和 Claude 連線狀態來自同一個家目錄。
struct AgentUsageSource: Sendable {
    let reader: AgentUsageReader
    let claudeConnection: ClaudeUsageConnection

    init(home: URL, cliPath: String) {
        self.init(reader: AgentUsageReader(home: home), claudeConnection: ClaudeUsageConnection(home: home, cliPath: cliPath))
    }

    init(reader: AgentUsageReader, claudeConnection: ClaudeUsageConnection) {
        self.reader = reader
        self.claudeConnection = claudeConnection
    }
}

/// 讀取各家用量的本機檔案。路徑可以注入，測試時指向暫存目錄。
struct AgentUsageReader: Sendable {
    let claudeSnapshot: URL
    let codexSessions: URL
    /// Codex 紀錄只讀檔尾這麼多位元組；最後一筆用量事件一定在最後幾筆裡，不必讀完整份紀錄。
    static let codexTailBytes = 256 * 1024
    /// 最新的幾份紀錄不一定有用量事件（例如剛開的 session），往前最多找這麼多份。
    static let codexRolloutLimit = 30

    static let standard = AgentUsageReader(home: FileManager.default.homeDirectoryForCurrentUser)

    func read(_ provider: AgentUsageProvider) -> AgentUsage? {
        switch provider {
        case .claude:
            guard let data = try? Data(contentsOf: claudeSnapshot) else { return nil }
            return AgentUsageParser.claude(from: data, fileDate: modificationDate(of: claudeSnapshot) ?? Date())
        case .codex:
            for file in codexRolloutsNewestFirst() {
                guard let tail = tailText(of: file),
                      let usage = AgentUsageParser.codex(fromRolloutTail: tail, fileDate: modificationDate(of: file) ?? Date())
                else { continue }
                return usage
            }
            return nil
        }
    }

    /// 目錄是 `年/月/日`：日期由新到舊，同一天裡依修改時間由新到舊，最多 `codexRolloutLimit` 份。
    private func codexRolloutsNewestFirst() -> [URL] {
        let fileManager = FileManager.default
        func children(_ url: URL) -> [URL] {
            ((try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        var rollouts: [URL] = []
        for year in children(codexSessions) {
            for month in children(year) {
                for day in children(month) {
                    rollouts += children(day)
                        .filter { $0.pathExtension == "jsonl" }
                        .sorted { (modificationDate(of: $0) ?? .distantPast) > (modificationDate(of: $1) ?? .distantPast) }
                    if rollouts.count >= Self.codexRolloutLimit { return Array(rollouts.prefix(Self.codexRolloutLimit)) }
                }
            }
        }
        return rollouts
    }

    private func tailText(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(Self.codexTailBytes) ? size - UInt64(Self.codexTailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        // 從中間開始讀時第一行不完整，解析時會被略過。
        return String(decoding: data, as: UTF8.self)
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

private extension AgentUsageReader {
    init(home: URL) {
        self.init(
            claudeSnapshot: home.appendingPathComponent(".claude/splex-usage.json"),
            codexSessions: home.appendingPathComponent(".codex/sessions"))
    }
}

private extension ISO8601DateFormatter {
    nonisolated(unsafe) static let withFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
