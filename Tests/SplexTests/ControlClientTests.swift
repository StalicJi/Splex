import Darwin
import XCTest
@testable import Splex

/// CLI 端的連線：errno 對應的說明（spec 4.4）、不半關閉、讀到第一個換行就結束（spec 4.5）。
final class ControlClientTests: XCTestCase {
    /// 只 accept 一條連線的原始 socket server，用來觀察 client 在線路上的行為。
    private final class OneShotServer: @unchecked Sendable {
        struct Observation {
            var request = Data()
            /// 收到請求後一小段時間內讀到 EOF，表示 client 半關閉了。
            var sawHalfClose = false
            /// 回應寫出後讀到 EOF，表示 client 讀完一行就自己關閉連線，不等 server 先關。
            var sawClientClose = false
        }

        enum Behavior {
            /// 讀完一行請求、確認 client 沒有半關閉，再回一行，然後等 client 關閉。
            case readThenRespond(Data)
            /// 不讀請求，直接回一行就關閉（像 `busy`）。
            case respondImmediatelyAndClose(Data)
        }

        let path: String
        private let listenFD: Int32
        private let lock = NSLock()
        private var result = Observation()
        private let finished = DispatchSemaphore(value: 0)

        init(path: String, behavior: Behavior) throws {
            self.path = path
            listenFD = try ControlSocketTestSupport.bindSocket(at: path)
            guard listen(listenFD, 1) == 0 else {
                let code = errno
                Darwin.close(listenFD)
                throw ControlSocketTestSupport.SocketError(operation: "listen", code: code)
            }
            // 測試主執行緒會等這條執行緒，QoS 設成一樣高，避免優先權反轉警告。
            let thread = Thread { [self] in
                serve(behavior)
                finished.signal()
            }
            thread.qualityOfService = .userInteractive
            thread.start()
        }

        /// 等 server 執行緒結束後回傳觀察結果。
        func observation(timeout: TimeInterval = 5) -> Observation? {
            guard finished.wait(timeout: .now() + timeout) == .success else { return nil }
            return lock.withLock { result }
        }

        private func serve(_ behavior: Behavior) {
            defer { Darwin.close(listenFD) }
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            switch behavior {
            case .respondImmediatelyAndClose(let response):
                writeAll(fd, response)
            case .readThenRespond(let response):
                let request = readLine(fd)
                let halfClosed = peerClosed(fd, within: 300)
                lock.withLock {
                    result.request = request
                    result.sawHalfClose = halfClosed
                }
                writeAll(fd, response)
                var byte: UInt8 = 0
                let count = read(fd, &byte, 1)
                lock.withLock { result.sawClientClose = count == 0 }
            }
        }

        private func readLine(_ fd: Int32) -> Data {
            var received = Data()
            var byte: UInt8 = 0
            while read(fd, &byte, 1) == 1 {
                received.append(byte)
                if byte == 0x0A { break }
            }
            return received
        }

        private func peerClosed(_ fd: Int32, within milliseconds: Int32) -> Bool {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, milliseconds) > 0 else { return false }
            var byte: UInt8 = 0
            return recv(fd, &byte, 1, MSG_PEEK) == 0
        }

        private func writeAll(_ fd: Int32, _ data: Data) {
            data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    guard written > 0 else { return }
                    offset += written
                }
            }
        }
    }

    private var root: String!

    override func setUpWithError() throws {
        root = try ControlSocketTestSupport.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        guard let root else { return }
        chmod(root + "/locked", 0o700)
        try? FileManager.default.removeItem(atPath: root)
    }

    private func request(_ command: ControlCommand = .taskList) -> ControlRequest {
        ControlRequest(version: ControlProtocol.version, token: String(repeating: "b", count: 64), cwd: "/w/app", command: command)
    }

    private func line(_ response: ControlResponse) throws -> Data {
        var data = try ControlProtocol.makeEncoder().encode(response)
        data.append(0x0A)
        return data
    }

    private func failureMessage(
        _ result: Result<ControlResponse, ConnectionFailure>, file: StaticString = #filePath, line: UInt = #line
    ) -> String {
        guard case .failure(let failure) = result else {
            XCTFail("應該連線失敗，實際是 \(result)", file: file, line: line)
            return ""
        }
        return failure.message
    }

    // MARK: - errno 對應的說明

    func testMissingSocketExplainsNotRunning() {
        let path = root + "/control.sock"

        let message = failureMessage(ControlClient.send(request(), socketPath: path))

        XCTAssertEqual(message, "Splex 沒有在執行，或這個終端機屬於已經結束的 Splex（\(path)）")
    }

    func testRefusedConnectionExplainsNotRunning() throws {
        let path = root + "/control.sock"
        let boundFD = try ControlSocketTestSupport.bindSocket(at: path)
        defer { close(boundFD) }

        let message = failureMessage(ControlClient.send(request(), socketPath: path))

        XCTAssertEqual(message, "Splex 沒有在執行，或這個終端機屬於已經結束的 Splex（\(path)）")
    }

    func testRefusedPermissionMentionsSandbox() throws {
        let locked = root + "/locked"
        XCTAssertEqual(mkdir(locked, 0o700), 0)
        let path = locked + "/control.sock"
        let boundFD = try ControlSocketTestSupport.bindSocket(at: path)
        defer { close(boundFD) }
        listen(boundFD, 1)
        XCTAssertEqual(chmod(locked, 0o000), 0)

        let message = failureMessage(ControlClient.send(request(), socketPath: path))

        XCTAssertEqual(message, "無法連線到 \(path)：權限被拒；若在 Claude Code 沙箱中，請允許這個 Unix socket")
    }

    func testOtherErrorsIncludeSystemDescriptionAndPath() throws {
        let file = root + "/plain-file"
        XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: Data()))
        let path = file + "/control.sock"

        let message = failureMessage(ControlClient.send(request(), socketPath: path))

        XCTAssertEqual(message, "無法連線到 \(path)：\(String(cString: strerror(ENOTDIR)))")
    }

    func testTooLongPathIsReportedWithoutConnecting() {
        let path = root + "/" + String(repeating: "x", count: 120)

        let message = failureMessage(ControlClient.send(request(), socketPath: path))

        XCTAssertTrue(message.hasPrefix("無法連線到 \(path)："), message)
    }

    // MARK: - 線路上的行為

    func testStopsAtFirstNewlineWithoutHalfClosing() throws {
        let response = ControlResponse.wait(ControlWaitResult(tasks: [], gone: [], timedOut: false))
        let server = try OneShotServer(path: root + "/control.sock", behavior: .readThenRespond(try line(response)))

        let result = ControlClient.send(request(.taskWait(ids: ["A"], timeout: 5)), socketPath: server.path)

        XCTAssertEqual(try result.get(), response)
        let observation = try XCTUnwrap(server.observation())
        XCTAssertEqual(observation.request.last, 0x0A)
        XCTAssertEqual(
            try JSONDecoder().decode(ControlRequest.self, from: observation.request.dropLast()),
            request(.taskWait(ids: ["A"], timeout: 5)))
        XCTAssertFalse(observation.sawHalfClose, "送出請求後不得 shutdown(SHUT_WR)")
        XCTAssertTrue(observation.sawClientClose, "讀到一行就要結束，不等 server 關閉")
    }

    /// 請求大到塞不進 socket 緩衝區，server 沒讀就回應並關閉：寫入失敗，仍要讀到那一行回應。
    func testStillReadsResponseWhenWriteFails() throws {
        let busy = ControlResponse.failure(.busy, "Splex 忙碌中，稍後再試")
        let server = try OneShotServer(path: root + "/control.sock", behavior: .respondImmediatelyAndClose(try line(busy)))
        let largePrompt = String(repeating: "描", count: 20_000)

        let result = ControlClient.send(
            request(.taskNew(TaskNewArguments(name: "big", prompt: largePrompt, base: nil, repo: nil))), socketPath: server.path)

        XCTAssertEqual(try result.get(), busy)
        XCTAssertNotNil(server.observation())
    }

    func testClosingWithoutResponseIsAConnectionFailure() throws {
        let server = try OneShotServer(path: root + "/control.sock", behavior: .respondImmediatelyAndClose(Data()))

        let message = failureMessage(ControlClient.send(request(), socketPath: server.path))

        XCTAssertTrue(message.contains(server.path), message)
        XCTAssertNotNil(server.observation())
    }
}
