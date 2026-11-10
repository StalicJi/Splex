import GhosttyKit
import XCTest
@testable import Splex

final class CommandResultTests: XCTestCase {
    func testConvertsGhosttyCommandFinished() {
        XCTAssertEqual(CommandResult(ghostty_action_command_finished_s(exit_code: 3, duration: 1_500_000_000)),
                       CommandResult(exitCode: 3, duration: 1.5))
        XCTAssertEqual(CommandResult(ghostty_action_command_finished_s(exit_code: -1, duration: 0)).exitCode, nil)
        XCTAssertEqual(CommandResult(ghostty_action_command_finished_s(exit_code: 255, duration: 0)).exitCode, 255)
    }
}
