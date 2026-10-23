import Darwin
import Foundation

/// App 啟動時（任何終端機啟動前）準備控制用的 Unix socket（spec 5「socket 端點」）。
///
/// 只要有一條規則不成立就整個不服務（`.unavailable`），由呼叫端記 log、不注入 `SPLEX_*`。
enum ControlEndpoint {
    enum Preparation {
        case ready(ListeningSocket)
        case unavailable(String)
    }

    static let socketFileName = "control.sock"
    static let lockFileName = "control.lock"

    /// 拒絕服務的原因；直接成為 `.unavailable` 的訊息。
    struct Unavailable: Error {
        let reason: String

        init(_ reason: String) { self.reason = reason }

        /// 附上當下 `errno` 的說明。
        static func failed(_ operation: String, _ path: String) -> Unavailable {
            Unavailable("\(operation) \(path) 失敗：\(String(cString: strerror(errno)))")
        }
    }

    /// `sockaddr_un.sun_path` 的大小（含結尾 NUL），macOS 是 104。
    static let maxSocketPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

    static func socketDirectory(applicationSupport: URL, bundleID: String) -> URL {
        applicationSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("control", isDirectory: true)
    }

    static func prepare(directory: URL) -> Preparation {
        let directoryPath = directory.path
        let socketPath = directoryPath + "/" + socketFileName
        guard socketPath.utf8.count < maxSocketPathBytes else {
            return .unavailable("socket 路徑超過 \(maxSocketPathBytes - 1) bytes：\(socketPath)")
        }
        do throws(Unavailable) {
            try prepareDirectory(directoryPath)
            let lockFD = try acquireLock(directoryPath + "/" + lockFileName)
            do throws(Unavailable) {
                try removeStaleSocket(socketPath)
                let (fd, identity) = try bindAndListen(socketPath)
                return .ready(ListeningSocket(fd: fd, path: socketPath, lockFD: lockFD, identity: identity))
            } catch {
                close(lockFD)
                throw error
            }
        } catch {
            return .unavailable(error.reason)
        }
    }

    // MARK: - 步驟

    /// 不用 `umask`（整個行程共用）：建立後一律再 `lstat` 檢查、必要時 `chmod`。
    private static func prepareDirectory(_ path: String) throws(Unavailable) {
        // 第一次啟動時上層的 bundle 目錄可能還不存在；用一般權限建立，已存在就不動它。
        let parent = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        if mkdir(path, 0o700) != 0 && errno != EEXIST { throw .failed("建立資料夾", path) }

        var info = stat()
        guard lstat(path, &info) == 0 else { throw .failed("讀取", path) }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: throw Unavailable("\(path) 是 symlink，不使用")
        case S_IFDIR: break
        default: throw Unavailable("\(path) 不是資料夾")
        }
        guard info.st_uid == getuid() else { throw Unavailable("\(path) 的擁有者不是目前的帳號") }
        if info.st_mode & 0o777 != 0o700, chmod(path, 0o700) != 0 { throw .failed("修改權限", path) }
    }

    /// 拿不到鎖表示同一個 bundle id 的另一個 Splex 正在服務；這時不碰任何既有檔案。
    private static func acquireLock(_ path: String) throws(Unavailable) -> Int32 {
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw .failed("開啟", path) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            let failure = Unavailable.failed("鎖定", path)
            close(fd)
            throw busy ? Unavailable("同一個 bundle id 的另一個 Splex 正在服務") : failure
        }
        return fd
    }

    private static func removeStaleSocket(_ path: String) throws(Unavailable) {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw .failed("讀取", path)
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw Unavailable("\(path) 已存在但不是 socket，不處理") }
        guard unlink(path) == 0 else { throw .failed("移除殘留的", path) }
    }

    /// bind 之後先 `chmod 0600` 再 `listen`，權限收緊前沒有人能連進來。
    private static func bindAndListen(_ path: String) throws(Unavailable) -> (Int32, SocketIdentity) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .failed("建立 socket", path) }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            let failure = Unavailable.failed("設定 socket", path)
            close(fd)
            throw failure
        }
        var address = socketAddress(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let failure = Unavailable.failed("bind", path)
            close(fd)
            throw failure
        }
        let identity = SocketIdentity(path: path)
        guard chmod(path, 0o600) == 0, listen(fd, SOMAXCONN) == 0, let identity else {
            let failure = Unavailable.failed("設定", path)
            unlink(path)
            close(fd)
            throw failure
        }
        return (fd, identity)
    }

    private static func socketAddress(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        // 長度已在 prepare 檢查過；結尾的 NUL 由清零的 sockaddr_un 提供。
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.utf8.enumerated() { buffer[index] = byte }
        }
        return address
    }
}

/// socket 檔案的 `(st_dev, st_ino)`；結束時比對一致才 unlink，不刪掉別人換上的 socket。
struct SocketIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    /// 路徑不存在或不是 socket 時為 nil。
    init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

/// 已經 listen 的 socket，連同 `control.lock` 的 flock；`close()` 之前整個 App 生命週期持有。
final class ListeningSocket: @unchecked Sendable {
    let fd: Int32
    let path: String
    private let lockFD: Int32
    private let identity: SocketIdentity
    private let closeLock = NSLock()
    private var isClosed = false

    init(fd: Int32, path: String, lockFD: Int32, identity: SocketIdentity) {
        self.fd = fd
        self.path = path
        self.lockFD = lockFD
        self.identity = identity
    }

    deinit { close() }

    /// 先確認路徑上仍是自己 bind 的 socket 才 unlink，再關閉 socket、釋放 flock；重複呼叫沒有作用。
    func close() {
        closeLock.withLock {
            guard !isClosed else { return }
            isClosed = true
            if SocketIdentity(path: path) == identity { unlink(path) }
            Darwin.close(fd)
            Darwin.close(lockFD)
        }
    }
}
