import XCTest
@testable import Splex

final class TerminalSearchStateTests: XCTestCase {
    func testCounterAndNavigationFollowSpecTable() {
        let cases: [(total: Int?, selected: Int?, counter: String, older: Bool, newer: Bool)] = [
            (nil, nil, "", true, true),
            (0, nil, "無結果", false, false),
            (12, nil, "-/12", true, true),
            (12, 11, "12/12", false, true),
            (12, 0, "1/12", true, false),
            (12, 4, "5/12", true, true),
            (1, 0, "1/1", false, false),
        ]
        for item in cases {
            let state = TerminalSearchState(needle: "x", total: item.total, selected: item.selected)
            let label = "total=\(String(describing: item.total)) selected=\(String(describing: item.selected))"
            XCTAssertEqual(state.counterText, item.counter, label)
            XCTAssertEqual(state.canGoOlder, item.older, label)
            XCTAssertEqual(state.canGoNewer, item.newer, label)
        }
    }

    func testSendDelayByCharacterCount() {
        XCTAssertEqual(TerminalSearchState.sendDelay(for: ""), 0)
        XCTAssertEqual(TerminalSearchState.sendDelay(for: "a"), 0.3)
        XCTAssertEqual(TerminalSearchState.sendDelay(for: "錯誤"), 0.3)
        XCTAssertEqual(TerminalSearchState.sendDelay(for: "abc"), 0)
        XCTAssertEqual(TerminalSearchState.sendDelay(for: "錯誤訊"), 0)
    }

    func testNormalizedNeedleReplacesLineBreaks() {
        XCTAssertEqual(TerminalSearchState.normalizedNeedle("a\nb\r"), "a b ")
        XCTAssertEqual(TerminalSearchState.normalizedNeedle(" x:y "), " x:y ")
    }
}
