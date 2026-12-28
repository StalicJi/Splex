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

    func testSimulatedTerminalReasonPrecedesErrorsAndStderrAndRedactsDecodedFields() throws {
        let nested = #"驗證失敗 {\"access_token\":\"FAKEVALUE123\"}"#
        let error = #"{"type":"error","message":"短暫重連"}"#
        let terminal = try JSONSerialization.data(withJSONObject: [
            "type": "turn.failed", "error": ["message": nested],
        ])
        let result = parse(.codex, [error, String(decoding: terminal, as: UTF8.self)],
                           stderr: String(repeating: "警告：測試環境\n", count: 100))
        guard case .failed(let reason) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(reason.contains("驗證失敗"))
        XCTAssertTrue(reason.contains("[已遮蔽]"))
        XCTAssertFalse(reason.contains("FAKEVALUE123"))
        XCTAssertFalse(reason.contains(#""type":"turn.failed""#))
        XCTAssertLessThanOrEqual(reason.count, 500)
    }

    func testSimulatedDiagnosticRedactsEscapedCredentialWithoutStderr() throws {
        let sample = #"失敗 {\"api_key\":\"FAKEVALUE123\"}"#
        let event = try JSONSerialization.data(withJSONObject: ["type": "turn.failed", "message": sample])
        let result = parse(.codex, [String(decoding: event, as: UTF8.self)])
        guard case .failed(let reason) = result else { return XCTFail("預期失敗") }
        XCTAssertTrue(reason.contains("[已遮蔽]"))
        XCTAssertFalse(reason.contains("FAKEVALUE123"))
        XCTAssertFalse(reason.contains(#""type":"turn.failed""#))
    }

    func testSimulatedErrorEventExplainsNonzeroExitWithoutTerminalEvent() {
        let result = parse(.codex, [#"{"type":"error","message":"無法連線"}"#], exitCode: 1,
                           stderr: String(repeating: "警告\n", count: 300))
        guard case .failed(let reason) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(reason.contains("無法連線"))
        XCTAssertFalse(reason.contains(#""type":"error""#))
    }

    func testSimulatedClaudeImageEventsFitProductionLimitsAndScaleWithBytes() {
        func run(lineMiB: Int, count: Int) -> Duration {
            var parser = BotTurnParser(agent: .claude, schema: .botReply)
            let chunk = Data(repeating: 65, count: 16_384)
            let start = ContinuousClock.now
            parser.append(Data((BotEvents.claudeInit + "\n").utf8), stderr: false)
            for _ in 0..<count {
                parser.append(Data(#"{"type":"tool_result","image":""#.utf8), stderr: false)
                for _ in 0..<(lineMiB * 64 - 1) {
                    parser.append(chunk, stderr: false)
                }
                parser.append(Data("\"}\n".utf8), stderr: false)
            }
            parser.append(Data(BotEvents.claudeResult.utf8), stderr: false)
            let result = parser.finish(exitCode: 0)
            if case .completed = result {} else { XCTFail("\(result)") }
            return start.duration(to: .now)
        }
        let half = run(lineMiB: 8, count: 4)
        let full = run(lineMiB: 16, count: 4)
        print("合成圖片事件解析耗時，約 32 MiB \(half)，約 64 MiB \(full)")
        XCTAssertLessThan(full, half * 3.5 + .milliseconds(100))
    }

    func testSimulatedMissingDiagnosticsPreserveMalformedLineWithEmptyStderr() {
        let samples = [
            #"讀取回覆中斷 {"access_token":"FAKEVALUE123"}"#,
            #"讀取回覆中斷 {"access_token":"FAKEVALUE123"#,
        ]
        for sample in samples {
            let result = parse(.codex, [BotEvents.codexProse, sample], stderr: "")
            guard case .failed(let reason) = result else { return XCTFail("預期回合失敗") }
            XCTAssertTrue(reason.contains("讀取回覆中斷"))
            XCTAssertTrue(reason.contains("[已遮蔽]"))
            XCTAssertFalse(reason.contains("FAKEVALUE123"))
            XCTAssertLessThanOrEqual(reason.count, 500)
        }
    }

    func testSimulatedMissingDiagnosticsUseAgentMessageBeforeLastOutputLine() {
        let prose = #"{"type":"item.completed","item":{"type":"agent_message","text":"回覆格式有誤 token=FAKEVALUE123"}}"#
        let agentFailure = parse(.codex, [prose, BotEvents.codexCompleted], stderr: "")
        guard case .failed(let agentReason) = agentFailure else { return XCTFail("預期回合失敗") }
        XCTAssertTrue(agentReason.contains("回覆格式有誤"))
        XCTAssertTrue(agentReason.contains("[已遮蔽]"))
        XCTAssertFalse(agentReason.contains("FAKEVALUE123"))

        let last = #"{"type":"thread.started","note":"CLI 初始化失敗"}"#
        let lastFailure = parse(.codex, [last], exitCode: 1, stderr: "")
        guard case .failed(let lastReason) = lastFailure else { return XCTFail("預期回合失敗") }
        XCTAssertTrue(lastReason.contains("CLI 初始化失敗"))
    }

    func testSimulatedCodexFailureKeepsOutputAndStderrButOmitsExpectedWarning() {
        let warning = "WARN codex_core: Untrusted project-local configuration is disabled (合成路徑)"
        let error = "stderr 保留測試原因"
        let cases: [([String], String)] = [
            ([BotEvents.codexProse, BotEvents.codexCompleted], "一般文字"),
            ([BotEvents.codexProse, "無法解析的回覆"], "無法解析的回覆"),
        ]
        for (events, expected) in cases {
            let result = parse(.codex, events, stderr: warning + "\n" + error)
            guard case .failed(let message) = result else { return XCTFail("預期回合失敗") }
            XCTAssertTrue(message.contains(expected))
            XCTAssertTrue(message.contains(error))
            XCTAssertFalse(message.contains("Untrusted project-local configuration is disabled"))
        }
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
