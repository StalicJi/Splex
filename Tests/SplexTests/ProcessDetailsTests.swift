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
}
