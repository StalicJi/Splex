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

    /// 130（Ctrl-C）、143（SIGTERM）、145（SIGTSTP）、146（SIGCONT）是使用者自己停的或暫停，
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
