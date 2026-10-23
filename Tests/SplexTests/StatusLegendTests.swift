import AppKit
import XCTest
@testable import Splex

@MainActor
final class StatusLegendTests: XCTestCase {
    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    func testLegendDrawsEveryIndicator() throws {
        let controller = StatusLegendWindowController()
        let contentView = try XCTUnwrap(controller.window?.contentView)
        let drawn = controller.badges.compactMap(\.indicator)

        for status in SessionStatus.allCases {
            XCTAssertTrue(drawn.contains(status.indicator), "缺少 \\(status.token)")
        }
        XCTAssertTrue(drawn.contains(StatusIndicator.idle))
        XCTAssertTrue(drawn.contains(Subagent.State.completed.indicator))
        XCTAssertTrue(drawn.contains(Subagent.State.stopped.indicator))

        let visibleText = allSubviews(of: contentView).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\\n")
        XCTAssertTrue(visibleText.contains("Shell 停在提示字元，或 claude 閒置"), "IDLE 說明兩種閒置")
        XCTAssertTrue(visibleText.contains("Dock 只算"))
        XCTAssertTrue(visibleText.contains("splex-usage.json"))
    }
}
