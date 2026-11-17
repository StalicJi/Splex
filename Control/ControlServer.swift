import Darwin
import Foundation
import os

/// server 交給 handler 的介面；App 端由 `@MainActor` 的 `ControlCommandHandler` 實作。
protocol ControlRequestHandling: Sendable {
    func handle(_ request: ControlRequest) async -> ControlResponse
    /// 回傳的 ID 給斷線時 `cancelWait` 用；請求不合格時為 nil，結果 Task 直接帶錯誤回應。
    func startWait(_ request: ControlRequest) async -> (UUID?, Task<ControlResponse, Never>)
    func cancelWait(_ id: UUID) async
}

/// 在背景佇列 accept、讀一行 JSON、交給 handler、寫回一行後關閉（spec 4.5、5、6.5）。
///
/// 所有 socket 都是 non-blocking，事件由 `DispatchSource` 驅動，佇列上不會卡住；
/// 連線狀態只在 `queue` 上讀寫。`start()` 之後到 `stop()` 之前，dispatch source 會持有 server。
final class ControlServer: @unchecked Sendable {
    private static let badRequestMessage = "請求不是合法的 JSON，或缺少必要欄位。"
    private static let tooLargeMessage = "請求超過 256 KiB。"
    private static let busyMessage = "Splex 忙碌中，稍後再試"

    private let socket: ListeningSocket
    private let maxConnections: Int
    private let readTimeout: TimeInterval
    private let handler: ControlRequestHandling
    private let queue = DispatchQueue(label: "Splex.ControlServer")
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.splex.Splex", category: "Control")

    // 以下只在 queue 上讀寫。
    private var acceptSource: DispatchSourceRead?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var isStopped = false

    init(socket: ListeningSocket, maxConnections: Int = 16, readTimeout: TimeInterval = 5, handler: ControlRequestHandling) {
        self.socket = socket
        self.maxConnections = maxConnections
        self.readTimeout = readTimeout
        self.handler = handler
    }

    /// 回傳 false 代表沒有開始 accept；呼叫端要關掉 socket，否則 CLI 連得上卻沒人回應。
    @discardableResult
    func start() -> Bool {
        dispatchPrecondition(condition: .notOnQueue(queue))
        return queue.sync {
            guard acceptSource == nil, !isStopped else { return false }
            // 監看 dup 出來的 fd，由 cancel handler 關閉：`ListeningSocket.close()` 不必等 source 收尾。
            let listenFD = dup(socket.fd)
            guard listenFD >= 0 else {
                logger.error("無法啟動控制服務：dup 失敗 \(String(cString: strerror(errno)), privacy: .public)")
                return false
            }
            guard Self.setFlags(listenFD) else {
                logger.error("無法啟動控制服務：設定 socket 失敗 \(String(cString: strerror(errno)), privacy: .public)")
                close(listenFD)
                return false
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
            source.setEventHandler { self.acceptPending(on: listenFD) }
            source.setCancelHandler { close(listenFD) }
            acceptSource = source
            source.resume()
            return true
        }
    }

    /// 停止 accept 並關閉所有連線（等待中的 CLI 會看到連線中斷）；之後才能 `ListeningSocket.close()`。
    /// 不取消已登記的等待：這只在 App 結束時呼叫（spec 6.5），continuation 與 activity 隨行程一起收掉。
    func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            isStopped = true
            acceptSource?.cancel()
            acceptSource = nil
            Array(connections.values).forEach(closeConnection)
        }
    }

    // MARK: - accept

    private func acceptPending(on listenFD: Int32) {
        while !isStopped {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            admit(fd)
        }
    }

    private func admit(_ fd: Int32) {
        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
              Self.setFlags(fd)
        else {
            close(fd)
            return
        }
        // 別的帳號連進來：不回應，直接關閉。
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            return
        }
        guard connections.count < maxConnections else {
            // 一行很短，剛建立的連線送得出去；送不出去也照樣關閉。
            let line = Self.encodeLine(.failure(.busy, Self.busyMessage))
            _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
            return
        }
        let connection = Connection(fd: fd, peerPID: Self.peerPID(of: fd))
        connections[ObjectIdentifier(connection)] = connection
        startReading(connection)
    }

    /// non-blocking、exec 時關閉（終端機的子程序不能繼承控制連線）。
    private static func setFlags(_ fd: Int32) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 && fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
    }

    private static func peerPID(of fd: Int32) -> Int32? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 ? pid : nil
    }

    // MARK: - 讀取

    private func startReading(_ connection: Connection) {
        let source = DispatchSource.makeReadSource(fileDescriptor: connection.fd, queue: queue)
        source.setEventHandler { self.readAvailable(connection) }
        source.setCancelHandler { self.sourceCancelled(connection) }
        connection.readSource = source
        connection.openSources += 1
        source.resume()
        armTimer(connection)
    }

    /// 讀取與寫回各自有 `readTimeout` 的期限；到期直接關閉，不回應。
    private func armTimer(_ connection: Connection) {
        connection.timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + readTimeout)
        timer.setEventHandler { self.closeConnection(connection) }
        connection.timer = timer
        timer.resume()
    }

    private func readAvailable(_ connection: Connection) {
        var chunk = [UInt8](repeating: 0, count: 16_384)
        let count = read(connection.fd, &chunk, chunk.count)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard count > 0 else { return peerLeft(connection) }
        // 第一行之後的位元組一律丟掉，但仍要讀走，才知道對方何時離開。
        guard connection.phase == .reading else { return }

        let previousCount = connection.buffer.count
        connection.buffer.append(contentsOf: chunk[0..<count])
        let newline = connection.buffer[previousCount...].firstIndex(of: 0x0A)
        let lineLength = newline ?? connection.buffer.count
        if lineLength > ControlProtocol.maxRequestBytes {
            respond(.failure(.tooLarge, Self.tooLargeMessage), to: connection)
        } else if let newline {
            let line = Data(connection.buffer[..<newline])
            connection.buffer = []
            dispatch(line, from: connection)
        }
    }

    /// 讀到 EOF 或錯誤：對方已離開。只有等待中的 `task.wait`／`tab.wait` 會被取消；`task.new`、`tab.new` 交給 handler 後一定跑完。
    private func peerLeft(_ connection: Connection) {
        switch connection.phase {
        case .reading, .writing, .closed:
            closeConnection(connection)
        case .handling:
            connection.peerGone = true
            connection.readSource?.cancel()
            cancelWaitIfPeerGone(connection)
        }
    }

    // MARK: - 解碼與交給 handler

    private enum Decoded {
        case request(ControlRequest)
        case rejected(ControlResponse, command: String?)
    }

    /// 先只讀 `version`（與記 log 用的指令名稱），版本不同時不解其餘欄位。
    private struct Envelope: Decodable {
        let version: Int
        let command: String?

        private enum CodingKeys: String, CodingKey { case version, command }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            command = try? container.decode(String.self, forKey: .command)
        }
    }

    private static func decode(_ line: Data) -> Decoded {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: line) else {
            return .rejected(.failure(.badRequest, badRequestMessage), command: nil)
        }
        let versions = "App 支援協定 \(ControlProtocol.version)，請求是 \(envelope.version)"
        guard envelope.version == ControlProtocol.version else {
            return .rejected(.failure(.unsupported, "\(versions)；請重開 Splex"), command: envelope.command)
        }
        do {
            return .request(try decoder.decode(ControlRequest.self, from: line))
        } catch ControlDecodingError.unsupportedCommand(let name) {
            return .rejected(.failure(.unsupported, "App 不支援指令 \(name)（\(versions)）；請重開 Splex"), command: name)
        } catch {
            return .rejected(.failure(.badRequest, badRequestMessage), command: envelope.command)
        }
    }

    private func dispatch(_ line: Data, from connection: Connection) {
        connection.phase = .handling
        connection.timer?.cancel()
        connection.timer = nil
        switch Self.decode(line) {
        case .rejected(let response, let command):
            connection.commandName = command
            respond(response, to: connection)
        case .request(var request):
            request.peerPID = connection.peerPID
            connection.commandName = request.command.wireName
            let received = request
            let handler = handler
            if received.command.isWait {
                Task {
                    let (waiterID, result) = await handler.startWait(received)
                    self.queue.async { self.waitRegistered(waiterID, for: connection) }
                    let response = await result.value
                    self.queue.async { self.respond(response, to: connection) }
                }
            } else {
                Task {
                    let response = await handler.handle(received)
                    self.queue.async { self.respond(response, to: connection) }
                }
            }
        }
    }

    private func waitRegistered(_ waiterID: UUID?, for connection: Connection) {
        connection.waiterID = waiterID
        cancelWaitIfPeerGone(connection)
    }

    /// 斷線可能比 handler 登記完成還早，兩邊都會呼叫這裡；`cancelRequested` 保證只取消一次。
    private func cancelWaitIfPeerGone(_ connection: Connection) {
        guard connection.peerGone, !connection.cancelRequested, let waiterID = connection.waiterID else { return }
        connection.cancelRequested = true
        let handler = handler
        Task { await handler.cancelWait(waiterID) }
    }

    // MARK: - 寫回

    private func respond(_ response: ControlResponse, to connection: Connection) {
        guard connection.phase == .reading || connection.phase == .handling else { return }
        if case .failure(let code, _) = response, code == .unauthorized || code == .unsupported {
            let peer = connection.peerPID.map(String.init) ?? "-"
            logger.notice("""
                拒絕請求 code=\(code.rawValue, privacy: .public) command=\(connection.commandName ?? "-", privacy: .public) \
                peer=\(peer, privacy: .public)
                """)
        }
        // 對方已離開（例如被取消的 wait）：結果不寫出。
        guard !connection.peerGone else { return closeConnection(connection) }
        connection.phase = .writing
        connection.pendingOutput = Self.encodeLine(response)
        armTimer(connection)
        flush(connection)
    }

    private static func encodeLine(_ response: ControlResponse) -> Data {
        var line = (try? ControlProtocol.makeEncoder().encode(response))
            ?? Data(#"{"error":{"code":"internal","message":"回應無法編碼"},"ok":false}"#.utf8)
        line.append(0x0A)
        return line
    }

    private func flush(_ connection: Connection) {
        while !connection.pendingOutput.isEmpty {
            let written = connection.pendingOutput.withUnsafeBytes { write(connection.fd, $0.baseAddress, $0.count) }
            if written > 0 {
                connection.pendingOutput.removeFirst(written)
            } else if written < 0 && errno == EINTR {
                continue
            } else if written < 0 && errno == EAGAIN {
                return waitUntilWritable(connection)
            } else {
                return closeConnection(connection)
            }
        }
        closeConnection(connection)
    }

    private func waitUntilWritable(_ connection: Connection) {
        guard connection.writeSource == nil else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: connection.fd, queue: queue)
        source.setEventHandler { self.flush(connection) }
        source.setCancelHandler { self.sourceCancelled(connection) }
        connection.writeSource = source
        connection.openSources += 1
        source.resume()
    }

    // MARK: - 關閉

    /// fd 要等監看它的 source 都收尾（cancel handler 執行完）才能關，否則 dispatch 可能監看到重複使用的 fd。
    private func closeConnection(_ connection: Connection) {
        guard connection.phase != .closed else { return }
        connection.phase = .closed
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.timer?.cancel()
        connection.timer = nil
        if connection.openSources == 0 {
            Darwin.close(connection.fd)
        } else {
            connection.readSource?.cancel()
            connection.writeSource?.cancel()
        }
    }

    private func sourceCancelled(_ connection: Connection) {
        connection.openSources -= 1
        if connection.openSources == 0 && connection.phase == .closed { Darwin.close(connection.fd) }
    }
}

/// 一條連線的狀態；只在 server 的 queue 上讀寫。
private final class Connection: @unchecked Sendable {
    enum Phase { case reading, handling, writing, closed }

    let fd: Int32
    let peerPID: Int32?
    var phase = Phase.reading
    var buffer: [UInt8] = []
    var pendingOutput = Data()
    var commandName: String?
    var waiterID: UUID?
    var peerGone = false
    var cancelRequested = false
    var readSource: DispatchSourceRead?
    var writeSource: DispatchSourceWrite?
    var timer: DispatchSourceTimer?
    /// 監看這個 fd、cancel handler 還沒執行的 source 數；歸零且已關閉時才關 fd。
    var openSources = 0

    init(fd: Int32, peerPID: Int32?) {
        self.fd = fd
        self.peerPID = peerPID
    }
}
