import AppKit
import GhosttyKit
import XCTest
@testable import Splex

final class GhosttyInputTests: XCTestCase {
    func testModsMapsEachModifierFlag() {
        let mods = GhosttyInput.mods(from: [.shift, .control, .option, .command, .capsLock])
        for expected in [GHOSTTY_MODS_SHIFT, GHOSTTY_MODS_CTRL, GHOSTTY_MODS_ALT, GHOSTTY_MODS_SUPER, GHOSTTY_MODS_CAPS] {
            XCTAssertNotEqual(mods.rawValue & expected.rawValue, 0, "缺少修飾鍵 \(expected.rawValue)")
        }
    }

    func testModsIsEmptyWithoutModifiers() {
        XCTAssertEqual(GhosttyInput.mods(from: []).rawValue, GHOSTTY_MODS_NONE.rawValue)
    }

    func testModifierFlagsRoundTrip() {
        let flags: NSEvent.ModifierFlags = [.shift, .option, .command]
        XCTAssertEqual(GhosttyInput.modifierFlags(from: GhosttyInput.mods(from: flags)), flags)
    }

    func testKeyEventDoesNotTreatControlOrCommandAsConsumed() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .shift], timestamp: 0,
            windowNumber: 0, context: nil, characters: "C", charactersIgnoringModifiers: "c",
            isARepeat: false, keyCode: 8))
        let keyEvent = GhosttyInput.keyEvent(from: event, action: GHOSTTY_ACTION_PRESS)

        XCTAssertEqual(keyEvent.keycode, 8)
        XCTAssertNotEqual(keyEvent.mods.rawValue & GHOSTTY_MODS_CTRL.rawValue, 0)
        XCTAssertEqual(keyEvent.consumed_mods.rawValue & GHOSTTY_MODS_CTRL.rawValue, 0)
        XCTAssertNotEqual(keyEvent.consumed_mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue, 0)
    }

    func testFunctionKeyCharactersAreNotSentAsText() throws {
        let upArrow = try XCTUnwrap(UnicodeScalar(UInt32(NSUpArrowFunctionKey))).description
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: upArrow, charactersIgnoringModifiers: upArrow,
            isARepeat: false, keyCode: 126))
        XCTAssertNil(GhosttyInput.characters(for: event))
    }

    /// 用目前的鍵盤配置產生真實按鍵事件；手動設定字元的 NSEvent 不會反映配置，重現不出注音鍵盤的行為。
    func testCommandLetterKeyReportsLatinUnshiftedCodepointOnAnyKeyboardLayout() throws {
        let cCode: CGKeyCode = 8
        let cgEvent = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: cCode, keyDown: true))
        cgEvent.flags = .maskCommand
        let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))

        let keyEvent = GhosttyInput.keyEvent(from: event, action: GHOSTTY_ACTION_PRESS)

        XCTAssertLessThan(keyEvent.unshifted_codepoint, 0x80, "Cmd 組合鍵要回報拉丁字母，注音鍵盤也一樣")
    }

    /// 模擬注音鍵盤的 C 鍵：只有按著 Command 才是拉丁字母。
    private func zhuyinCKey(_ flags: NSEvent.ModifierFlags) -> String? {
        flags.contains(.command) ? "c" : "ㄏ"
    }

    func testCommandOnNonLatinLayoutUsesLatinCodepoint() {
        let expected: UInt32 = 0x63
        XCTAssertEqual(GhosttyInput.unshiftedCodepoint(modifiers: .command, characters: zhuyinCKey), expected)
        XCTAssertEqual(GhosttyInput.unshiftedCodepoint(modifiers: [.command, .shift], characters: zhuyinCKey), expected)
    }

    func testNonLatinCodepointIsKeptWithoutCommand() {
        let bopomofoH: UInt32 = 0x310F
        XCTAssertEqual(GhosttyInput.unshiftedCodepoint(modifiers: [], characters: zhuyinCKey), bopomofoH)
        XCTAssertEqual(GhosttyInput.unshiftedCodepoint(modifiers: .control, characters: zhuyinCKey), bopomofoH)
    }

    /// Dvorak-QWERTY⌘ 這類配置的 Command 對照和一般按鍵不同，拉丁鍵盤的行為不能變。
    func testLatinLayoutKeepsUnmodifiedCodepointWithCommand() {
        let dvorakQwertyCommand: (NSEvent.ModifierFlags) -> String? = { $0.contains(.command) ? "j" : "h" }
        XCTAssertEqual(GhosttyInput.unshiftedCodepoint(modifiers: .command, characters: dvorakQwertyCommand), 0x68)
    }

    func testMissingCharactersReportNoCodepoint() {
        XCTAssertEqual(GhosttyInput.unshiftedCodepoint(modifiers: .command) { _ in nil }, 0)
        XCTAssertEqual(GhosttyInput.unshiftedCodepoint(modifiers: .command) { $0.isEmpty ? "ㄏ" : nil }, 0)
    }

    func testMouseButtonMapping() {
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 0), GHOSTTY_MOUSE_LEFT)
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 1), GHOSTTY_MOUSE_RIGHT)
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 2), GHOSTTY_MOUSE_MIDDLE)
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 42), GHOSTTY_MOUSE_UNKNOWN)
    }
}
