import Darwin
import XCTest
@testable import Splex

/// 啟動時準備 socket 端點：目錄權限、flock、殘留 socket、只 unlink 自己的 socket（spec 5「socket 端點」）。
final class ControlEndpointTests: XCTestCase {
    private struct NotReady: Error {}

    private var root: String!
    private var prepared: [ListeningSocket] = []

    private var directory: String { root + "/control" }
    private var socketPath: String { directory + "/control.sock" }
    private var lockPath: String { directory + "/control.lock" }

    override func setUpWithError() throws {
        root = try ControlSocketTestSupport.makeTemporaryDirectory()
        XCTAssertLessThan(socketPath.utf8.count, 104)
    }

    override func tearDownWithError() throws {
        prepared.forEach { $0.close() }
        prepared = []
        if let root { try? FileManager.default.removeItem(atPath: root) }
    }

    private func prepare(_ path: String? = nil, file: StaticString = #filePath, line: UInt = #line) -> ControlEndpoint.Preparation {
        let result = ControlEndpoint.prepare(directory: URL(fileURLWithPath: path ?? directory, isDirectory: true))
        if case .ready(let socket) = result { prepared.append(socket) }
        return result
    }

    private func readySocket(file: StaticString = #filePath, line: UInt = #line) throws -> ListeningSocket {
        switch prepare() {
        case .ready(let socket):
            return socket
        case .unavailable(let reason):
            XCTFail("端點應該可用：\(reason)", file: file, line: line)
            throw NotReady()
        }
    }

    private func assertUnavailable(
        _ result: ControlEndpoint.Preparation, file: StaticString = #filePath, line: UInt = #line
    ) {
        if case .ready = result { XCTFail("端點應該拒絕服務", file: file, line: line) }
    }

    private func makeDirectory(_ path: String, mode: mode_t) {
        XCTAssertEqual(mkdir(path, 0o700), 0)
        XCTAssertEqual(chmod(path, mode), 0)
    }

    // MARK: - 路徑

    func testSocketDirectoryIsUnderBundleID() {
        let support = URL(fileURLWithPath: "/Users/me/Library/Application Support", isDirectory: true)

        let directory = ControlEndpoint.socketDirectory(applicationSupport: support, bundleID: "dev.splex.Splex.debug")

        XCTAssertEqual(directory.path, "/Users/me/Library/Application Support/dev.splex.Splex.debug/control")
    }

    func testRejectsTooLongPath() {
        let longDirectory = root + "/" + String(repeating: "d", count: 100)

        assertUnavailable(prepare(longDirectory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: longDirectory), "路徑太長時不碰檔案")
    }

    // MARK: - 目錄

    func testCreatesControlDirectoryAs0700() throws {
        let socket = try readySocket()

        XCTAssertEqual(ControlSocketTestSupport.permissions(of: directory), 0o700)
        XCTAssertEqual(socket.path, socketPath)
    }

    func testTightensOwnDirectoryPermissions() throws {
        makeDirectory(directory, mode: 0o755)

        _ = try readySocket()

        XCTAssertEqual(ControlSocketTestSupport.permissions(of: directory), 0o700)
    }

    func testRejectsSymlinkDirectory() throws {
        let real = root + "/real"
        makeDirectory(real, mode: 0o700)
        XCTAssertEqual(symlink(real, directory), 0)

        assertUnavailable(prepare())

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: real), [], "不在 symlink 指向的目錄建立任何檔案")
    }

    // MARK: - socket

    func testSocketIs0600() throws {
        _ = try readySocket()

        var info = stat()
        XCTAssertEqual(lstat(socketPath, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
    }

    func testListensForConnections() throws {
        _ = try readySocket()

        XCTAssertNoThrow(try ControlTestClient(path: socketPath))
    }

    func testReplacesStaleSocket() throws {
        makeDirectory(directory, mode: 0o700)
        let stale = try ControlSocketTestSupport.bindSocket(at: socketPath)
        close(stale)
        let staleIdentity = try XCTUnwrap(ControlSocketTestSupport.identity(of: socketPath))

        _ = try readySocket()

        let identity = try XCTUnwrap(ControlSocketTestSupport.identity(of: socketPath))
        XCTAssertNotEqual(identity.inode, staleIdentity.inode)
        XCTAssertNoThrow(try ControlTestClient(path: socketPath))
    }

    func testRejectsNonSocketFile() throws {
        makeDirectory(directory, mode: 0o700)
        XCTAssertTrue(FileManager.default.createFile(atPath: socketPath, contents: Data("keep".utf8)))

        assertUnavailable(prepare())

        XCTAssertEqual(FileManager.default.contents(atPath: socketPath), Data("keep".utf8))
    }

    // MARK: - flock 與結束

    func testSecondPreparationIsUnavailableAndLeavesSocket() throws {
        _ = try readySocket()
        let identity = try XCTUnwrap(ControlSocketTestSupport.identity(of: socketPath))

        // flock 屬於 open file description：同一個行程再 open 一次也拿不到鎖。
        assertUnavailable(prepare())

        let after = try XCTUnwrap(ControlSocketTestSupport.identity(of: socketPath))
        XCTAssertEqual(after.inode, identity.inode)
        XCTAssertNoThrow(try ControlTestClient(path: socketPath), "第一個端點仍在服務")
    }

    func testCloseRemovesOwnSocketAndReleasesLock() throws {
        let socket = try readySocket()

        socket.close()

        XCTAssertNil(ControlSocketTestSupport.identity(of: socketPath))
        let lock = open(lockPath, O_RDWR)
        defer { close(lock) }
        XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0, "close 後要釋放 flock")
    }

    func testCloseKeepsReplacedSocket() throws {
        let socket = try readySocket()
        XCTAssertEqual(unlink(socketPath), 0)
        let replacement = try ControlSocketTestSupport.bindSocket(at: socketPath)
        defer { close(replacement) }
        let replacementIdentity = try XCTUnwrap(ControlSocketTestSupport.identity(of: socketPath))

        socket.close()

        let after = try XCTUnwrap(ControlSocketTestSupport.identity(of: socketPath), "別人的 socket 不能被 unlink")
        XCTAssertEqual(after.inode, replacementIdentity.inode)
    }
}
