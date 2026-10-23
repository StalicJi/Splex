import AppKit
import XCTest
@testable import Splex

extension XCTestCase {
    /// 把主選單裝到 App 上；`MainMenu.install(on:)` 會改寫 `NSApp.mainMenu`／`windowsMenu`／`helpMenu`，
    /// 測試結束時一併還原，避免影響後面的測試。只看選單結構時用 `MainMenu.make()` 就好。
    @MainActor
    func installMainMenuRestoringAppState() {
        let savedMainMenu = NSApp.mainMenu
        let savedWindowsMenu = NSApp.windowsMenu
        let savedHelpMenu = NSApp.helpMenu
        addTeardownBlock { @MainActor in
            NSApp.mainMenu = savedMainMenu
            NSApp.windowsMenu = savedWindowsMenu
            NSApp.helpMenu = savedHelpMenu
        }
        MainMenu.install(on: NSApp)
    }
}
