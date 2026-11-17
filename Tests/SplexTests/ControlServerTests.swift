import Darwin
import XCTest
@testable import Splex

/// 真的 socket：一行進一行出、大小與連線數上限、讀取逾時、`task.wait` 斷線取消（spec 4.5、4.6、6.5）。
final class ControlServerTests: XCTestCase {
    /// 放行前 `wait()` 一直等；用來讓 handler 卡在處理中。
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if isOpen { return true }
                    waiters.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func open() {
            let pending = lock.withLock {
                isOpen = true
                defer { waiters = [] }
                return waiters
            }
            pending.forEach { $0.resume() }
        }
    }

    /// 替身 handler：記錄收到的請求與取消；`task.wait` 一直等到被取消。
    private final class FakeHandler: ControlRequestHandling, @unchecked Sendable {
        static let cancelledResult = ControlResponse.wait(ControlWaitResult(tasks: [], gone: [], timedOut: true))

        let waitID = UUID()
        private let response: ControlResponse
        private let handleGate: Gate?
        private let onHandled: (@Sendable () -> Void)?
        private let onStartWait: (@Sendable () -> Void)?
        private let onCancelWait: (@Sendable (UUID) -> Void)?
        private let lock = NSLock()
        private var receivedRequests: [ControlRequest] = []
        private var cancelledIDs: [UUID] = []
        private var waitContinuation: CheckedContinuation<ControlResponse, Never>?
        private var earlyResult: ControlResponse?

        init(
            response: ControlResponse = .tasks([]), handleGate: Gate? = nil, onHandled: (@Sendable () -> Void)? = nil,
            onStartWait: (@Sendable () -> Void)? = nil, onCancelWait: (@Sendable (UUID) -> Void)? = nil
        ) {
            self.response = response
            self.handleGate = handleGate
            self.onHandled = onHandled
            self.onStartWait = onStartWait
            self.onCancelWait = onCancelWait
        }

        var requests: [ControlRequest] { lock.withLock { receivedRequests } }
        var cancelled: [UUID] { lock.withLock { cancelledIDs } }

        func handle(_ request: ControlRequest) async -> ControlResponse {
            lock.withLock { receivedRequests.append(request) }
            await handleGate?.wait()
            onHandled?()
            return response
        }

        func startWait(_ request: ControlRequest) async -> (UUID?, Task<ControlResponse, Never>) {
            lock.withLock { receivedRequests.append(request) }
            let result = Task { await withCheckedContinuation { continuation in self.parkWait(continuation) } }
            onStartWait?()
            return (waitID, result)
        }

        func cancelWait(_ id: UUID) async {
            lock.withLock { cancelledIDs.append(id) }
            deliver(Self.cancelledResult)
            onCancelWait?(id)
        }

        /// 模擬協調器完成等待（不是取消）。
        func finishWait(with response: ControlResponse) {
            deliver(response)
        }

        /// 結果可能比 Task 開始執行還早到：先存起來，`parkWait` 時直接結束。
        private func deliver(_ response: ControlResponse) {
            let parked: CheckedContinuation<ControlResponse, Never>? = lock.withLock {
                guard let parked = waitContinuation else {
                    if earlyResult == nil { earlyResult = response }
                    return nil
                }
                waitContinuation = nil
                return parked
            }
            parked?.resume(returning: response)
        }

        private func parkWait(_ continuation: CheckedContinuation<ControlResponse, Never>) {
            let early: ControlResponse? = lock.withLock {
                if let earlyResult { return earlyResult }
                waitContinuation = continuation
                return nil
            }
            if let early { continuation.resume(returning: early) }
        }
    }

    private var root: String!
    private var socket: ListeningSocket!
    private var server: ControlServer?

    private var socketPath: String { socket.path }

    override func setUpWithError() throws {
        root = try ControlSocketTestSupport.makeTemporaryDirectory()
        let directory = URL(fileURLWithPath: root + "/control", isDirectory: true)
        guard case .ready(let socket) = ControlEndpoint.prepare(directory: directory) else {
            throw ControlSocketTestSupport.SocketError(operation: "prepare", code: 0)
        }
        self.socket = socket
        XCTAssertLessThan(socket.path.utf8.count, 104)
    }

    override func tearDownWithError() throws {
        server?.stop()
        server = nil
        socket?.close()
        if let root { try? FileManager.default.removeItem(atPath: root) }
    }

    private func startServer(
        _ handler: FakeHandler, maxConnections: Int = 16, readTimeout: TimeInterval = 5
    ) {
        let server = ControlServer(socket: socket, maxConnections: maxConnections, readTimeout: readTimeout, handler: handler)
        server.start()
        self.server = server
    }

    private func request(_ command: ControlCommand, version: Int = ControlProtocol.version) -> ControlRequest {
        ControlRequest(version: version, token: String(repeating: "a", count: 64), cwd: "/w/app", command: command)
    }

    private func assertFailure(
        _ response: ControlResponse, _ code: ControlErrorCode, containing text: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .failure(let actualCode, let message) = response else {
            return XCTFail("應該失敗，實際是 \(response)", file: file, line: line)
        }
        XCTAssertEqual(actualCode, code, message, file: file, line: line)
        if let text { XCTAssertTrue(message.contains(text), message, file: file, line: line) }
    }

    // MARK: - 一行進、一行出

    func testStartFailureReturnsFalse() throws {
        let identity = try XCTUnwrap(SocketIdentity(path: socket.path))
        let brokenSocket = ListeningSocket(fd: -1, path: socket.path, lockFD: -1, identity: identity)
        let broken = ControlServer(socket: brokenSocket, handler: FakeHandler())

        XCTAssertFalse(broken.start(), "dup 失敗時要讓呼叫端知道，才能關掉 socket")
    }

    func testRoundTripsOneLine() throws {
        let summary = ControlTaskSummary(
            id: UUID().uuidString, name: "fix-login", agentType: .claude, branch: "task/fix-login", worktreePath: "/w/fix-login",
            state: "working", agent: "running", reason: nil, openedBy: OpenedBy(workspaceName: "app"),
            createdAt: Date(timeIntervalSince1970: 1_792_670_400))
        let handler = FakeHandler(response: .tasks([summary]))
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)
        var line = try ControlProtocol.makeEncoder().encode(request(.taskList))
        line.append(contentsOf: Array("\n多出來的位元組不理會".utf8))

        client.send(line)

        XCTAssertEqual(try client.readResponse(), .tasks([summary]))
        let received = try XCTUnwrap(handler.requests.first)
        XCTAssertEqual(handler.requests.count, 1)
        XCTAssertEqual(received.command, .taskList)
        XCTAssertEqual(received.peerPID, getpid(), "server 以 LOCAL_PEERPID 補上對方的 pid")
    }

    func testBadJSONIsBadRequest() throws {
        let handler = FakeHandler()
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)

        client.send("這不是 JSON\n")

        assertFailure(try client.readResponse(), .badRequest)
        XCTAssertTrue(handler.requests.isEmpty)
    }

    func testMissingFieldIsBadRequest() throws {
        let handler = FakeHandler()
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)

        client.send(#"{"version":\#(ControlProtocol.version),"command":"task.list","arguments":{}}"# + "\n")

        assertFailure(try client.readResponse(), .badRequest)
    }

    func testOtherVersionIsUnsupportedBeforeDecodingTheRest() throws {
        let handler = FakeHandler()
        startServer(handler)

        // 版本不同時其餘欄位可能是看不懂的格式，不能因此變成 bad_request；每條連線只處理一個請求。
        for other in [ControlProtocol.version - 1, ControlProtocol.version + 1] {
            let client = try ControlTestClient(path: socketPath)
            client.send(#"{"version":\#(other),"command":{"name":"task.list"}}"# + "\n")

            assertFailure(
                try client.readResponse(), .unsupported,
                containing: "App 支援協定 \(ControlProtocol.version)，請求是 \(other)；請重開 Splex")
        }
        XCTAssertTrue(handler.requests.isEmpty)
    }

    func testUnknownCommandIsUnsupported() throws {
        let handler = FakeHandler()
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)

        client.send(#"{"version":\#(ControlProtocol.version),"token":"t","cwd":"/","command":"task.merge","arguments":{}}"# + "\n")

        let response = try client.readResponse()
        assertFailure(response, .unsupported, containing: "請重開 Splex")
        assertFailure(response, .unsupported, containing: "App 不支援指令 task.merge")
        XCTAssertTrue(handler.requests.isEmpty)
    }

    // MARK: - 上限與逾時

    func testTooLargeRequest() throws {
        let handler = FakeHandler()
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)

        client.send(Data(repeating: UInt8(ascii: "a"), count: ControlProtocol.maxRequestBytes + 1))

        assertFailure(try client.readResponse(), .tooLarge)
        XCTAssertTrue(handler.requests.isEmpty)
    }

    func testBusyBeyondLimit() throws {
        let handler = FakeHandler()
        startServer(handler, maxConnections: 1)
        let holder = try ControlTestClient(path: socketPath)

        let rejected = try ControlTestClient(path: socketPath)

        assertFailure(try rejected.readResponse(), .busy, containing: "Splex 忙碌中，稍後再試")
        try holder.send(request(.taskList))
        XCTAssertEqual(try holder.readResponse(), .tasks([]), "佔著名額的連線不受影響")
    }

    func testReadTimeoutCloses() throws {
        let handler = FakeHandler()
        startServer(handler, readTimeout: 0.2)
        let client = try ControlTestClient(path: socketPath)
        let started = Date()

        client.send(#"{"version":\#(ControlProtocol.version)"#)

        XCTAssertEqual(client.readToEnd(), Data(), "逾時直接關閉，不回應")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5, "應該是逾時關閉，不是 client 的讀取逾時")
        XCTAssertTrue(handler.requests.isEmpty)
    }

    // MARK: - 對方斷線

    func testPeerCloseDuringWaitCancels() throws {
        let registered = expectation(description: "startWait")
        let cancelled = expectation(description: "cancelWait")
        let handler = FakeHandler(onStartWait: { registered.fulfill() }, onCancelWait: { _ in cancelled.fulfill() })
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)
        try client.send(request(.taskWait(ids: [UUID().uuidString], timeout: 1800)))
        wait(for: [registered], timeout: 2)

        client.close()

        wait(for: [cancelled], timeout: 2)
        XCTAssertEqual(handler.cancelled, [handler.waitID], "只取消一次")
    }

    func testTabWaitIsCancelledWhenPeerDisconnects() throws {
        let registered = expectation(description: "startWait")
        let cancelled = expectation(description: "cancelWait")
        let handler = FakeHandler(onStartWait: { registered.fulfill() }, onCancelWait: { _ in cancelled.fulfill() })
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)
        try client.send(request(.tabWait(ids: [UUID().uuidString], timeout: 1800)))
        wait(for: [registered], timeout: 2)

        client.close()

        wait(for: [cancelled], timeout: 2)
        XCTAssertEqual(handler.cancelled, [handler.waitID], "tab.wait 和 task.wait 一樣在斷線時取消")
    }

    func testPeerCloseBeforeWaitIsRegisteredStillCancels() throws {
        let cancelled = expectation(description: "cancelWait")
        let handler = FakeHandler(onCancelWait: { _ in cancelled.fulfill() })
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)

        try client.send(request(.taskWait(ids: [UUID().uuidString], timeout: 1800)))
        client.close()

        wait(for: [cancelled], timeout: 2)
        XCTAssertEqual(handler.cancelled, [handler.waitID])
    }

    func testPeerCloseDuringTaskNewDoesNotCancel() throws {
        let gate = Gate()
        let handled = expectation(description: "handle 跑完")
        let cancelled = expectation(description: "不應取消")
        cancelled.isInverted = true
        let handler = FakeHandler(handleGate: gate, onHandled: { handled.fulfill() }, onCancelWait: { _ in cancelled.fulfill() })
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)
        try client.send(request(.taskNew(TaskNewArguments(name: "fix-login", prompt: "把登入修好", base: nil, repo: nil))))

        client.close()
        gate.open()

        wait(for: [handled, cancelled], timeout: 0.5)
        XCTAssertTrue(handler.cancelled.isEmpty)
    }

    func testWaitAnswersWhenPeerStays() throws {
        let registered = expectation(description: "startWait")
        let handler = FakeHandler(onStartWait: { registered.fulfill() })
        startServer(handler)
        let client = try ControlTestClient(path: socketPath)
        try client.send(request(.taskWait(ids: [UUID().uuidString], timeout: 1800)))
        wait(for: [registered], timeout: 2)

        let finished = ControlResponse.wait(ControlWaitResult(tasks: [], gone: ["X"], timedOut: false))
        handler.finishWait(with: finished)

        XCTAssertEqual(try client.readResponse(for: .taskWait(ids: [], timeout: 1)), finished)
        XCTAssertTrue(handler.cancelled.isEmpty)
    }
}
