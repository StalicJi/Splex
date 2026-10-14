import AppKit
import GhosttyKit
import XCTest
@testable import DevMux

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

    func testMouseButtonMapping() {
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 0), GHOSTTY_MOUSE_LEFT)
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 1), GHOSTTY_MOUSE_RIGHT)
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 2), GHOSTTY_MOUSE_MIDDLE)
        XCTAssertEqual(GhosttyInput.mouseButton(fromButtonNumber: 42), GHOSTTY_MOUSE_UNKNOWN)
    }
}
