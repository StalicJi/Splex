import XCTest
@testable import Splex

/// Sidebar 第一行的狀態計數：狀態欄位只顯示最優先的一個，計數補上「還有幾個在跑、幾個在等」。
final class StatusTallyTests: XCTestCase {
    private func shown(_ statuses: [SessionStatus]) -> [StatusTally.Item] {
        StatusTally(statuses).displayedItems
    }

    func testCountsWaitingFailedAndRunningInThatOrder() {
        XCTAssertEqual(
            shown([.running, .waiting, .idle, .waiting]),
            [.init(status: .waiting, count: 2), .init(status: .running, count: 1)],
            "1 RUN＋2 WAIT：狀態欄位只看得到 WAIT，計數要兩個都列出")
        XCTAssertEqual(
            shown([.running, .failed, .waiting]),
            [.init(status: .waiting, count: 1), .init(status: .failed, count: 1), .init(status: .running, count: 1)],
            "順序與狀態欄位的優先順序一致，與輸入順序無關")
    }

    func testLeavesOutStatusesWithNoTerminal() {
        XCTAssertEqual(shown([.running, .running, .idle]), [.init(status: .running, count: 2)], "沒有 WAIT 就不顯示 WAIT")
    }

    func testIgnoresIdleAndExited() {
        XCTAssertEqual(shown([.idle, .idle, .exited]), [], "閒置與已結束不必看一眼")
    }

    func testHiddenWhenTheBadgeAlreadySaysItAll() {
        XCTAssertEqual(shown([.waiting, .idle, .idle]), [], "只有一個要看的終端機時，狀態欄位已經說清楚")
        XCTAssertEqual(shown([.running]), [])
        XCTAssertEqual(shown([]), [], "沒有終端機")
    }

    func testSpokenTextReadsEachCount() {
        XCTAssertEqual(StatusTally([.running, .waiting, .waiting]).spokenText, "2 個輪到你、1 個執行中")
        XCTAssertNil(StatusTally([.running]).spokenText, "不顯示時也不朗讀")
    }
}
