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
        XCTAssertFalse(drawn.contains(Subagent.State.completed.indicator))
        XCTAssertFalse(drawn.contains(Subagent.State.stopped.indicator))

        let visibleText = allSubviews(of: contentView).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\\n")
        XCTAssertTrue(visibleText.contains("Shell 停在提示字元，或 claude 閒置"), "IDLE 說明兩種閒置")
        XCTAssertFalse(visibleText.contains("主對話與子代理"))
        XCTAssertTrue(visibleText.contains("Dock 只算"))
        XCTAssertTrue(visibleText.contains("splex-usage.json"))
    }

    func testLegendListsCheckSymbols() throws {
        let controller = StatusLegendWindowController()
        XCTAssertEqual(
            controller.checkSymbolNames, ["hourglass", "checkmark.circle", "xmark.circle.fill", "minus.circle"])
        XCTAssertTrue(controller.sectionTitles.contains("檢查"))
    }

    func testCheckSymbolTintFollowsAppearance() throws {
        let previous = StatusBadge.palette
        defer { StatusBadge.palette = previous }
        StatusBadge.palette = ANSIPalette(
            red: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
            yellow: .yellow, brightBlack: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        let controller = StatusLegendWindowController()
        let passedSymbol = try XCTUnwrap(controller.checkSymbolViews.dropFirst().first)
        passedSymbol.appearance = NSAppearance(named: .aqua)
        let light = try XCTUnwrap(passedSymbol.contentTintColor).resolvedSRGB
        passedSymbol.appearance = NSAppearance(named: .darkAqua)
        let dark = try XCTUnwrap(passedSymbol.contentTintColor).resolvedSRGB
        XCTAssertNotEqual(light, dark)
    }
}
