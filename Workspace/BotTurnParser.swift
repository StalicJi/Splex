import Foundation

struct BotTurnParser {
    private static let claudeTools: Set<String> = ["Glob", "Grep", "Read", "StructuredOutput"]
    private static let codexForbidden: Set<String> = ["mcp_tool_call", "web_search"]

    private static let incompleteCredential = try! NSRegularExpression(
        pattern: #"""
        (\b(?:authorization|password|passwd|(?:(?:access|refresh)[_-]?)?token|(?:client[_-]?)?secret|api[_-]?key)["']?\h*[:=]\h*)
        (?:"(?:\\.|[^"\\\r\n])*\\?|'(?:\\.|[^'\\\r\n])*\\?)\z
        """#,
        options: [.caseInsensitive, .allowCommentsAndWhitespace])

    private let agent: TaskAgent
    private let schema: BotTurnSchema
    private let lineLimit: Int
    private let totalLimit: Int
    private var totalBytes = 0
    private var errors = Data()
    private var errorsTruncated = false
    private var line = Data()
    private var errorLineLength = 0
    private var receivedClaudeInit = false
    private var succeeded = false
    private var reply: Data?
    private var lastOutputLine: Data?
    private var malformedOutput = false
    private var terminalReason: String?
    private var terminalFailure: String?
    private var eventError: String?
    private(set) var violation: String?

    init(agent: TaskAgent, schema: BotTurnSchema, lineLimit: Int = 16 * 1024 * 1024, totalLimit: Int = 64 * 1024 * 1024) {
        self.agent = agent
        self.schema = schema
        self.lineLimit = lineLimit
        self.totalLimit = totalLimit
    }

    mutating func append(_ data: Data, stderr: Bool) {
        if stderr {
            let remaining = 8 * 1024 - errors.count
            errors.append(data.prefix(remaining))
            errorsTruncated = errorsTruncated || data.count > remaining
        }
        guard violation == nil else { return }
        guard data.count <= totalLimit - totalBytes else {
            violation = "CLI 輸出總量超過上限。"
            return
        }
        totalBytes += data.count
        var start = data.startIndex
        // 每個區塊只找自己的換行，跨區塊的長行累積到結尾再解碼一次。
        while start < data.endIndex, violation == nil {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            let hasNewline = end < data.endIndex
            let length = end - start
            if stderr {
                errorLineLength += length
                if errorLineLength > lineLimit { violation = "CLI 單行輸出超過上限。" }
                if hasNewline { errorLineLength = 0 }
            } else if length > lineLimit - line.count {
                violation = "CLI 單行輸出超過上限。"
            } else {
                line.append(data[start..<end])
                if hasNewline {
                    parseLine()
                    line.removeAll(keepingCapacity: line.count <= 64 * 1024)
                }
            }
            start = hasNewline ? data.index(after: end) : end
        }
    }

    mutating func finish(exitCode: Int32) -> BotTurnResult {
        if violation == nil { parseLine() }
        if let violation { return failure(violation) }
        if let terminalFailure { return failure(terminalFailure) }
        if agent == .claude, !receivedClaudeInit { return failure("Claude 缺少 system/init 事件。") }
        guard exitCode == 0 else { return failure("CLI 結束碼為 \(exitCode)。") }
        guard succeeded else { return failure("CLI 缺少成功的結束事件。") }
        guard let reply, schema.accepts(reply) else { return failure("CLI 回覆不符合指定格式。") }
        return .completed(reply)
    }

    func failure(_ reason: String) -> BotTurnResult {
        // 截到半行可能把憑證的引號或結束標記切掉，只使用保留完整的 stderr 行。
        let end = errorsTruncated ? (errors.lastIndex(of: 10) ?? errors.startIndex) : errors.endIndex
        let standardError = diagnosticLines(String(decoding: errors[..<end], as: UTF8.self))
        let diagnostics = [terminalReason, eventError].compactMap { $0 }.map(diagnosticLines).filter { !$0.isEmpty }
        var details = diagnostics
        if let output = malformedOutput ? lastOutputLine : reply {
            details.append(String(decoding: output, as: UTF8.self))
        } else if diagnostics.isEmpty, standardError.isEmpty, let lastOutputLine {
            details.append(diagnosticLines(String(decoding: lastOutputLine, as: UTF8.self)))
        }
        details.append(standardError)

        let parts = ([reason] + details).map(Self.redactedExcerpt).filter { !$0.isEmpty }
        var remaining = 500 - max(parts.count - 1, 0)
        let excerpts = parts.enumerated().map { index, part in
            let excerpt = part.prefix(remaining / (parts.count - index))
            remaining -= excerpt.count
            return excerpt
        }
        return .failed(excerpts.joined(separator: "\n"))
    }

    private func diagnosticLines(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
        return lines.filter {
            agent != .codex || !$0.contains("Untrusted project-local configuration is disabled")
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func redactedExcerpt(_ text: String) -> String {
        let redacted = WorktreeSetupCredentialRedaction.redact(text)
        // CLI 的 message 可能自己又包了一層跳脫過的 JSON。
        let unescaped = redacted.replacingOccurrences(of: #"\\+(?=["'])"#, with: "", options: .regularExpression)
        let complete = WorktreeSetupCredentialRedaction.redact(unescaped)
        let safe = incompleteCredential.stringByReplacingMatches(
            in: complete, range: NSRange(complete.startIndex..., in: complete), withTemplate: "$1[已遮蔽]")
        return String(safe.prefix(500))
    }

    private mutating func parseLine() {
        guard !line.allSatisfy({ $0 == 13 || $0 == 32 || $0 == 9 }) else { return }
        lastOutputLine = line
        guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = event["type"] as? String else {
            malformedOutput = true
            violation = "CLI 輸出包含不完整或無效的 JSON 事件。"
            return
        }
        switch agent {
        case .claude:
            if type == "system", event["subtype"] as? String == "init" {
                guard let tools = event["tools"] as? [String] else {
                    violation = "Claude 的 system/init 缺少工具清單。"
                    return
                }
                let forbidden = Set(tools).subtracting(Self.claudeTools)
                guard forbidden.isEmpty else {
                    violation = "Claude 使用了未允許的工具 \(forbidden.sorted().joined(separator: ", "))。"
                    return
                }
                receivedClaudeInit = true
            } else if type == "result" {
                terminalReason = Self.diagnostic(in: event)
                guard event["subtype"] as? String == "success", event["is_error"] as? Bool != true else {
                    violation = "Claude 回報失敗。"
                    return
                }
                succeeded = true
                if let structured = event["structured_output"] {
                    reply = try? JSONSerialization.data(withJSONObject: structured, options: [.fragmentsAllowed])
                }
            } else if type == "error" {
                eventError = Self.diagnostic(in: event) ?? eventError
                violation = "Claude 回報錯誤。"
            }
        case .codex:
            let item = event["item"] as? [String: Any]
            let itemType = item?["type"] as? String
            if let forbidden = [type, itemType].compactMap({ $0 }).first(where: Self.codexForbidden.contains) {
                violation = "Codex 使用了未允許的工具 \(forbidden)。"
            } else if type == "turn.failed" {
                terminalReason = Self.diagnostic(in: event)
                terminalFailure = "Codex 回報失敗。"
            } else if type == "error" {
                // 重連通知也走頂層 error，等回合結束與結束碼才能決定結果。
                eventError = Self.diagnostic(in: event) ?? eventError
            } else if type == "turn.completed" {
                terminalReason = Self.diagnostic(in: event)
                if event["is_error"] as? Bool == true || (event["error"] != nil && !(event["error"] is NSNull)) {
                    terminalFailure = "Codex 回報失敗。"
                } else {
                    succeeded = true
                }
            } else if type == "item.completed", itemType == "agent_message" {
                reply = (item?["text"] as? String).map { Data($0.utf8) }
            }
        }
    }

    private static func diagnostic(in event: [String: Any]) -> String? {
        let nested = event["error"] as? [String: Any]
        let errors = event["errors"] as? [String]
        return [nested?["message"], event["message"], errors?.first, event["result"], event["error"]]
            .compactMap { $0 as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(redactedExcerpt)
    }
}
