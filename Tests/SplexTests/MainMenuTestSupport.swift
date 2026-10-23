import AppKit
import XCTest
@testable import Splex

extension XCTestCase {
    /// 建立主選單；`MainMenu.make()` 會改寫 `NSApp.windowsMenu`／`helpMenu`，測試結束時一併還原，避免影響後面的測試。
    @MainActor
    func makeMainMenuRestoringAppState() -> NSMenu {
        let savedMainMenu = NSApp.mainMenu
        let savedWindowsMenu = NSApp.windowsMenu
        let savedHelpMenu = NSApp.helpMenu
        addTeardownBlock { @MainActor in
            NSApp.mainMenu = savedMainMenu
            NSApp.windowsMenu = savedWindowsMenu
            NSApp.helpMenu = savedHelpMenu
        }
        return MainMenu.make()
    }
}
