import Foundation

/// 建立任務 worktree 後要執行的初始化設定（例如安裝相依套件）。
struct WorktreeSetup: Codable, Equatable, Sendable {
    var command: String
    /// 初始化最多執行幾分鐘，1～30。
    var timeoutMinutes: Int = 5

    static let timeoutRange = 1...30

    enum Problem: Error, Equatable {
        case emptyCommand
        case invalidTimeout
    }

    /// 儲存前的整理與檢查：指令去掉前後空白。
    func validated() -> Result<WorktreeSetup, Problem> {
        guard Self.timeoutRange.contains(timeoutMinutes) else { return .failure(.invalidTimeout) }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyCommand) }
        var cleaned = self
        cleaned.command = trimmed
        return .success(cleaned)
    }
}

/// 任務開發伺服器的 port 分配（`SPLEX_TASK_PORT`）。
enum TaskPort {
    static let first = 4100
    static let stride = 10
    static let last = 4990

    /// 取第一個沒被占用的 port；全部用完回傳 nil。
    static func next(excluding used: Set<Int>) -> Int? {
        Swift.stride(from: first, through: last, by: stride).first { !used.contains($0) }
    }
}
