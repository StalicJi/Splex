import Foundation

enum CheckIDTag {}
typealias CheckID = TypedID<CheckIDTag>

/// Project 的一項檢查。
struct ProjectCheck: Codable, Equatable, Sendable, Identifiable {
    let id: CheckID
    var name: String
    var command: String
}

/// 三個欄位總是一起出現、一起編輯，包成一個型別。
struct ProjectCheckSettings: Codable, Equatable, Sendable {
    var checks: [ProjectCheck] = []
    /// 「回答完成時自動執行」。關掉時仍可手動執行。
    var runsAutomatically = true
    /// 每項最多執行幾分鐘，1～120。
    var timeoutMinutes = 15

    static let timeoutRange = 1...120

    var hasChecks: Bool { !checks.isEmpty }

    enum Problem: Error, Equatable {
        /// 第幾列（從 1 起算）的指令是空白。
        case emptyCommand(row: Int)
        case invalidTimeout
    }

    /// 儲存前的整理與檢查：名稱與指令去掉前後空白，空白名稱改成「檢查 N」。
    func validated() -> Result<ProjectCheckSettings, Problem> {
        guard Self.timeoutRange.contains(timeoutMinutes) else { return .failure(.invalidTimeout) }
        var cleaned = self
        for (index, check) in checks.enumerated() {
            let command = check.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { return .failure(.emptyCommand(row: index + 1)) }
            let name = check.name.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned.checks[index].name = name.isEmpty ? "檢查 \(index + 1)" : name
            cleaned.checks[index].command = command
        }
        return .success(cleaned)
    }
}

struct TaskCheckRun: Codable, Equatable, Sendable {
    /// 開始與結束時 worktree 內容的指紋；算不出來時為 nil。
    let startFingerprint: String?
    var endFingerprint: String?
    let startedAt: Date
    var finishedAt: Date?
    /// 開始時從 Project 設定複製名稱與指令，之後改設定不影響這筆紀錄。
    var steps: [TaskCheckStep]
    var outcome: TaskCheckOutcome
    /// 檢查自己改到或新增、且沒被 .gitignore 忽略的檔案（第 5.5 節）；空陣列表示沒有。
    var modifiedPaths: [String] = []
}

enum TaskCheckOutcome: Codable, Equatable, Sendable {
    case running
    case passed
    /// 第一個失敗或逾時的步驟索引。
    case failed(step: Int)
    /// 使用者按了停止。
    case cancelled
    /// 執行中 App 結束或當掉。
    case interrupted
    /// 沒有跑任何步驟（Shell 無法啟動、worktree 不見）。
    case couldNotStart(reason: String)
}

struct TaskCheckStep: Codable, Equatable, Sendable {
    let checkID: CheckID
    let name: String
    let command: String
    var state: StepState
    var duration: TimeInterval?
    /// 輸出最後 40 行，上限 8 KB，已經過 `ReviewFeedbackPrompt` 的 `sanitized`（去掉所有 C0 控制字元與 ANSI）。
    var outputTail: String = ""

    enum StepState: Codable, Equatable, Sendable {
        case pending, running, passed
        /// 被訊號結束時記為 128＋訊號編號（與 Shell 慣例相同）。
        case failed(exitCode: Int32)
        case timedOut
        /// 前面的步驟失敗或逾時，沒有執行。
        case skipped
    }
}
