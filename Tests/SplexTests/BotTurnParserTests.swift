import XCTest
@testable import Splex

final class BotTurnParserTests: XCTestCase {
    func testSimulatedClaudeAndCodexDecodeTheFinalStructuredReply() throws {
        for (agent, events) in [(TaskAgent.claude, BotEvents.claude), (.codex, BotEvents.codex),
                                (.codex, [BotEvents.codexProse] + BotEvents.codex)] {
            let result = parse(agent, events)
            guard case .completed(let payload) = result else { return XCTFail("\(result)") }
            XCTAssertEqual(try JSONDecoder().decode(BotReply.self, from: payload), BotReply(reply: "答案", remember: ""))
        }
    }

    func testSimulatedFailuresIncludeCLIOutputAndRedactCredentials() {
        let cases: [(TaskAgent, [String], Int32)] = [
            (.claude, [BotEvents.claudeInit, #"{"type":"result","subtype":"success","is_error":true,"result":"CLI 原因"}"#], 0),
            (.claude, [BotEvents.claudeInit], 0),
            (.claude, [BotEvents.claudeInit, #"{"type":"result","subtype":"success","is_error":false,"result":"CLI 原因"}"#], 0),
            (.claude, [BotEvents.claudeInit, #"{"type":"result","subtype":"success","is_error":false,"structured_output":{"reply":"CLI 原因"}}"#], 0),
            (.codex, [#"{"type":"turn.failed","error":{"message":"CLI 原因"}}"#], 0),
            (.codex, BotEvents.codex + [#"{"type":"item.completed","#], 0),
            (.codex, BotEvents.codex, 1),
            (.codex, [BotEvents.codexReply, #"{"type":"turn.completed","is_error":true}"#], 0),
            (.codex, BotEvents.codex + [BotEvents.codexProse], 0),
        ]
        for (agent, events, exitCode) in cases {
            let result = parse(agent, events, exitCode: exitCode, stderr: "CLI 原因 token=mock-value sk-fake-test-key")
            guard case .failed(let message) = result else { return XCTFail("\(result)") }
            XCTAssertTrue(message.contains("CLI 原因"))
            XCTAssertFalse(message.contains("mock-value"))
            XCTAssertFalse(message.contains("sk-fake-test-key"))
            XCTAssertLessThanOrEqual(message.count, 500)
        }
    }

    func testSimulatedOutputLimitsApplyAcrossChunksAndBothStreams() {
        var parser = BotTurnParser(agent: .codex, schema: .botReply, lineLimit: 90, totalLimit: 400)
        parser.append(Data(repeating: 65, count: 60), stderr: false)
        XCTAssertNil(parser.violation)
        parser.append(Data(repeating: 66, count: 31), stderr: false)
        XCTAssertNotNil(parser.violation)

        parser = BotTurnParser(agent: .codex, schema: .botReply, lineLimit: 90, totalLimit: 130)
        parser.append(Data((BotEvents.codexCompleted + "\n").utf8), stderr: false)
        parser.append(Data(repeating: 65, count: 90), stderr: true)
        XCTAssertNil(parser.violation)
        parser.append(Data("\nCLI 超過總量\n".utf8), stderr: true)
        XCTAssertNotNil(parser.violation)
    }

    private func parse(_ agent: TaskAgent, _ events: [String], exitCode: Int32 = 0, stderr: String = "") -> BotTurnResult {
        var parser = BotTurnParser(agent: agent, schema: .botReply)
        let stdout = Data(events.joined(separator: "\n").utf8)
        for index in stride(from: 0, to: stdout.count, by: 7) {
            parser.append(stdout.subdata(in: index..<min(index + 7, stdout.count)), stderr: false)
        }
        parser.append(Data(stderr.utf8), stderr: true)
        return parser.finish(exitCode: exitCode)
    }
}

enum BotEvents {
    static let claudeInit = #"{"type":"system","subtype":"init","tools":["Glob","Grep","Read","StructuredOutput"]}"#
    static let claudeResult = #"{"type":"result","subtype":"success","is_error":false,"structured_output":{"reply":"答案","remember":""}}"#
    static let codexProse = #"{"type":"item.completed","item":{"type":"agent_message","text":"一般文字"}}"#
    static let codexReply = #"{"type":"item.completed","item":{"type":"agent_message","text":"{\"reply\":\"答案\",\"remember\":\"\"}"}}"#
    static let codexCompleted = #"{"type":"turn.completed"}"#
    static let claude = [claudeInit, claudeResult]
    static let codex = [codexReply, codexCompleted]
}
