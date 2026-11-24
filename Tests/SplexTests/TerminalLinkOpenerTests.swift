import XCTest
@testable import Splex

@MainActor
final class TerminalLinkOpenerTests: XCTestCase {
    private var opened: [URL] = []
    private var asked: [(target: String, answer: (Bool) -> Void)] = []
    private var blocked: [(reason: TerminalLink.Denial, target: String)] = []

    private func handle(_ text: String) {
        TerminalLinkOpener(
            open: { self.opened.append($0) },
            confirm: { target, _, completion in self.asked.append((target, completion)) },
            block: { self.blocked.append(($0, $1)) }
        ).handle(TerminalLink(text: text, source: .osc8))
    }

    func testAllowedLinkOpensWithoutAsking() {
        handle("https://example.com")

        XCTAssertEqual(opened, [URL(string: "https://example.com")!])
        XCTAssertTrue(asked.isEmpty && blocked.isEmpty)
    }

    func testOtherSchemeOpensOnlyAfterConfirmation() {
        handle("smb://server/share")
        XCTAssertEqual(opened, [], "還沒回答就不開")
        XCTAssertEqual(asked.map(\.target), ["smb://server/share"])

        asked.first?.answer(true)
        XCTAssertEqual(opened, [URL(string: "smb://server/share")!])
    }

    func testDeclinedLinkIsNotOpened() {
        handle("smb://server/share")

        asked.first?.answer(false)

        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(opened, [])
    }

    func testDeniedLinkIsNeverOpened() {
        handle("file:///dev/null")

        XCTAssertEqual(opened, [])
        XCTAssertEqual(blocked.map(\.reason), [.inaccessibleFile])
        XCTAssertEqual(blocked.map(\.target), ["/dev/null"])
    }
}
