import Darwin
import XCTest
@testable import Splex

final class ProcessDetailsTests: XCTestCase {
    func testHasChildProcessesReflectsRealChildren() throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }

        XCTAssertTrue(ProcessDetails.hasChildProcesses(pid: getpid()), "測試程序剛 spawn 了 sleep")
        XCTAssertFalse(ProcessDetails.hasChildProcesses(pid: sleeper.processIdentifier), "sleep 沒有子程序")
    }

    /// 結果決定能不能結束 Shell：查不出來時當成有，寧可多開一個區塊。
    func testInvalidPidCountsAsHavingChildren() {
        XCTAssertTrue(ProcessDetails.hasChildProcesses(pid: 0))
        XCTAssertTrue(ProcessDetails.hasChildProcesses(pid: -1))
    }

    /// 系統呼叫失敗時 `proc_listchildpids` 回 0 而不是 -1（有子程序、緩衝區無效時實測 `ret=0 errno=14`），
    /// 只看回傳值會把失敗當成沒有子程序。
    func testFailedListingCountsAsHavingChildren() {
        let failing: (pid_t, UnsafeMutableRawPointer?, Int32) -> Int32 = { _, _, _ in
            errno = EFAULT
            return 0
        }
        XCTAssertTrue(ProcessDetails.hasChildProcesses(pid: getpid(), listChildren: failing))
    }

    /// 這次呼叫之前留下的 errno 不算失敗。
    func testStaleErrnoDoesNotCountAsFailure() {
        errno = EFAULT
        XCTAssertFalse(ProcessDetails.hasChildProcesses(pid: getpid(), listChildren: { _, _, _ in 0 }))
    }

    // MARK: - 整個 PTY 上的程序

    /// 巢狀 Shell：外層 zsh 的背景工作不是前景內層 bash 的子程序，只查子程序擋不住，要查整個 PTY。
    /// 用 `script` 開一個真的 PTY（zsh、bash 都不讀設定檔），重現 `sleep 300 &` 之後再進 bash 的情況。
    func testOuterShellBackgroundJobIsSeenFromNestedShell() throws {
        let terminal = try ScriptTerminal()
        defer { terminal.stop() }
        let outer = try waitForChild(named: "zsh", of: terminal.scriptPID)
        XCTAssertFalse(ProcessDetails.hasOtherProcessesOnTerminal(foreground: outer), "PTY 上只有 Shell 自己")

        terminal.type("sleep 300 &")
        let sleeper = try waitForChild(named: "sleep", of: outer)
        terminal.type("/bin/bash --norc --noprofile -i")
        let inner = try waitForChild(named: "bash", of: outer)

        XCTAssertFalse(ProcessDetails.hasChildProcesses(pid: inner), "前提：內層 Shell 沒有子程序，舊的條件擋不住")
        XCTAssertTrue(ProcessDetails.hasOtherProcessesOnTerminal(foreground: inner), "外層的 sleep 在同一個 PTY 上")

        kill(sleeper, SIGKILL)
        XCTAssertTrue(
            poll { !ProcessDetails.hasOtherProcessesOnTerminal(foreground: inner) },
            "只剩內層 Shell 和它的祖先（外層 Shell）時可以重用")
    }

    func testShellOwnBackgroundJobCountsAsOtherProcess() throws {
        let terminal = try ScriptTerminal()
        defer { terminal.stop() }
        let shell = try waitForChild(named: "zsh", of: terminal.scriptPID)

        terminal.type("sleep 300 &")
        _ = try waitForChild(named: "sleep", of: shell)

        XCTAssertTrue(ProcessDetails.hasOtherProcessesOnTerminal(foreground: shell))
    }

    /// 查不出來時當成有：pid 無效、程序已結束都讀不到 tty。
    func testUnknownTerminalCountsAsHavingOtherProcesses() throws {
        XCTAssertTrue(ProcessDetails.hasOtherProcessesOnTerminal(foreground: 0))
        XCTAssertTrue(ProcessDetails.hasOtherProcessesOnTerminal(foreground: -1))

        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try finished.run()
        finished.waitUntilExit()
        XCTAssertTrue(ProcessDetails.hasOtherProcessesOnTerminal(foreground: finished.processIdentifier))
    }

    // MARK: - 輔助

    private func waitForChild(named name: String, of parent: pid_t) throws -> pid_t {
        var found: pid_t?
        _ = poll { found = Self.children(of: parent).first { Self.name(of: $0) == name }; return found != nil }
        return try XCTUnwrap(found, "\(parent) 底下等不到 \(name)")
    }

    private func poll(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(50_000)
        }
        return condition()
    }

    fileprivate static func children(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 64)
        let count = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        return Array(buffer.prefix(Int(max(count, 0)))).filter { $0 > 0 }
    }

    private static func name(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : ""
    }
}

/// `/usr/bin/script` 開的真 PTY：script 的子程序（zsh）以它為控制終端機，輸入經由 pipe 打進去。
private final class ScriptTerminal {
    let process = Process()
    private let input = Pipe()

    var scriptPID: pid_t { process.processIdentifier }

    init() throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", "/bin/zsh", "-f", "-i"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func type(_ line: String) {
        input.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    /// PTY 上的程序（包含背景的 sleep）全部結束，不留在系統裡。
    func stop() {
        for pid in descendants(of: scriptPID).reversed() { kill(pid, SIGKILL) }
        process.terminate()
        process.waitUntilExit()
    }

    private func descendants(of pid: pid_t) -> [pid_t] {
        ProcessDetailsTests.children(of: pid).flatMap { [$0] + descendants(of: $0) }
    }
}
