import AppKit
import XCTest
@testable import Splex

/// 狀態欄位顯示子代理與主對話的狀態：與終端機狀態同一個元件、同一套符號與顏色規則。
@MainActor
final class StatusBadgeTests: XCTestCase {
    /// Auto Layout 約束衝突只會被 XCTest 記成 warning、不會讓測試失敗；攔下來讓測試可以斷言沒有衝突。
    nonisolated(unsafe) private var layoutConflicts: [String] = []

    nonisolated override func record(_ issue: XCTIssue) {
        if issue.compactDescription.contains("Conflicting constraints") {
            layoutConflicts.append(issue.compactDescription)
        }
        super.record(issue)
    }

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

    /// 清單剛建立的 cell 還沒放進視窗就設定狀態；變成 WAIT 的閃爍要等放進視窗才播放。
    func testFlashRequestedBeforeWindowPlaysOnceInWindow() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "系統開著減少動態效果，不播放閃爍")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }

        let badge = StatusBadge()
        badge.setStatus(.waiting, previous: .running)
        XCTAssertFalse(badge.isFlashing, "還沒放進視窗，先不播放")
        window.contentView?.addSubview(badge)
        XCTAssertTrue(badge.isFlashing, "放進視窗時補播")

        let firstShown = StatusBadge()
        firstShown.setStatus(.waiting, previous: nil)
        window.contentView?.addSubview(firstShown)
        XCTAssertFalse(firstShown.isFlashing, "第一次顯示就是 WAIT 不閃")

        let resolved = StatusBadge()
        resolved.setStatus(.waiting, previous: .running)
        resolved.setStatus(.running, previous: .waiting)
        window.contentView?.addSubview(resolved)
        XCTAssertFalse(resolved.isFlashing, "放進視窗前已經不是 WAIT，就不播放")
    }

    /// 直接 addSubview（沒經過 NSStackView）時，frame 換算出的約束要和自己的寬高一致，
    /// 否則 Auto Layout 會打破寬高約束、色塊縮成 0×0。
    func testBadgeAddedWithoutStackKeepsItsSize() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let container = try XCTUnwrap(window.contentView)

        let badge = StatusBadge()
        container.addSubview(badge)
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(badge.frame.size, NSSize(width: StatusBadge.fullWidth, height: 16))

        badge.style = .glyph
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(badge.frame.size, NSSize(width: 16, height: 16), "切換樣式後 frame 跟著改")
        XCTAssertEqual(layoutConflicts, [], "放進畫面與切換樣式都不應該有約束衝突")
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
