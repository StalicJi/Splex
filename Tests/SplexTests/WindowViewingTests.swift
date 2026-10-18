import AppKit
import XCTest
@testable import Splex

/// 「使用者正在看」的判斷：App 在前景之外，視窗還要真的在畫面上；縮小或沒顯示都不算。
@MainActor
final class WindowViewingTests: XCTestCase {
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    func testNotViewingWhenAppIsInBackground() {
        let window = makeWindow()
        window.orderFront(nil)
        defer { window.close() }
        XCTAssertFalse(WindowViewing.isUserViewing(window, appIsActive: false))
    }

    func testNotViewingWithoutWindow() {
        XCTAssertFalse(WindowViewing.isUserViewing(nil, appIsActive: true))
    }

    func testNotViewingWhenWindowIsNotOnScreen() {
        let window = makeWindow()
        XCTAssertFalse(WindowViewing.isUserViewing(window, appIsActive: true), "還沒顯示（或已藏起來）的視窗看不到")
    }
}
