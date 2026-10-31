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

/// 寫在 extension 裡，才保留成員逐一初始化的 init。
extension ProjectCheckSettings {
    /// 每個欄位缺了就用預設值：舊版設定少一個欄位時，不能整組解碼失敗而弄丟已設定的檢查。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ProjectCheckSettings()
        checks = try container.decodeIfPresent([ProjectCheck].self, forKey: .checks) ?? defaults.checks
        runsAutomatically = try container.decodeIfPresent(Bool.self, forKey: .runsAutomatically) ?? defaults.runsAutomatically
        timeoutMinutes = try container.decodeIfPresent(Int.self, forKey: .timeoutMinutes) ?? defaults.timeoutMinutes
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

/// 執行檢查用的 Shell 與指令前面的參數；指令本身接在最後。
struct ShellInvocation: Sendable, Equatable {
    let executable: String
    let argumentsBeforeCommand: [String]

    /// 與任務 agent 終端機相同：`"${SHELL:-/bin/zsh}" -lic <command>`（第 6 節），PATH 等設定才一致。
    static let login: ShellInvocation = {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        return ShellInvocation(executable: shell, argumentsBeforeCommand: ["-lic"])
    }()
}

/// 一次檢查要做的事，在開始執行那一刻由 coordinator 組成，之後改設定不影響這次執行。
struct TaskCheckPlan: Sendable {
    struct Step: Sendable, Equatable {
        let checkID: CheckID
        let name: String
        let command: String
    }

    let worktree: String
    let steps: [Step]
    /// 每個步驟最多執行幾秒。
    let timeout: TimeInterval
    /// 疊在 App 本身的環境變數之上；`InheritedSessionEnvironment` 的控制變數一律移除。
    let environment: [String: String]
    /// 這個任務專用的 log 資料夾；開始前會清掉裡面的 `.log`。
    let logDirectory: URL
    var shell: ShellInvocation = .login
    var maxLogBytes = 20 * 1024 * 1024
    /// 停止與逾時時，SIGTERM 之後等幾秒才送 SIGKILL。
    var terminateGrace: TimeInterval = 5
    /// 主程序結束後最多再讀幾秒輸出。
    var outputDrain: TimeInterval = 1
    /// SIGKILL 之後最多再等幾秒；殺不死的程序（例如卡在不可中斷 I/O）不能讓檢查與合併永遠等。
    var abandonAfterKill: TimeInterval = 5

    static func logFileName(step index: Int, checkID: CheckID) -> String {
        "\(index)-\(checkID.rawValue.uuidString).log"
    }
}

/// 畫面讀檢查狀態的唯一答案（spec 5.1）；任務列、Sidebar、簡報面板、合併 sheet 都讀它，不直接讀 `lastCheck`。
struct TaskCheckStatus: Equatable {
    enum Phase: Equatable {
        /// 沒有設定檢查。
        case none
        case neverRun
        case queued
        /// `step` 是正在執行的步驟索引（從 0 起算）。
        case running(step: Int, of: Int)
        case passed
        /// 第一個失敗或逾時的步驟索引（從 0 起算）。
        case failed(step: Int)
        case couldNotStart(String)
        /// 被停止或 App 結束時中斷；哪一種看 `incompleteReason`。
        case incomplete
    }

    enum IncompleteReason: Equatable {
        /// 使用者停止（結果 `cancelled`）。
        case stopped
        /// App 結束時中斷（結果 `interrupted`，或 App 當掉留下的 `running`）。
        case interrupted
    }

    let phase: Phase
    let isStale: Bool
    let modifiedPaths: [String]
    /// 簡報面板顯示的步驟清單（執行中時含記憶體裡的進度）。
    let steps: [TaskCheckStep]
    let startedAt: Date?
    let finishedAt: Date?
    /// 排隊時是同一個 Project 正在執行檢查的任務；其他狀態為 nil。
    var queuedBehind: TaskID? = nil
    /// phase 為 `.incomplete` 時說明是哪一種；其他狀態為 nil。
    var incompleteReason: IncompleteReason? = nil
}
