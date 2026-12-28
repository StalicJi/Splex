import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotSidebarTests: XCTestCase {
    func testSidebarHiddenWithoutCenterAndWorkspaceViewportReservedWithEightBots() throws {
        let without = try botTestWindow(center: nil)
        XCTAssertFalse(botViews(NSTextField.self, in: without.window.contentView).contains { $0.stringValue == "BOTS" })
        let fixture = try BotCenterFixture()
        for index in 1...8 { try fixture.createBot("模擬 Bot \(index)") }
        let host = try botTestWindow(center: fixture.center, workspaceCount: 5)
        host.window.setContentSize(NSSize(width: 760, height: 480))
        host.window.contentView?.layoutSubtreeIfNeeded()
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: host.window.contentView).first)
        let scroll = try XCTUnwrap(botViews(NSScrollView.self, in: sidebar).first)
        XCTAssertTrue(scroll.hasVerticalScroller)
        XCTAssertGreaterThan(scroll.documentView?.bounds.height ?? 0, scroll.contentView.bounds.height)
        let table = try XCTUnwrap(botViews(NSTableView.self, in: host.window.contentView).first)
        XCTAssertGreaterThanOrEqual(table.visibleRect.height, table.rect(ofRow: 2).maxY)
        let row = try XCTUnwrap(botViews(NSButton.self, in: scroll.documentView).first)
        XCTAssertEqual(row.menu?.items.map(\.title), ["編輯 Bot…", "刪除 Bot…"])
        row.performClick(nil)
        XCTAssertEqual(host.controller.botChat?.botID, fixture.center.bots.first?.id)
    }

    func testMenuEnablementFollowsConversationState() async throws {
        let fixture = try BotCenterFixture()
        let host = try botTestWindow(center: fixture.center)
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.submenu?.title == "Bot" }?.submenu)
        func enabled() -> [Bool] { menu.items.map { host.controller.validateMenuItem($0) } }
        XCTAssertEqual(enabled(), [false, true, false, false, false, false])
        let bot = try fixture.createBot()
        XCTAssertEqual(enabled(), [true, true, false, false, false, false])
        host.controller.toggleBot(nil)
        XCTAssertEqual(enabled(), [true, true, true, true, false, true])
        try fixture.center.send("模擬", to: bot.id)
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        XCTAssertEqual(enabled(), [true, true, true, true, true, true])
        host.controller.stopBot(nil)
        XCTAssertEqual(runner.stops, [false])
        XCTAssertEqual(enabled(), [true, true, true, true, false, true])
    }
}
