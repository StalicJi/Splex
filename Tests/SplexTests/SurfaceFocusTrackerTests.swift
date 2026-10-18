import XCTest
@testable import Splex

/// 終端機 surface 的焦點：要是 first responder、視窗是 key window、App 在前景，三者同時成立才算有焦點。
/// 焦點改變時 libghostty 會送出 focus reporting（\e[I／\e[O），Claude Code 等程式靠它判斷使用者是否還在看。
final class SurfaceFocusTrackerTests: XCTestCase {
    private let focused = SurfaceFocusInputs(isFirstResponder: true, isWindowKey: true, isAppActive: true)

    private func makeFocusedTracker() -> SurfaceFocusTracker {
        var tracker = SurfaceFocusTracker()
        _ = tracker.update(focused)
        return tracker
    }

    func testSurfaceCreatedWithFocusReportsNothing() {
        var tracker = SurfaceFocusTracker()
        XCTAssertNil(tracker.update(focused), "libghostty 新建的 surface 本來就有焦點，不需要再告知")
    }

    func testPaneCreatedInBackgroundReportsFocusOnFirstClick() {
        var tracker = SurfaceFocusTracker()
        let background = SurfaceFocusInputs(isFirstResponder: false, isWindowKey: true, isAppActive: true)
        XCTAssertEqual(tracker.update(background), false, "背景建立的 Pane 要先告知 libghostty 沒有焦點")
        XCTAssertEqual(tracker.update(focused), true, "第一次點進去才會送出 \\e[I")
    }

    func testLosesFocusWhenAnotherPaneBecomesFirstResponder() {
        var tracker = makeFocusedTracker()
        var inputs = focused
        inputs.isFirstResponder = false
        XCTAssertEqual(tracker.update(inputs), false)
    }

    func testLosesFocusWhenWindowResignsKey() {
        var tracker = makeFocusedTracker()
        var inputs = focused
        inputs.isWindowKey = false
        XCTAssertEqual(tracker.update(inputs), false)
    }

    func testLosesFocusWhenAppResignsActive() {
        var tracker = makeFocusedTracker()
        var inputs = focused
        inputs.isAppActive = false
        XCTAssertEqual(tracker.update(inputs), false, "切到別的 App 時 first responder 不變，仍要回報失去焦點")
    }

    func testRegainsFocusWhenSwitchingBackToApp() {
        var tracker = makeFocusedTracker()
        var away = focused
        away.isAppActive = false
        away.isWindowKey = false
        _ = tracker.update(away)
        XCTAssertEqual(tracker.update(focused), true)
    }

    func testReportsNothingWhenFocusDoesNotChange() {
        var tracker = makeFocusedTracker()
        XCTAssertNil(tracker.update(focused), "同樣的狀態重複送給 libghostty 會產生多餘的 \\e[I")
    }

    func testUnfocusedPaneStaysSilentWhenWindowChanges() {
        var tracker = SurfaceFocusTracker()
        var otherPane = SurfaceFocusInputs(isFirstResponder: false, isWindowKey: true, isAppActive: true)
        _ = tracker.update(otherPane)
        otherPane.isWindowKey = false
        XCTAssertNil(tracker.update(otherPane), "沒有焦點的 Pane 不該因為視窗切換而送出 \\e[O")
    }
}
