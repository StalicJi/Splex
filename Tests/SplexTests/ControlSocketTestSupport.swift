import Darwin
import Foundation
import XCTest
@testable import Splex

/// socket 測試共用：短路徑的暫存目錄、直接 bind 一個 socket、阻塞式的測試用 client。
enum ControlSocketTestSupport {
    struct SocketError: Error, CustomStringConvertible {
        let operation: String
        let code: Int32

        var description: String { "\(operation) 失敗：\(String(cString: strerror(code)))" }
    }

    /// `mkdtemp("/tmp/splex-XXXXXX")`：路徑要夠短，才放得進 `sun_path`（spec 8）。
    static func makeTemporaryDirectory() throws -> String {
        var template = Array("/tmp/splex-XXXXXX".utf8CString)
        guard let created = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress) }) else {
            throw SocketError(operation: "mkdtemp", code: errno)
        }
        return String(cString: created)
    }

    static func makeAddress(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.utf8.prefix(buffer.count - 1).enumerated() { buffer[index] = byte }
        }
        return address
    }

    /// 在 `path` bind 一個 socket（不 listen）後回傳 fd；呼叫端負責關閉。
    static func bindSocket(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError(operation: "socket", code: errno) }
        var address = makeAddress(path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw SocketError(operation: "bind", code: code)
        }
        return fd
    }

    static func identity(of path: String) -> (device: dev_t, inode: ino_t)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return (info.st_dev, info.st_ino)
    }

    static func permissions(of path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & 0o777
    }
}

/// 阻塞式 client，讀寫都有逾時，測試不會卡住。
final class ControlTestClient {
    private(set) var fd: Int32

    init(path: String, receiveTimeout: TimeInterval = 3) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlSocketTestSupport.SocketError(operation: "socket", code: errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Int(receiveTimeout), tv_usec: Int32((receiveTimeout - floor(receiveTimeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = ControlSocketTestSupport.makeAddress(path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close()
            throw ControlSocketTestSupport.SocketError(operation: "connect", code: code)
        }
    }

    deinit { close() }

    /// 寫入失敗（對方已關閉）時停下，不丟錯：之後仍要讀回應。
    func send(_ data: Data) {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { return }
                offset += written
            }
        }
    }

    func send(_ text: String) { send(Data(text.utf8)) }

    func send(_ request: ControlRequest) throws {
        var data = try ControlProtocol.makeEncoder().encode(request)
        data.append(0x0A)
        send(data)
    }

    /// 讀到對方關閉、出錯或逾時為止。
    func readToEnd() -> Data {
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return received }
            received.append(contentsOf: chunk[0..<count])
        }
    }

    /// 回應必須剛好是一行，以 `\n` 結尾。
    func readResponse(for command: ControlCommand = .taskList, file: StaticString = #filePath, line: UInt = #line) throws -> ControlResponse {
        let data = readToEnd()
        XCTAssertEqual(data.last, 0x0A, "回應沒有以換行結尾", file: file, line: line)
        XCTAssertEqual(data.filter { $0 == 0x0A }.count, 1, "回應不只一行", file: file, line: line)
        return try ControlResponse.decode(Data(data.dropLast()), for: command)
    }

    func close() {
        guard fd >= 0 else { return }
        Darwin.close(fd)
        fd = -1
    }
}
