import AppKit
import XCTest
@testable import Splex

/// 結束 App 前的確認視窗：標題用 App 自己的名稱，與 App 選單一致。
@MainActor
final class QuitConfirmationTests: XCTestCase {
    func testConfirmationNamesTheGivenApp() {
        let alert = AppDelegate.makeQuitConfirmation(appName: "Splex Nightly")

        XCTAssertEqual(alert.messageText, "要結束 Splex Nightly 嗎？")
        XCTAssertEqual(alert.buttons.map(\.title), ["結束", "取消"], "第一個按鈕是結束，與 runModal 的判斷一致")
    }

    func testConfirmationDefaultsToRunningAppName() {
        XCTAssertEqual(AppDelegate.makeQuitConfirmation().messageText, "要結束 Splex 嗎？")
    }
}
