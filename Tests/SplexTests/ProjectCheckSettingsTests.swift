import XCTest
@testable import Splex

final class ProjectCheckSettingsTests: XCTestCase {
    private func settings(_ rows: [(name: String, command: String)], timeout: Int = 15) -> ProjectCheckSettings {
        ProjectCheckSettings(
            checks: rows.map { ProjectCheck(id: CheckID(), name: $0.name, command: $0.command) },
            timeoutMinutes: timeout)
    }

    func testEmptyCommandIsRejectedWithRow() {
        let result = settings([("a", "make"), ("b", "   "), ("c", "x")]).validated()
        XCTAssertEqual(result, .failure(.emptyCommand(row: 2)))
    }

    func testBlankNameBecomesNumbered() throws {
        let result = try settings([("a", "make"), ("b", "x"), ("  ", " make test ")]).validated().get()
        XCTAssertEqual(result.checks[2].name, "檢查 3")
        XCTAssertEqual(result.checks[2].command, "make test")
    }

    func testNamesAreTrimmed() throws {
        let result = try settings([("  建置 ", "make")]).validated().get()
        XCTAssertEqual(result.checks[0].name, "建置")
    }

    func testTimeoutBounds() {
        for invalid in [0, 121] {
            XCTAssertEqual(settings([("a", "x")], timeout: invalid).validated(), .failure(.invalidTimeout))
        }
        for valid in [1, 120] {
            XCTAssertNoThrow(try settings([("a", "x")], timeout: valid).validated().get())
        }
    }

    func testHasChecks() {
        XCTAssertFalse(ProjectCheckSettings().hasChecks)
        XCTAssertTrue(settings([("a", "x")]).hasChecks)
    }
}
