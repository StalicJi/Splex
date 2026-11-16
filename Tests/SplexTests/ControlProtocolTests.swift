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
        XCTAssertEqual(ControlProtocol.version, 3)
        XCTAssertEqual(ControlProtocol.cliVersion, "0.3.0")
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
            .wrongState, .checksNotPassed, .notMerged, .setupFailed, .gitLabFailed,
        ]
        XCTAssertEqual(codes.map(\.rawValue), [
            "bad_request", "unsupported", "unauthorized", "too_large", "busy", "limit_reached",
            "not_a_repository", "invalid_draft", "git_failed", "not_found", "internal",
            "usage_error", "connection_failed",
            "wrong_state", "checks_not_passed", "not_merged", "setup_failed", "gitlab_failed",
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
        try roundTrip(ControlResponse.task(summary))
        try roundTrip(ControlResponse.tasks([summary]))
        try roundTrip(ControlResponse.tasks([]))
        try roundTrip(ControlResponse.wait(ControlWaitResult(tasks: [summary], gone: ["GONE"], timedOut: true)))
        try roundTrip(ControlResponse.wait(ControlWaitResult(tasks: [], gone: [], timedOut: false)))
        try roundTrip(ControlResponse.failure(.limitReached, "已有 5 個"))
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

        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(json.utf8))

        guard case .task(let task) = decoded else { return XCTFail("應解碼成單一任務") }
        XCTAssertEqual(task.createdAt.timeIntervalSince1970, 1_792_764_000.25, accuracy: 0.001)
    }

    // MARK: 協定第 3 版

    func testSubmitSendCloseRoundTripAndWireShape() throws {
        try roundTrip(request(.taskSubmit(id: "ID-1")))
        try roundTrip(request(.taskSend(id: "ID-1", message: "請改用\n新做法")))
        try roundTrip(request(.taskClose(id: "ID-1")))

        let submit = try jsonObject(request(.taskSubmit(id: "ID-1")))
        XCTAssertEqual(submit["command"] as? String, "task.submit")
        XCTAssertEqual((submit["arguments"] as? [String: Any])?["id"] as? String, "ID-1")

        let send = try jsonObject(request(.taskSend(id: "ID-1", message: "hi")))
        XCTAssertEqual(send["command"] as? String, "task.send")
        let sendArguments = try XCTUnwrap(send["arguments"] as? [String: Any])
        XCTAssertEqual(sendArguments["id"] as? String, "ID-1")
        XCTAssertEqual(sendArguments["message"] as? String, "hi")

        let close = try jsonObject(request(.taskClose(id: "ID-1")))
        XCTAssertEqual(close["command"] as? String, "task.close")
        XCTAssertEqual((close["arguments"] as? [String: Any])?["id"] as? String, "ID-1")
    }

    func testTaskSendRequiresMessage() {
        let json = #"{"version":3,"token":"t","cwd":"/","command":"task.send","arguments":{"id":"X"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))) { error in
            XCTAssertTrue(error is DecodingError)
        }
        let noID = #"{"version":3,"token":"t","cwd":"/","command":"task.send","arguments":{"message":"m"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(ControlRequest.self, from: Data(noID.utf8)))
    }

    func testSummaryEncodesNewFieldsAsNull() throws {
        let result = try XCTUnwrap(try jsonObject(ControlResponse.task(summary))["result"] as? [String: Any])
        XCTAssertTrue(result["check"] is NSNull)
        XCTAssertTrue(result["submittedCommit"] is NSNull)
        XCTAssertTrue(result["port"] is NSNull)
    }

    func testSummaryWithNewFieldsRoundTrips() throws {
        var full = summary
        full.check = ControlCheckSummary(outcome: "failed", stale: true, failedStep: "build", outputTail: "error: x")
        full.submittedCommit = "abc1234"
        full.port = 4110
        try roundTrip(ControlResponse.task(full))

        let bare = try jsonObject(ControlCheckSummary(outcome: "passed", stale: false, failedStep: nil, outputTail: nil))
        XCTAssertEqual(bare["outcome"] as? String, "passed")
        XCTAssertEqual(bare["stale"] as? Bool, false)
        XCTAssertTrue(bare["failedStep"] is NSNull)
        XCTAssertTrue(bare["outputTail"] is NSNull)
    }

    func testClosedResultRoundTrips() throws {
        let response = ControlResponse.closed(ControlCloseResult(id: "ID-1", branch: "task/fix"))
        try roundTrip(response)
        let object = try jsonObject(response)
        XCTAssertEqual(object["ok"] as? Bool, true)
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual(result["closed"] as? Bool, true)
        XCTAssertEqual(result["id"] as? String, "ID-1")
        XCTAssertEqual(result["branch"] as? String, "task/fix")
    }

    /// 清理沒做完時多一個 warning；沒有時不輸出這個鍵，型別不對時當成沒有。
    func testClosedResultWarningIsOptional() throws {
        let warned = ControlResponse.closed(ControlCloseResult(id: "ID-1", branch: "task/fix", warning: "清理未完成"))
        try roundTrip(warned)
        let warnedResult = try XCTUnwrap(try jsonObject(warned)["result"] as? [String: Any])
        XCTAssertEqual(warnedResult["warning"] as? String, "清理未完成")

        let plainResponse = ControlResponse.closed(ControlCloseResult(id: "ID-1", branch: "task/fix"))
        let plain = try XCTUnwrap(try jsonObject(plainResponse)["result"] as? [String: Any])
        XCTAssertNil(plain["warning"], "沒有 warning 時不輸出")

        let json = #"{"ok":true,"result":{"closed":true,"id":"ID-1","branch":"b","warning":3}}"#
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, .closed(ControlCloseResult(id: "ID-1", branch: "b")))
    }

    func testVersion2SummaryStillDecodes() throws {
        let json = #"{"ok":true,"result":{"id":"I","name":"n","agentType":"claude","branch":"b","worktreePath":"/w","state":"working","agent":null,"reason":null,"openedBy":null,"createdAt":"2026-10-23T14:00:00Z"}}"#
        guard case .task(let decoded) = try JSONDecoder().decode(ControlResponse.self, from: Data(json.utf8)) else {
            return XCTFail("應解成單一任務")
        }
        XCTAssertNil(decoded.check)
        XCTAssertNil(decoded.submittedCommit)
        XCTAssertNil(decoded.port)
    }
}
