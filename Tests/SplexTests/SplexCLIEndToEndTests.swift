import Darwin
import XCTest
@testable import Splex

/// 執行 App bundle 裡真的 `Contents/Helpers/splex`，連到測試開的 server（spec 6.6、8）。
/// 子程序的環境一律明確給定，不繼承測試程序的環境。
final class SplexCLIEndToEndTests: XCTestCase {
    /// 每個請求都回同一個回應，並記下收到的請求。
    private final class FixedResponseHandler: ControlRequestHandling, @unchecked Sendable {
        private let response: ControlResponse
        private let lock = NSLock()
        private var receivedRequests: [ControlRequest] = []

        init(response: ControlResponse) {
            self.response = response
        }

        var requests: [ControlRequest] { lock.withLock { receivedRequests } }

        func handle(_ request: ControlRequest) async -> ControlResponse {
            lock.withLock { receivedRequests.append(request) }
            return response
        }

        func startWait(_ request: ControlRequest) async -> (UUID?, Task<ControlResponse, Never>) {
            lock.withLock { receivedRequests.append(request) }
            let response = response
            return (nil, Task { response })
        }

        func cancelWait(_ id: UUID) async {}
    }

    private struct Run {
        var stdout: String
        var stderr: String
        var exitCode: Int32
    }

    private static let token = String(repeating: "c", count: 64)
    private static let missingServiceMessage = "這個終端機沒有可用的 Splex 服務（不是 Splex 終端機，或同一版本的另一個 Splex 正在服務）"

    private let summary = ControlTaskSummary(
        id: "5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33", name: "fix-login", agentType: .claude, branch: "task/fix-login",
        worktreePath: "/w/app.worktrees/fix-login", state: "working", agent: "running", reason: nil,
        openedBy: OpenedBy(workspaceName: "app"), createdAt: Date(timeIntervalSince1970: 1_792_670_400))

    private var root: String!
    private var socket: ListeningSocket!
    private var server: ControlServer?

    private var cliURL: URL { Bundle.main.bundleURL.appending(path: "Contents/Helpers/splex") }

    override func setUpWithError() throws {
        root = try ControlSocketTestSupport.makeTemporaryDirectory()
        let directory = URL(fileURLWithPath: root + "/control", isDirectory: true)
        guard case .ready(let socket) = ControlEndpoint.prepare(directory: directory) else {
            throw ControlSocketTestSupport.SocketError(operation: "prepare", code: 0)
        }
        self.socket = socket
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
        socket?.close()
        if let root { try? FileManager.default.removeItem(atPath: root) }
    }

    private func startServer(responding response: ControlResponse) -> FixedResponseHandler {
        let handler = FixedResponseHandler(response: response)
        let server = ControlServer(socket: socket, handler: handler)
        server.start()
        self.server = server
        return handler
    }

    private func serviceEnvironment(socketPath: String? = nil) -> [String: String] {
        ["SPLEX_SOCKET": socketPath ?? socket.path, "SPLEX_SESSION_TOKEN": Self.token, "PATH": "/usr/bin:/bin"]
    }

    private func runCLI(_ arguments: [String], environment: [String: String], standardInput: String? = nil) throws -> Run {
        let process = Process()
        process.executableURL = cliURL
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: root, isDirectory: true)
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        if let standardInput {
            let stdin = Pipe()
            process.standardInput = stdin
            try process.run()
            try stdin.fileHandleForWriting.write(contentsOf: Data(standardInput.utf8))
            try stdin.fileHandleForWriting.close()
        } else {
            process.standardInput = FileHandle.nullDevice
            try process.run()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(
            stdout: String(decoding: output, as: UTF8.self),
            stderr: String(decoding: errorOutput, as: UTF8.self),
            exitCode: process.terminationStatus)
    }

    // MARK: - 測試

    func testCLIShipsInsideAppBundle() {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: cliURL.path), cliURL.path)
    }

    func testListPrintsTabSeparatedTasks() throws {
        let handler = startServer(responding: .tasks([summary]))

        let run = try runCLI(["task", "list"], environment: serviceEnvironment())

        XCTAssertEqual(run.exitCode, 0, run.stderr)
        XCTAssertEqual(run.stdout, """
            id\tname\tstate\tagent\treason\topenedBy\tagentType
            5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33\tfix-login\tworking\trunning\t\tapp\tclaude

            """)
        XCTAssertEqual(run.stderr, "")
        let received = try XCTUnwrap(handler.requests.first)
        XCTAssertEqual(handler.requests.count, 1)
        XCTAssertEqual(received.command, .taskList)
        XCTAssertEqual(received.token, Self.token)
        XCTAssertEqual(received.version, ControlProtocol.version)
        XCTAssertEqual(
            URL(fileURLWithPath: received.cwd).resolvingSymlinksInPath().path,
            URL(fileURLWithPath: root).resolvingSymlinksInPath().path)
    }

    func testJSONOutputParses() throws {
        _ = startServer(responding: .tasks([summary]))

        let run = try runCLI(["task", "list", "--json"], environment: serviceEnvironment())

        XCTAssertEqual(run.exitCode, 0, run.stderr)
        XCTAssertEqual(run.stderr, "")
        XCTAssertTrue(run.stdout.hasSuffix("\n"))
        let decoded = try ControlResponse.decode(Data(run.stdout.utf8), for: .taskList)
        XCTAssertEqual(decoded, .tasks([summary]))
    }

    func testPromptFromStandardInputReachesServer() throws {
        let handler = startServer(responding: .task(summary))
        let prompt = "修正登入頁在 Safari 上按 Enter 沒反應的問題\n"

        let run = try runCLI(
            ["task", "new", "--name", "fix-login", "--prompt-file", "-"],
            environment: serviceEnvironment(), standardInput: prompt)

        XCTAssertEqual(run.exitCode, 0, run.stderr)
        XCTAssertTrue(run.stdout.hasPrefix("id\t5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33\n"), run.stdout)
        XCTAssertEqual(handler.requests.first?.command, .taskNew(TaskNewArguments(name: "fix-login", prompt: prompt, base: nil, repo: nil)))
    }

    func testAgentCodexReachesServer() throws {
        let handler = startServer(responding: .task(summary))

        let run = try runCLI(
            ["task", "new", "--name", "n", "--prompt", "p", "--agent", "codex"],
            environment: serviceEnvironment())

        XCTAssertEqual(run.exitCode, 0, run.stderr)
        XCTAssertEqual(handler.requests.first?.command, .taskNew(TaskNewArguments(name: "n", prompt: "p", base: nil, repo: nil, agentType: .codex)))
    }

    func testFullAccessReachesServer() throws {
        let handler = startServer(responding: .task(summary))

        let run = try runCLI(
            ["task", "new", "--name", "n", "--prompt", "p", "--agent", "codex", "--full-access"],
            environment: serviceEnvironment())

        XCTAssertEqual(run.exitCode, 0, run.stderr)
        XCTAssertEqual(
            handler.requests.first?.command,
            .taskNew(TaskNewArguments(name: "n", prompt: "p", base: nil, repo: nil, agentType: .codex, fullAccess: true)))
    }

    func testTaskDiscardReachesServerAndPrintsResult() throws {
        let handler = startServer(responding: .taskDiscarded(
            ControlTaskDiscarded(id: "5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33", name: "fix-login", branch: "task/fix-login")))

        let run = try runCLI(["task", "discard", "5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33"], environment: serviceEnvironment())

        XCTAssertEqual(run.exitCode, 0, run.stderr)
        XCTAssertEqual(run.stdout, "discarded\t5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33\nname\tfix-login\nbranch\ttask/fix-login\n")
        XCTAssertEqual(handler.requests.first?.command, .taskDiscard(id: "5D1C0F7E-6A0B-4C1E-9F51-0D9E2B7A1C33"))
    }

    func testOversizedPromptIsAUsageError() throws {
        let handler = startServer(responding: .task(summary))
        let prompt = String(repeating: "a", count: ControlProtocol.maxPromptBytes + 10)

        let run = try runCLI(
            ["task", "new", "--name", "big", "--prompt-file", "-"],
            environment: serviceEnvironment(), standardInput: prompt)

        XCTAssertEqual(run.exitCode, 2)
        XCTAssertTrue(run.stderr.hasPrefix("splex: 描述超過 64 KiB"), run.stderr)
        XCTAssertTrue(handler.requests.isEmpty)
    }

    func testMissingVariablesExit3() throws {
        let run = try runCLI(["task", "list"], environment: ["PATH": "/usr/bin:/bin"])

        XCTAssertEqual(run.exitCode, 3)
        XCTAssertEqual(run.stdout, "")
        XCTAssertEqual(run.stderr, "splex: \(Self.missingServiceMessage)\n")

        let tokenOnly = try runCLI(["task", "list"], environment: ["SPLEX_SESSION_TOKEN": Self.token, "PATH": "/usr/bin:/bin"])
        XCTAssertEqual(tokenOnly.exitCode, 3)
        let socketOnly = try runCLI(["task", "list"], environment: ["SPLEX_SOCKET": socket.path, "PATH": "/usr/bin:/bin"])
        XCTAssertEqual(socketOnly.exitCode, 3)
    }

    func testMissingVariablesWithJSONPrintsJSONError() throws {
        let run = try runCLI(["task", "list", "--json"], environment: ["PATH": "/usr/bin:/bin"])

        XCTAssertEqual(run.exitCode, 3)
        XCTAssertEqual(run.stderr, "")
        let decoded = try ControlResponse.decode(Data(run.stdout.utf8), for: .taskList)
        XCTAssertEqual(decoded, .failure(.connectionFailed, Self.missingServiceMessage))
    }

    func testUnreachableSocketExit3() throws {
        let missing = root + "/gone.sock"

        let run = try runCLI(["task", "list"], environment: serviceEnvironment(socketPath: missing))

        XCTAssertEqual(run.exitCode, 3)
        XCTAssertEqual(run.stderr, "splex: Splex 沒有在執行，或這個終端機屬於已經結束的 Splex（\(missing)）\n")
    }

    func testUsageErrorExit2WithoutVariables() throws {
        let run = try runCLI(["task", "frobnicate", "--json"], environment: ["PATH": "/usr/bin:/bin"])

        XCTAssertEqual(run.exitCode, 2)
        let decoded = try ControlResponse.decode(Data(run.stdout.utf8), for: .taskStatus(id: "X"))
        guard case .failure(.usageError, _) = decoded else { return XCTFail("應該是參數錯誤：\(decoded)") }
    }

    func testVersionPrintsProtocol() throws {
        let run = try runCLI(["--version"], environment: ["PATH": "/usr/bin:/bin"])

        XCTAssertEqual(run.exitCode, 0)
        XCTAssertEqual(run.stdout, "splex \(ControlProtocol.cliVersion)（協定 \(ControlProtocol.version)）\n")
        XCTAssertEqual(run.stderr, "")
    }

    func testHelpWorksWithoutVariables() throws {
        let run = try runCLI(["--help"], environment: ["PATH": "/usr/bin:/bin"])

        XCTAssertEqual(run.exitCode, 0)
        XCTAssertEqual(run.stdout, ControlCommandLine.helpText + "\n")
    }

    func testUsageRecordClaudeRunsWithoutService() throws {
        let snapshot = root + "/splex-usage.json"
        let input = #"{"rate_limits":{"five_hour":{"used_percentage":6,"resets_at":1800010000}}}"#

        let run = try runCLI(
            ["usage", "record-claude"],
            environment: ["PATH": "/usr/bin:/bin", "SPLEX_CLAUDE_USAGE_FILE": snapshot], standardInput: input)

        XCTAssertEqual(run.exitCode, 0, run.stderr)
        XCTAssertEqual(run.stdout, "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshot))
    }
}
