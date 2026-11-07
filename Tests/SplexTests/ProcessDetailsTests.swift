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
}
