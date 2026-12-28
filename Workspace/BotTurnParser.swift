import Foundation

struct BotTurnParser {
    private static let claudeTools: Set<String> = ["Glob", "Grep", "Read", "StructuredOutput"]
    private static let codexForbidden: Set<String> = ["mcp_tool_call", "web_search"]

    private let agent: TaskAgent
    private let schema: BotTurnSchema
    private let lineLimit: Int
    private let totalLimit: Int
    private var output = Data()
    private var errors = Data()
    private var line = Data()
    private var errorLineLength = 0
    private var receivedClaudeInit = false
    private var succeeded = false
    private var reply: Data?
    private(set) var violation: String?

    init(agent: TaskAgent, schema: BotTurnSchema, lineLimit: Int = 256 * 1024, totalLimit: Int = 2 * 1024 * 1024) {
        self.agent = agent
        self.schema = schema
        self.lineLimit = lineLimit
        self.totalLimit = totalLimit
    }

    mutating func append(_ data: Data, stderr: Bool) {
        let remaining = totalLimit - output.count - errors.count
        if stderr { errors.append(data.prefix(remaining)) } else { output.append(data.prefix(remaining)) }
        guard violation == nil else { return }
        guard data.count <= remaining else {
            violation = "CLI 輸出總量超過上限。"
            return
        }
        var start = data.startIndex
        while start < data.endIndex, violation == nil {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            let hasNewline = end < data.endIndex
            if stderr {
                errorLineLength += end - start
                if errorLineLength > lineLimit { violation = "CLI 單行輸出超過上限。" }
                if hasNewline { errorLineLength = 0 }
            } else {
                line.append(data[start..<end])
                if line.count > lineLimit {
                    violation = "CLI 單行輸出超過上限。"
                } else if hasNewline {
                    parseLine()
                    line.removeAll(keepingCapacity: true)
                }
            }
            start = hasNewline ? data.index(after: end) : end
        }
    }

    mutating func finish(exitCode: Int32) -> BotTurnResult {
        if violation == nil { parseLine() }
        if let violation { return failure(violation) }
        if agent == .claude, !receivedClaudeInit { return failure("Claude 缺少 system/init 事件。") }
        guard exitCode == 0 else { return failure("CLI 結束碼為 \(exitCode)。") }
        guard succeeded else { return failure("CLI 缺少成功的結束事件。") }
        guard let reply, schema.accepts(reply) else { return failure("CLI 回覆不符合指定格式。") }
        return .completed(reply)
    }

    func failure(_ reason: String) -> BotTurnResult {
        let standardError = String(decoding: errors, as: UTF8.self)
        let lastEvent = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).last ?? ""
        let diagnostic = (standardError + "\n" + lastEvent).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = diagnostic.isEmpty ? reason : reason + "\n" + diagnostic
        return .failed(String(WorktreeSetupCredentialRedaction.redact(text).prefix(500)))
    }

    private mutating func parseLine() {
        guard !line.allSatisfy({ $0 == 13 || $0 == 32 || $0 == 9 }) else { return }
        guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = event["type"] as? String else {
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
                guard event["subtype"] as? String == "success", event["is_error"] as? Bool != true else {
                    violation = "Claude 回報失敗。"
                    return
                }
                succeeded = true
                if let structured = event["structured_output"] {
                    reply = try? JSONSerialization.data(withJSONObject: structured, options: [.fragmentsAllowed])
                }
            } else if type == "error" {
                violation = "Claude 回報錯誤。"
            }
        case .codex:
            let item = event["item"] as? [String: Any]
            let itemType = item?["type"] as? String
            if let forbidden = [type, itemType].compactMap({ $0 }).first(where: Self.codexForbidden.contains) {
                violation = "Codex 使用了未允許的工具 \(forbidden)。"
            } else if type == "turn.failed" || type == "error" {
                violation = "Codex 回報失敗。"
            } else if type == "turn.completed" {
                if event["is_error"] as? Bool == true || (event["error"] != nil && !(event["error"] is NSNull)) {
                    violation = "Codex 回報失敗。"
                } else {
                    succeeded = true
                }
            } else if type == "item.completed", itemType == "agent_message" {
                reply = (item?["text"] as? String).map { Data($0.utf8) }
            }
        }
    }
}
