import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Splex

enum CommandVerticalArrow {
    case up, down

    @MainActor
    func event(in window: NSWindow) throws -> NSEvent {
        let character = String(UnicodeScalar(self == .up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey)!)
        return try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .numericPad, .function],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false,
            keyCode: UInt16(self == .up ? kVK_UpArrow : kVK_DownArrow)))
    }
}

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
