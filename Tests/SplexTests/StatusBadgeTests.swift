import AppKit
import XCTest
@testable import Splex

/// 狀態欄位顯示子代理與主對話的狀態：與終端機狀態同一個元件、同一套符號與顏色規則。
@MainActor
final class StatusBadgeTests: XCTestCase {
    func testSubagentStates() {
        XCTAssertEqual(Subagent.State.running.indicator,
                       StatusIndicator(token: "RUN", symbolName: "circle.lefthalf.filled", spokenName: "執行中", tone: .running))
        XCTAssertEqual(Subagent.State.completed.indicator,
                       StatusIndicator(token: "DONE", symbolName: "checkmark.circle", spokenName: "完成", tone: .exited))
        XCTAssertEqual(Subagent.State.failed("原因").indicator,
                       StatusIndicator(token: "FAIL", symbolName: "xmark.circle.fill", spokenName: "失敗", tone: .failed))
        XCTAssertEqual(Subagent.State.stopped.indicator,
                       StatusIndicator(token: "STOP", symbolName: "stop.circle", spokenName: "停止", tone: .exited))
    }

    func testBadgeShowsDoneAndStop() {
        let badge = StatusBadge()
        badge.indicator = Subagent.State.completed.indicator
        XCTAssertEqual(tokenTexts(in: badge), ["DONE"])
        XCTAssertEqual(badge.toolTip, "完成")
        XCTAssertNil(badge.status, "子代理狀態不是終端機狀態")
        XCTAssertFalse(badge.isShowingPlate)
        badge.indicator = Subagent.State.stopped.indicator
        XCTAssertEqual(tokenTexts(in: badge), ["STOP"])
        XCTAssertEqual(badge.fittingSize.width, StatusBadge.fullWidth, accuracy: 0.5, "寬度與 Sidebar 的狀態欄位一致")
    }

    /// 終端機狀態仍可直接設定與讀回；WAIT 是色塊。
    func testSessionStatusRoundTripsAndWaitIsPlate() {
        let badge = StatusBadge()
        badge.status = .waiting
        XCTAssertEqual(badge.status, .waiting)
        XCTAssertEqual(badge.indicator, SessionStatus.waiting.indicator)
        XCTAssertTrue(badge.isShowingPlate)
        badge.status = .running
        XCTAssertFalse(badge.isShowingPlate)
    }

    /// 精簡樣式只有符號，WAIT 也不畫色塊（與 Tab 列相同）；可以在執行中切換。
    func testStyleCanSwitchToGlyph() {
        let badge = StatusBadge()
        badge.status = .waiting
        badge.style = .glyph
        XCTAssertEqual(badge.fittingSize.width, 16, accuracy: 0.5)
        XCTAssertFalse(badge.isShowingPlate)
        XCTAssertTrue(tokenTexts(in: badge).isEmpty)
        badge.style = .full
        XCTAssertEqual(badge.fittingSize.width, StatusBadge.fullWidth, accuracy: 0.5)
        XCTAssertTrue(badge.isShowingPlate)
        XCTAssertEqual(tokenTexts(in: badge), ["WAIT"])
    }

    private func tokenTexts(in root: NSView) -> [String] {
        root.subviews.flatMap { subview -> [String] in
            guard !subview.isHidden else { return [] }
            return ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + tokenTexts(in: subview)
        }
    }
}
