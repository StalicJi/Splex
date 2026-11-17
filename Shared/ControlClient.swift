import Darwin
import Foundation

/// 連不到 Splex 時給使用者看的說明；CLI 以結束碼 3 結束。
struct ConnectionFailure: Error {
    let message: String
}

/// `splex` 對 App 的一次呼叫：連線、送一行 JSON、讀回一行 JSON（spec 4.5）。
enum ControlClient {
    static func send(_ request: ControlRequest, socketPath: String) -> Result<ControlResponse, ConnectionFailure> {
        Result { () throws(ConnectionFailure) -> ControlResponse in
            let line = try encodeLine(request)
            let fd = try connect(to: socketPath)
            defer { close(fd) }
            // 不半關閉：App 在 `wait` 期間靠這條連線的 EOF 判斷 CLI 是否已離開。
            // 寫入失敗（例如 App 回 `busy` 後先關閉）不中止，回應可能已經在接收緩衝區裡。
            writeAll(fd, line)
            return try readResponse(fd, for: request.command, socketPath: socketPath)
        }
    }

    private static func encodeLine(_ request: ControlRequest) throws(ConnectionFailure) -> Data {
        guard var line = try? ControlProtocol.makeEncoder().encode(request) else {
            throw ConnectionFailure(message: "無法把請求編碼成 JSON")
        }
        line.append(0x0A)
        return line
    }

    private static func connect(to path: String) throws(ConnectionFailure) -> Int32 {
        var address = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else {
            throw ConnectionFailure(message: "無法連線到 \(path)：路徑超過 Unix socket 的長度上限（\(capacity - 1) bytes）")
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.utf8.enumerated() { buffer[index] = byte }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw describeConnectError(errno, path: path) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let failure = describeConnectError(errno, path: path)
            close(fd)
            throw failure
        }
        return fd
    }

    /// 說明依 spec 4.4：沒在執行（或屬於已結束的 Splex）、沙箱擋住 socket，其他情況附系統訊息。
    private static func describeConnectError(_ code: Int32, path: String) -> ConnectionFailure {
        switch code {
        case ENOENT, ECONNREFUSED:
            ConnectionFailure(message: "Splex 沒有在執行，或這個終端機屬於已經結束的 Splex（\(path)）")
        case EPERM, EACCES:
            ConnectionFailure(message: "無法連線到 \(path)：權限被拒；若在 Claude Code 沙箱中，請允許這個 Unix socket")
        default:
            ConnectionFailure(message: "無法連線到 \(path)：\(String(cString: strerror(code)))")
        }
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, base + offset, buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { return }
                offset += written
            }
        }
    }

    /// 不設逾時（`wait` 可能等 30 分鐘以上），讀到第一個換行就停，不等對方關閉。
    private static func readResponse(_ fd: Int32, for command: ControlCommand, socketPath: String) throws(ConnectionFailure) -> ControlResponse {
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !received.contains(0x0A) {
            let count = read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 {
                throw ConnectionFailure(message: "讀取 Splex 的回應失敗（\(socketPath)）：\(String(cString: strerror(errno)))")
            }
            if count == 0 {
                throw ConnectionFailure(message: "Splex 在回應前關閉了連線（\(socketPath)），可能已經結束；請確認 Splex 仍在執行後再試一次")
            }
            received.append(contentsOf: chunk[0..<count])
        }
        let line = received.prefix { $0 != 0x0A }
        do {
            return try ControlResponse.decode(Data(line), for: command)
        } catch {
            throw ConnectionFailure(message: "看不懂 Splex 的回應（\(socketPath)）；CLI 與 App 的版本可能不一致，請重開 Splex")
        }
    }
}
