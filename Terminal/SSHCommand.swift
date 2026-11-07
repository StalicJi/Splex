import Foundation

enum SSHCommandError: Error, Equatable {
    case empty
    case unbalancedQuotes
    case notInteractive
    case secretTool

    var message: String {
        switch self {
        case .empty: return "請輸入連線目標。"
        case .unbalancedQuotes: return "引號沒有成對。"
        case .notInteractive: return "這不是互動式連線：不能有遠端指令，也不能用 -N、-f 這類選項。"
        case .secretTool: return "參數裡有 sshpass，不能保存。"
        }
    }
}

/// 一條互動式 ssh 連線的參數（不含 argv[0]）。
struct SSHCommand: Codable, Equatable, Hashable, Sendable {
    let arguments: [String]

    /// 連線目標；有 `-l` 且目標沒寫使用者時併成 `user@host`。
    var destination: String {
        guard let scan = Self.scan(arguments) else { return "" }
        guard let login = scan.login, !scan.destination.contains("@") else { return scan.destination }
        return "\(login)@\(scan.destination)"
    }

    /// 送進 Shell 的整行輸入。只在需要時加單引號，讓參數原封不動交給 ssh。
    var launchInput: String {
        (["ssh"] + arguments.map(Self.shellQuoted)).joined(separator: " ") + "\n"
    }

    var displayText: String {
        (["ssh"] + arguments).joined(separator: " ")
    }

    var containsSecretTool: Bool {
        arguments.contains { $0.localizedCaseInsensitiveContains("sshpass") }
    }

    // MARK: - 偵測

    /// 完整 argv（含 argv[0]）是互動式 ssh 連線才回傳。連線目標是空字串（`ssh ''`）不算。
    static func detect(arguments: [String]) -> SSHCommand? {
        guard let program = arguments.first,
              (program as NSString).lastPathComponent == "ssh" else { return nil }
        let rest = Array(arguments.dropFirst())
        guard let scan = scan(rest), scan.isInteractive, !scan.destination.isEmpty else { return nil }
        return SSHCommand(arguments: rest)
    }

    // MARK: - 使用者輸入

    /// 解析使用者輸入的文字；開頭的 `ssh` 可有可無。引號包住的空字串（`""`、`''`）當成沒輸入連線目標。
    static func parse(_ text: String, homeDirectory: String = NSHomeDirectory()) -> Result<SSHCommand, SSHCommandError> {
        guard var tokens = tokenize(text, homeDirectory: homeDirectory) else { return .failure(.unbalancedQuotes) }
        if tokens.first.map({ ($0 as NSString).lastPathComponent == "ssh" }) == true { tokens.removeFirst() }
        guard !tokens.isEmpty, scan(tokens)?.destination.isEmpty != true else { return .failure(.empty) }
        guard let command = detect(arguments: ["ssh"] + tokens) else { return .failure(.notInteractive) }
        guard !command.containsSecretTool else { return .failure(.secretTool) }
        return .success(command)
    }

    // MARK: - 參數掃描

    // 選項字母依本機 man ssh。
    private static let flagsWithoutValue = Set("46AaCfGgKkMNnqsTtVvXxYyZ")
    private static let flagsWithValue = Set("BbcDEeFIiJLlmOoPpQRSWw")
    /// 這些選項會讓 ssh 不開互動 Shell（轉發、查詢、背景、子系統等）。
    private static let nonInteractiveFlags = Set("NfnWOGVQsZ")

    private struct Scan {
        var destination = ""
        var login: String?
        var isInteractive = true
    }

    /// 逐字母掃描：`-fNL` 的 `L` 帶值、`-lNancy` 的 `Nancy` 是 `-l` 的值。
    /// 第一個非選項參數是連線目標，目標之後的非選項參數或 `--` 後的參數是遠端指令。
    /// 遇到未知選項字母或缺值時回傳 nil。
    private static func scan(_ arguments: [String]) -> Scan? {
        var result = Scan()
        var hasDestination = false
        var index = 0

        func acceptPositional(_ value: String) {
            if hasDestination {
                result.isInteractive = false
            } else {
                result.destination = value
                hasDestination = true
            }
        }

        while index < arguments.count {
            let argument = arguments[index]
            index += 1

            if argument == "--" {
                if index < arguments.count { acceptPositional(arguments[index]); index += 1 }
                if index < arguments.count { result.isInteractive = false }
                break
            }
            guard argument.hasPrefix("-"), argument.count > 1 else {
                acceptPositional(argument)
                continue
            }

            let letters = Array(argument.dropFirst())
            var letterIndex = 0
            while letterIndex < letters.count {
                let letter = letters[letterIndex]
                letterIndex += 1
                if flagsWithoutValue.contains(letter) {
                    if nonInteractiveFlags.contains(letter) { result.isInteractive = false }
                } else if flagsWithValue.contains(letter) {
                    var value = String(letters[letterIndex...])
                    if value.isEmpty {
                        guard index < arguments.count else { return nil }
                        value = arguments[index]
                        index += 1
                    }
                    if nonInteractiveFlags.contains(letter) { result.isInteractive = false }
                    if letter == "l" { result.login = value }
                    if letter == "o", !isInteractiveOption(value) { result.isInteractive = false }
                    break
                } else {
                    return nil
                }
            }
        }
        guard hasDestination else { return nil }
        return result
    }

    /// `-o` 的關鍵字不分大小寫，值用 `=` 或空白分隔。
    private static func isInteractiveOption(_ option: String) -> Bool {
        let trimmed = option.trimmingCharacters(in: .whitespaces)
        guard let separator = trimmed.firstIndex(where: { $0 == "=" || $0.isWhitespace }) else {
            return trimmed.lowercased() != "remotecommand"
        }
        let keyword = trimmed[..<separator].lowercased()
        let value = trimmed[trimmed.index(after: separator)...]
            .trimmingCharacters(in: CharacterSet(charactersIn: "= \t\"'")).lowercased()
        switch keyword {
        case "remotecommand": return false
        case "stdinnull", "forkafterauthentication": return value != "yes" && value != "true"
        case "sessiontype": return value == "default"
        default: return true
        }
    }

    // MARK: - 引號

    private static let unquotedSafeCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@%+=:,./_-")

    private static func shellQuoted(_ argument: String) -> String {
        if !argument.isEmpty, argument.allSatisfy({ unquotedSafeCharacters.contains($0) }) { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 以空白分詞，支援單引號、雙引號與反斜線；未加引號且開頭是 `~` 的詞展開成家目錄。引號不成對回傳 nil。
    private static func tokenize(_ text: String, homeDirectory: String) -> [String]? {
        var tokens: [String] = []
        var current = ""
        var hasToken = false
        var startsWithUnquotedTilde = false
        var quote: Character?
        var escaping = false

        func finishToken() {
            guard hasToken else { return }
            if startsWithUnquotedTilde, current == "~" || current.hasPrefix("~/") {
                current = homeDirectory + current.dropFirst()
            }
            tokens.append(current)
            current = ""
            hasToken = false
            startsWithUnquotedTilde = false
        }

        for character in text {
            if escaping {
                current.append(character)
                escaping = false
            } else if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else if character == "\\", activeQuote == "\"" {
                    escaping = true
                } else {
                    current.append(character)
                }
            } else if character == "'" || character == "\"" {
                quote = character
                hasToken = true
            } else if character == "\\" {
                escaping = true
                hasToken = true
            } else if character.isWhitespace {
                finishToken()
            } else {
                if !hasToken { startsWithUnquotedTilde = character == "~" }
                hasToken = true
                current.append(character)
            }
        }
        guard quote == nil, !escaping else { return nil }
        finishToken()
        return tokens
    }
}
