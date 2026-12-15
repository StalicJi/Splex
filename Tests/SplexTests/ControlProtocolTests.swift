import XCTest
@testable import Splex

/// 控制通道的請求與回應在 JSON 上的形狀（spec 4.5）。
final class ControlProtocolTests: XCTestCase {
    private func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try ControlProtocol.makeEncoder().encode(value)
        let decoded = try JSONDecoder().decode(T.self, from: data)
        XCTAssertEqual(decoded, value, file: file, line: line)
    }

    private func jsonObject(_ value: some Encodable) throws -> [String: Any] {
        let data = try ControlProtocol.makeEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func request(_ command: ControlCommand) -> ControlRequest {
        ControlRequest(version: ControlProtocol.version, token: String(repeating: "a", count: 64), cwd: "/Users/me/app", command: command)
    }

    private let summary = ControlTaskSummary(
        id: "5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33",
        name: "fix-login",
        agentType: .claude,
        branch: "task/fix-login",
        worktreePath: "/Users/me/app.worktrees/fix-login",
        state: "working",
        agent: "running",
        reason: nil,
        openedBy: OpenedBy(workspaceName: "app"),
        createdAt: Date(timeIntervalSince1970: 1_792_764_000)
    )

    func testConstantsMatchSpec() {
        XCTAssertEqual(ControlProtocol.version, 2)
        XCTAssertEqual(ControlProtocol.maxRequestBytes, 262_144)
        XCTAssertEqual(ControlProtocol.maxPromptBytes, 65_536)
        XCTAssertEqual(ControlProtocol.maxWaitIDs, 32)
        XCTAssertEqual(ControlProtocol.defaultWaitTimeout, 1800)
        XCTAssertEqual(ControlProtocol.maxWaitTimeout, 86_400)
    }

    func testAllCommandsRoundTrip() throws {
        try roundTrip(request(.taskNew(TaskNewArguments(name: "fix-login", prompt: "修正\n登入", base: nil, repo: "/Users/me/app"))))
        try roundTrip(request(.taskNew(TaskNewArguments(name: "a", prompt: "b", base: "main", repo: nil))))
        try roundTrip(request(.taskList))
        try roundTrip(request(.taskStatus(id: "ID-1")))
        try roundTrip(request(.taskWait(ids: ["ID-1", "ID-2"], timeout: 540)))
    }

    func testTaskNewEncodesSpecShapeWithExplicitNulls() throws {
        let object = try jsonObject(request(.taskNew(TaskNewArguments(name: "fix-login", prompt: "…", base: nil, repo: nil))))

        XCTAssertEqual(object["version"] as? Int, ControlProtocol.version)
        XCTAssertEqual(object["cwd"] as? String, "/Users/me/app")
        XCTAssertEqual(object["command"] as? String, "task.new")
        let arguments = try XCTUnwrap(object["arguments"] as? [String: Any])
        XCTAssertEqual(arguments["name"] as? String, "fix-login")
        XCTAssertEqual(arguments["prompt"] as? String, "…")
        XCTAssertTrue(arguments["base"] is NSNull)
        XCTAssertTrue(arguments["repo"] is NSNull)
        XCTAssertEqual(arguments["agentType"] as? String, "claude")
    }

    func testOtherCommandsEncodeSpecShape() throws {
        let list = try jsonObject(request(.taskList))
        XCTAssertEqual(list["command"] as? String, "task.list")
        XCTAssertEqual((list["arguments"] as? [String: Any])?.isEmpty, true)

        let status = try jsonObject(request(.taskStatus(id: "ID-1")))
        XCTAssertEqual(status["command"] as? String, "task.status")
        XCTAssertEqual((status["arguments"] as? [String: Any])?["id"] as? String, "ID-1")

        let wait = try jsonObject(request(.taskWait(ids: ["ID-1"], timeout: 1800)))
        XCTAssertEqual(wait["command"] as? String, "task.wait")
        let arguments = try XCTUnwrap(wait["arguments"] as? [String: Any])
        XCTAssertEqual(arguments["ids"] as? [String], ["ID-1"])
        XCTAssertEqual(arguments["timeout"] as? Int, 1800)
    }

    func testExtraFieldsAreIgnored() throws {
        let json = #"{"version":\#(ControlProtocol.version),"token":"t","cwd":"/","command":"task.status","arguments":{"id":"X","more":true},"extra":1}"#

        let decoded = try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))

        XCTAssertEqual(decoded, ControlRequest(version: ControlProtocol.version, token: "t", cwd: "/", command: .taskStatus(id: "X")))
    }

    func testPeerPIDIsNotOnTheWire() throws {
        var sent = request(.taskList)
        sent.peerPID = 4242

        let object = try jsonObject(sent)
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: ControlProtocol.makeEncoder().encode(sent))

        XCTAssertEqual(Set(object.keys), ["version", "token", "cwd", "command", "arguments"])
        XCTAssertNil(decoded.peerPID, "peer pid 由 server 從 socket 取得，不信任請求內容")
    }

    func testTaskNewDecodesAgentTypeFromLiteralJSON() throws {
        let json = #"{"version":2,"token":"t","cwd":"/r","command":"task.new","arguments":{"name":"n","prompt":"p","base":null,"repo":null,"agentType":"codex"}}"#

        let decoded = try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))

        XCTAssertEqual(decoded.command, .taskNew(TaskNewArguments(name: "n", prompt: "p", base: nil, repo: nil, agentType: .codex)))
    }

    func testTaskNewWithoutAgentTypeFailsToDecode() {
        let json = #"{"version":2,"token":"t","cwd":"/r","command":"task.new","arguments":{"name":"n","prompt":"p","base":null,"repo":null}}"#

        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8)))
    }

    func testTaskNewWithUnknownAgentTypeFailsToDecode() {
        let json = #"{"version":2,"token":"t","cwd":"/r","command":"task.new","arguments":{"name":"n","prompt":"p","base":null,"repo":null,"agentType":"copilot"}}"#

        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8)))
    }

    func testSummaryDecodesAgentTypeFromLiteralJSON() throws {
        let json = #"{"id":"I","name":"n","agentType":"codex","branch":"task/n","worktreePath":"/w","state":"working","agent":"running","reason":null,"openedBy":null,"createdAt":"2026-10-23T14:00:00Z"}"#

        let decoded = try JSONDecoder().decode(ControlTaskSummary.self, from: Data(json.utf8))
        let encoded = try jsonObject(decoded)

        XCTAssertEqual(decoded.agentType, .codex)
        XCTAssertEqual(decoded.agent, "running")
        XCTAssertEqual(encoded["agentType"] as? String, "codex")
        XCTAssertEqual(encoded["agent"] as? String, "running")
    }

    func testTaskNewWithoutNameFailsToDecode() {
        let json = #"{"version":\#(ControlProtocol.version),"token":"t","cwd":"/","command":"task.new","arguments":{"prompt":"p","base":null,"repo":null,"agentType":"claude"}}"#

        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8)))
    }

    func testUnknownCommandThrowsUnsupportedCommand() {
        let json = #"{"version":\#(ControlProtocol.version),"token":"t","cwd":"/","command":"task.merge","arguments":{}}"#

        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? ControlDecodingError, .unsupportedCommand("task.merge"))
        }
    }

    func testFailureEncodesOkFalseWithCodeAndMessage() throws {
        let object = try jsonObject(ControlResponse.failure(.busy, "Splex 忙碌中，稍後再試"))

        XCTAssertEqual(object["ok"] as? Bool, false)
        let error = try XCTUnwrap(object["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "busy")
        XCTAssertEqual(error["message"] as? String, "Splex 忙碌中，稍後再試")
        XCTAssertNil(object["result"])
    }

    func testErrorCodeRawValuesMatchSpec() {
        let codes: [ControlErrorCode] = [
            .badRequest, .unsupported, .unauthorized, .tooLarge, .busy, .limitReached,
            .notARepository, .invalidDraft, .gitFailed, .notFound, .internal,
            .usageError, .connectionFailed,
        ]
        XCTAssertEqual(codes.map(\.rawValue), [
            "bad_request", "unsupported", "unauthorized", "too_large", "busy", "limit_reached",
            "not_a_repository", "invalid_draft", "git_failed", "not_found", "internal",
            "usage_error", "connection_failed",
        ])
    }

    func testTaskSummaryEncodesSpecShape() throws {
        var manual = summary
        manual.openedBy = nil
        manual.agent = nil
        let object = try jsonObject(ControlResponse.task(manual))

        XCTAssertEqual(object["ok"] as? Bool, true)
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual(result["id"] as? String, summary.id)
        XCTAssertEqual(result["worktreePath"] as? String, "/Users/me/app.worktrees/fix-login")
        XCTAssertEqual(result["state"] as? String, "working")
        XCTAssertTrue(result["agent"] is NSNull)
        XCTAssertTrue(result["reason"] is NSNull)
        XCTAssertTrue(result["openedBy"] is NSNull)
        XCTAssertEqual(result["createdAt"] as? String, "2026-10-23T14:00:00Z")
    }

    func testResponsesRoundTrip() throws {
        let cases: [(ControlResponse, ControlCommand)] = [
            (.task(summary), .taskStatus(id: "X")),
            (.tasks([summary]), .taskList),
            (.tasks([]), .taskList),
            (.wait(ControlWaitResult(tasks: [summary], gone: ["GONE"], timedOut: true)), .taskWait(ids: ["X"], timeout: 1)),
            (.wait(ControlWaitResult(tasks: [], gone: [], timedOut: false)), .taskWait(ids: ["X"], timeout: 1)),
            (.failure(.limitReached, "已有 5 個"), .taskNew(TaskNewArguments(name: "n", prompt: "p"))),
        ]
        for (response, command) in cases {
            let data = try ControlProtocol.makeEncoder().encode(response)
            XCTAssertEqual(try ControlResponse.decode(data, for: command), response)
        }
    }

    func testWaitResultEncodesSpecShape() throws {
        let object = try jsonObject(ControlResponse.wait(ControlWaitResult(tasks: [], gone: ["X"], timedOut: false)))

        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual(result["gone"] as? [String], ["X"])
        XCTAssertEqual(result["timedOut"] as? Bool, false)
        XCTAssertEqual((result["tasks"] as? [Any])?.count, 0)
    }

    func testCreatedAtWithFractionalSecondsDecodes() throws {
        let json = #"{"ok":true,"result":{"id":"X","name":"n","agentType":"claude","branch":"b","worktreePath":"/w","state":"working","agent":null,"reason":null,"openedBy":null,"createdAt":"2026-10-23T14:00:00.250Z"}}"#

        let decoded = try ControlResponse.decode(Data(json.utf8), for: .taskStatus(id: "X"))

        guard case .task(let task) = decoded else { return XCTFail("應解碼成單一任務") }
        XCTAssertEqual(task.createdAt.timeIntervalSince1970, 1_792_764_000.25, accuracy: 0.001)
    }

    // MARK: - tab 指令

    private let tabSummary = ControlTabAgentSummary(
        id: "8B0E3C4A-1F2D-4E5B-9A6C-7D8E9F0A1B2C",
        name: "write-tests",
        agentType: .claude,
        workingDirectory: "/Users/me/Projects/app",
        workspaceName: "app",
        tabNumber: 3,
        agent: "running",
        reason: nil,
        openedBy: OpenedBy(workspaceName: "app"),
        createdAt: Date(timeIntervalSince1970: 1_792_764_000)
    )

    func testTabRequestsRoundTrip() throws {
        let commands: [ControlCommand] = [
            .tabNew(TabNewArguments(name: "review", prompt: "看一下", agentType: .codex)),
            .tabList,
            .tabStatus(id: "X"),
            .tabClose(id: "X"),
            .tabWait(ids: ["A", "B"], timeout: 540),
        ]
        for command in commands {
            try roundTrip(request(command))
        }
        XCTAssertEqual(commands.map(\.wireName), ["tab.new", "tab.list", "tab.status", "tab.close", "tab.wait"])
        XCTAssertEqual(commands.map(\.isWait), [false, false, false, false, true])
        XCTAssertTrue(ControlCommand.taskWait(ids: ["A"], timeout: 1).isWait)
        XCTAssertFalse(ControlCommand.taskList.isWait)

        let object = try jsonObject(request(.tabNew(TabNewArguments(name: "review", prompt: "p", agentType: .claude))))
        XCTAssertEqual(object["command"] as? String, "tab.new")
        XCTAssertEqual(object["arguments"] as? [String: String], ["agentType": "claude", "name": "review", "prompt": "p"])
    }

    /// `fullAccess` 只在 true 時寫出：舊版 App 不認得也照常開，請求形狀和以前一樣；缺少時解成 false。
    func testFullAccessIsWrittenOnlyWhenRequested() throws {
        let fullTask = ControlCommand.taskNew(TaskNewArguments(name: "a", prompt: "b", agentType: .codex, fullAccess: true))
        let fullTab = ControlCommand.tabNew(TabNewArguments(name: "a", prompt: "b", agentType: .codex, fullAccess: true))
        for command in [fullTask, fullTab] {
            try roundTrip(request(command))
            let arguments = try XCTUnwrap(try jsonObject(request(command))["arguments"] as? [String: Any])
            XCTAssertEqual(arguments["fullAccess"] as? Bool, true)
        }

        let plainTab = try jsonObject(request(.tabNew(TabNewArguments(name: "a", prompt: "b", agentType: .codex))))
        XCTAssertNil((plainTab["arguments"] as? [String: Any])?["fullAccess"])
        let plainTask = try jsonObject(request(.taskNew(TaskNewArguments(name: "a", prompt: "b", agentType: .codex))))
        XCTAssertNil((plainTask["arguments"] as? [String: Any])?["fullAccess"])

        let legacy = #"{"version":2,"token":"t","cwd":"/","command":"task.new","arguments":{"name":"n","prompt":"p","agentType":"codex"}}"#
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.command, .taskNew(TaskNewArguments(name: "n", prompt: "p", agentType: .codex, fullAccess: false)))
    }

    func testTaskDiscardRoundTrip() throws {
        let command = ControlCommand.taskDiscard(id: "X")
        try roundTrip(request(command))
        XCTAssertEqual(command.wireName, "task.discard")
        XCTAssertFalse(command.isWait)
        XCTAssertEqual(try jsonObject(request(command))["arguments"] as? [String: String], ["id": "X"])

        let response = ControlResponse.taskDiscarded(ControlTaskDiscarded(id: "X", name: "fix-login", branch: "task/fix-login"))
        let data = try ControlProtocol.makeEncoder().encode(response)
        XCTAssertEqual(
            String(decoding: data, as: UTF8.self),
            #"{"ok":true,"result":{"branch":"task/fix-login","id":"X","name":"fix-login"}}"#)
        XCTAssertEqual(try ControlResponse.decode(data, for: command), response)

        let failure = try ControlProtocol.makeEncoder().encode(ControlResponse.failure(.notDiscardable, "m"))
        XCTAssertEqual(String(decoding: failure, as: UTF8.self), #"{"error":{"code":"not_discardable","message":"m"},"ok":false}"#)
    }

    func testTabNewWithoutAgentTypeFailsToDecode() {
        let json = #"{"version":2,"token":"t","cwd":"/","command":"tab.new","arguments":{"name":"n","prompt":"p"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8)))
        let unknown = #"{"version":2,"token":"t","cwd":"/","command":"tab.new","arguments":{"name":"n","prompt":"p","agentType":"gemini"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(unknown.utf8)))
    }

    func testUnknownTabCommandIsUnsupported() {
        let json = #"{"version":2,"token":"t","cwd":"/","command":"tab.rename","arguments":{}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))) { error in
            XCTAssertEqual(error as? ControlDecodingError, .unsupportedCommand("tab.rename"))
        }
    }

    func testTabResultsRoundTripThroughDecodeForCommand() throws {
        let cases: [(ControlResponse, ControlCommand)] = [
            (.tabCreated(ControlTabCreated(tab: tabSummary, next: "splex tab wait X", note: "n")),
             .tabNew(TabNewArguments(name: "n", prompt: "p", agentType: .claude))),
            (.tabAgent(tabSummary), .tabStatus(id: "X")),
            (.tabClosed(ControlTabClosed(id: "X", name: "review", workspaceName: "app")), .tabClose(id: "X")),
            (.tabAgents([tabSummary]), .tabList),
            (.tabAgents([]), .tabList),
            (.tabWait(ControlTabWaitResult(tabs: [tabSummary], gone: ["G"], timedOut: true)), .tabWait(ids: ["X"], timeout: 1)),
        ]
        for (response, command) in cases {
            let data = try ControlProtocol.makeEncoder().encode(response)
            XCTAssertEqual(try ControlResponse.decode(data, for: command), response)
        }
        let list = try ControlProtocol.makeEncoder().encode(ControlResponse.tabAgents([]))
        XCTAssertEqual(String(decoding: list, as: UTF8.self), #"{"ok":true,"result":{"tabs":[]}}"#)
    }

    func testTabSummaryWritesNullsAndSecondPrecision() throws {
        var bare = tabSummary
        bare.tabNumber = nil
        bare.agent = nil
        bare.reason = nil
        bare.openedBy = nil
        let object = try jsonObject(bare)

        for key in ["tabNumber", "agent", "reason", "openedBy"] {
            XCTAssertTrue(object[key] is NSNull, "\(key) 應為 null")
        }
        XCTAssertEqual(object["createdAt"] as? String, "2026-10-23T14:00:00Z")
        XCTAssertEqual(object["workspaceName"] as? String, "app")
    }

    func testTaskSummaryLastReplyIsOptional() throws {
        let task = ControlTaskSummary(
            id: "X", name: "n", agentType: .claude, branch: "task/n", worktreePath: "/w", state: "working",
            agent: "idle", reason: nil, openedBy: nil, createdAt: Date(timeIntervalSince1970: 1_792_764_000))
        XCTAssertNil(try jsonObject(task)["lastReply"], "沒有回覆時不寫這個欄位")

        var replied = task
        replied.lastReply = "完成\n- A"
        XCTAssertEqual(try jsonObject(replied)["lastReply"] as? String, "完成\n- A")
        let data = try ControlProtocol.makeEncoder().encode(ControlResponse.task(replied))
        XCTAssertEqual(try ControlResponse.decode(data, for: .taskStatus(id: "X")), .task(replied))
    }

    /// `lastReply` 只在有值時寫出；沒有這個欄位的 JSON（舊版 App）解成 nil。
    func testTabSummaryLastReplyIsOptional() throws {
        XCTAssertNil(try jsonObject(tabSummary)["lastReply"], "沒有回覆時不寫這個欄位")

        var replied = tabSummary
        replied.lastReply = "完成\n- A"
        XCTAssertEqual(try jsonObject(replied)["lastReply"] as? String, "完成\n- A")
        let data = try ControlProtocol.makeEncoder().encode(ControlResponse.tabAgent(replied))
        XCTAssertEqual(try ControlResponse.decode(data, for: .tabStatus(id: "X")), .tabAgent(replied))

        let old = #"{"id":"X","name":"n","agentType":"codex","workingDirectory":"/","workspaceName":"w","tabNumber":null,"agent":null,"reason":null,"openedBy":null,"createdAt":"2026-10-23T14:00:00Z"}"#
        XCTAssertNil(try JSONDecoder().decode(ControlTabAgentSummary.self, from: Data(old.utf8)).lastReply)
    }

    func testTabSummaryFailsToDecodeUnknownAgentType() {
        let json = #"{"id":"X","name":"n","agentType":"gemini","workingDirectory":"/","workspaceName":"w","tabNumber":null,"agent":null,"reason":null,"openedBy":null,"createdAt":"2026-10-23T14:00:00Z"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(ControlTabAgentSummary.self, from: Data(json.utf8)))
    }

    func testTabCreatedWritesNullNextForCodex() throws {
        let object = try jsonObject(ControlTabCreated(tab: tabSummary, next: nil, note: "n"))

        XCTAssertTrue(object["next"] is NSNull)
        XCTAssertEqual(object["note"] as? String, "n")
    }

    func testTaskResponsesAreByteForByteUnchanged() throws {
        let encoder = ControlProtocol.makeEncoder()
        func line(_ response: ControlResponse) throws -> String {
            String(decoding: try encoder.encode(response), as: UTF8.self)
        }
        let taskJSON = #"{"agent":"running","agentType":"claude","branch":"task/fix-login","createdAt":"2026-10-23T14:00:00Z","id":"5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33","name":"fix-login","openedBy":{"workspaceName":"app"},"reason":null,"state":"working","worktreePath":"/Users/me/app.worktrees/fix-login"}"#

        XCTAssertEqual(try line(.task(summary)), #"{"ok":true,"result":"# + taskJSON + "}")
        XCTAssertEqual(try line(.tasks([summary])), #"{"ok":true,"result":{"tasks":["# + taskJSON + "]}}")
        XCTAssertEqual(try line(.wait(ControlWaitResult(tasks: [], gone: ["X"], timedOut: false))), #"{"ok":true,"result":{"gone":["X"],"tasks":[],"timedOut":false}}"#)
        XCTAssertEqual(try line(.failure(.limitReached, "已有 5 個")), #"{"error":{"code":"limit_reached","message":"已有 5 個"},"ok":false}"#)
    }

    func testFailureDecodesForAnyCommand() throws {
        let json = Data(#"{"ok":false,"error":{"code":"future_code","message":"壞了"}}"#.utf8)

        let forList = try ControlResponse.decode(json, for: .taskList)
        let forWait = try ControlResponse.decode(json, for: .tabWait(ids: ["X"], timeout: 1))

        XCTAssertEqual(forList, .failure(.internal, "壞了"))
        XCTAssertEqual(forWait, forList)
    }
}
