import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Splex

/// 鍵盤事件分類：決定一次按鍵是在打字、送出、中斷，還是不影響草稿。
@MainActor
final class TerminalUserInputTests: XCTestCase {
    private func classify(
        _ keyCode: Int, _ characters: String?, modifiers: NSEvent.ModifierFlags = [], composing: Bool = false
    ) -> TerminalUserInput {
        GhosttySurfaceView.classify(
            keyCode: UInt16(keyCode), modifiers: modifiers, characters: characters, isComposing: composing)
    }

    func testReturnIsSubmit() {
        XCTAssertEqual(classify(kVK_Return, "\r"), .submit)
        XCTAssertEqual(classify(kVK_ANSI_KeypadEnter, "\r"), .submit)
    }

    /// 組字中按 Return 只是確認組字（Zhuyin 選字），不是送出。
    func testReturnWhileComposingCountsAsText() {
        XCTAssertEqual(classify(kVK_Return, "\r", composing: true), .text)
    }

    func testControlCIsInterrupt() {
        XCTAssertEqual(classify(kVK_ANSI_C, "\u{03}", modifiers: .control), .interrupt)
    }

    func testLetterIsText() {
        XCTAssertEqual(classify(kVK_ANSI_A, "a"), .text)
        XCTAssertEqual(classify(kVK_ANSI_A, "A", modifiers: .shift), .text)
        XCTAssertEqual(classify(kVK_Space, " "), .text)
    }

    func testArrowIsOther() {
        XCTAssertEqual(classify(kVK_LeftArrow, "\u{F702}"), .other)
        XCTAssertEqual(classify(kVK_F1, "\u{F704}"), .other)
    }

    func testCommandShortcutIsOther() {
        XCTAssertEqual(classify(kVK_ANSI_K, "k", modifiers: .command), .other)
    }

    func testComposingKeyIsText() {
        XCTAssertEqual(classify(kVK_LeftArrow, "\u{F702}", composing: true), .text)
    }
}
