import XCTest
@testable import Splex

final class RunningCountTests: XCTestCase {
    func testTextFollowsSidebarCountRule() {
        XCTAssertEqual(RunningCount(running: 2, total: 2).text, "2")
        XCTAssertEqual(RunningCount(running: 1, total: 2).text, "1/2")
        XCTAssertEqual(RunningCount(running: 1, total: 2).spokenText, "2 個終端機，1 個執行中")
    }
}
