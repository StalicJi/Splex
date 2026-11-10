import Foundation

/// 長指令提示的設定：開關與門檻秒數。
struct CommandFinishRule: Equatable, Sendable {
    var isEnabled: Bool
    var minimumDuration: TimeInterval

    static let secondsRange = 5...3600
    static let `default` = CommandFinishRule(isEnabled: true, minimumDuration: 10)
}

/// 指令結束的分類。
enum CommandOutcome: Equatable {
    case succeeded
    case failed
    case stoppedByUser

    /// 130（SIGINT，Ctrl-C）、143（SIGTERM）、145（SIGSTOP）、146（SIGTSTP，Ctrl-Z）是使用者自己停的或暫停，
    /// 暫停不是結束，不當成失敗提示（見 spec 第 3 節 #9）。
    init(exitCode: Int?) {
        switch exitCode {
        case nil, 0: self = .succeeded
        case 130, 143, 145, 146: self = .stoppedByUser
        default: self = .failed
        }
    }
}

/// 一筆結束的指令：結果加上整理過的指令文字（沒記到時為 nil）。
struct CommandCompletion: Equatable {
    let result: CommandResult
    let commandText: String?

    private static let maximumTextLength = 80

    var outcome: CommandOutcome { CommandOutcome(exitCode: result.exitCode) }

    var status: SessionStatus { outcome == .failed ? .failed : .waiting }

    /// stoppedByUser 不會顯示到畫面：CommandFinishTracker 已先丟掉這種結果。
    var summary: String {
        let elapsed = ElapsedText.format(seconds: result.duration)
        let headline: String
        if outcome == .failed, let exitCode = result.exitCode {
            headline = "指令失敗（結束碼 \(exitCode)，\(elapsed)）"
        } else {
            headline = "指令完成（\(elapsed)）"
        }
        guard let commandText else { return headline }
        return "\(headline)：\(commandText)"
    }

    /// 把前景程序的原始 argv 整理成單行顯示文字：略過開頭的直譯器、絕對路徑只留檔名、
    /// 空白與控制字元合併成一個空白（參數可能是整份多行腳本），過長就截斷（選單不換行，太長會撐寬）。
    static func commandText(from arguments: [String]) -> String? {
        var parts = arguments.filter { !$0.isEmpty }
        while parts.count > 1, ProcessArguments.isInterpreter(parts[0]), !parts[1].hasPrefix("-") {
            parts.removeFirst()
        }
        if let first = parts.first, first.hasPrefix("/") {
            parts[0] = (first as NSString).lastPathComponent
        }
        let words = parts.joined(separator: " ")
            .split(whereSeparator: isSeparator)
            .map(String.init)
        guard !words.isEmpty else { return nil }
        let joined = words.joined(separator: " ")
        guard joined.count > maximumTextLength else { return joined }
        return String(joined.prefix(maximumTextLength - 1)) + "…"
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || character.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

/// 判斷「該不該提示一筆結束的指令」的規則引擎：記住每個窗格最後看到的前景指令，
/// 指令結束事件到達時，依序套用門檻、使用者中斷、互動式 ssh 等規則（見 spec 4.1）。
struct CommandFinishTracker {
    private struct Record {
        let arguments: [String]
        let sampledAt: TimeInterval
    }

    /// 取樣時間可以比指令起點早的容許誤差（秒）。
    private static let sampleTolerance: TimeInterval = 0.5

    private let uptime: () -> TimeInterval
    private var records: [SessionID: Record] = [:]

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    /// 記下前景程序的 argv；互動式 Shell 代表回到提示字元，不覆蓋上一筆指令。
    mutating func observe(_ sessionID: SessionID, arguments: [String]?) {
        guard let arguments, !arguments.isEmpty, !ProcessArguments.isInteractiveShell(arguments) else { return }
        records[sessionID] = Record(arguments: arguments, sampledAt: uptime())
    }

    mutating func finish(
        _ sessionID: SessionID,
        result: CommandResult,
        foreground: [String]?,
        rule: CommandFinishRule
    ) -> CommandCompletion? {
        // 事件來自前景程式內部（例如 ssh 裡的遠端 Shell）而非本窗格的 Shell：丟掉，且不動紀錄。
        if let foreground, !ProcessArguments.isInteractiveShell(foreground) { return nil }

        let record = records.removeValue(forKey: sessionID)
        guard rule.isEnabled, result.duration >= rule.minimumDuration else { return nil }
        guard CommandOutcome(exitCode: result.exitCode) != .stoppedByUser else { return nil }

        // 紀錄的取樣時間早於指令起點，代表是更早之前的指令，不能拿來命名這一筆。
        let commandStart = uptime() - result.duration - Self.sampleTolerance
        let matchedRecord = record.flatMap { $0.sampledAt >= commandStart ? $0 : nil }

        // 互動式 ssh 結束只是登出遠端，不是長指令完成。
        if let matchedRecord, SSHCommand.detect(arguments: matchedRecord.arguments) != nil { return nil }

        return CommandCompletion(
            result: result,
            commandText: matchedRecord.flatMap { CommandCompletion.commandText(from: $0.arguments) }
        )
    }

    mutating func retain(where isKept: (SessionID) -> Bool) {
        records = records.filter { isKept($0.key) }
    }
}
