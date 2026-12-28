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
        func enabled() -> [Bool] {
            let activeGroupActions = menu.items.compactMap { item -> BotAction? in
                guard host.controller.validateMenuItem(item) else { return nil }
                return item.representedObject as? BotAction
            }
            XCTAssertEqual(activeGroupActions, [.createGroup])
            return menu.items.filter { !($0.representedObject is BotAction) }.map(host.controller.validateMenuItem)
        }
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

extension BotSidebarTests {
    func testBotSelectionAlignsWithWorkspaceCardAndOwnsItsAccent() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        try fixture.center.send("模擬摘要", to: bot.id)
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        let host = try botTestWindow(center: fixture.center)
        let root = try XCTUnwrap(host.window.contentView)
        let table = try XCTUnwrap(botViews(SidebarTableView.self, in: root).first)
        let workspace = try XCTUnwrap(table.rowView(atRow: table.selectedRow, makeIfNecessary: true))
        let halo = try XCTUnwrap(botViews(AccentHaloView.self, in: table).first)
        XCTAssertFalse(halo.isHidden)
        host.controller.showBot(bot.id)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(halo.isHidden)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: root).first)
        let botRow = try XCTUnwrap(botViews(NSButton.self, in: sidebar).first { $0.menu != nil })
        let botFrame = botRow.convert(botRow.bounds, to: root)
        let workspaceFrame = workspace.convert(workspace.bounds.insetBy(dx: SidebarTableRowView.cardSideInset, dy: 0), to: root)
        XCTAssertEqual(botFrame.minX, workspaceFrame.minX, accuracy: 1)
        XCTAssertEqual(botFrame.maxX, workspaceFrame.maxX, accuracy: 1)
        let timestamp = try XCTUnwrap(botViews(NSTextField.self, in: botRow).first {
            $0.stringValue.contains(":")
        })
        // NSTextField 的外框含文字內距，靠右對齊比對 Auto Layout 使用的對齊框。
        let parent = try XCTUnwrap(timestamp.superview)
        let aligned = parent.convert(timestamp.alignmentRect(forFrame: timestamp.frame), to: botRow)
        XCTAssertEqual(aligned.maxX, botRow.bounds.maxX - Spacing.small, accuracy: 1)
        host.controller.toggleBot(nil)
        XCTAssertFalse(halo.isHidden)
    }
}

extension BotSidebarTests {
    func testCardsStayInsideLegacyAndOverlayViewportsWhenWidthShrinks() throws {
        let fixture = try BotCenterFixture()
        for index in 1...8 { _ = try fixture.createBot("模擬 Bot \(index)") }
        let host = try botTestWindow(center: fixture.center, workspaceCount: 4)
        let root = try XCTUnwrap(host.window.contentView)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: root).first)
        let scroll = try XCTUnwrap(botViews(NSScrollView.self, in: sidebar).first)
        let table = try XCTUnwrap(botViews(SidebarTableView.self, in: root).first)
        table.enclosingScrollView?.scrollerStyle = .overlay
        scroll.autohidesScrollers = false
        host.controller.showBot(try XCTUnwrap(fixture.center.bots.first?.id))
        let row = try XCTUnwrap(botViews(NSButton.self, in: scroll.documentView).first)
        for style in [NSScroller.Style.overlay, .legacy, .overlay] {
            scroll.scrollerStyle = style
            scroll.tile()
            root.layoutSubtreeIfNeeded()
            let box = row.convert(row.bounds, to: scroll.contentView)
            let clip = scroll.contentView.bounds
            XCTAssertEqual(box.minX, clip.minX + SidebarTableRowView.cardSideInset, accuracy: 1)
            XCTAssertEqual(box.maxX, clip.maxX - SidebarTableRowView.cardSideInset, accuracy: 1, "\(style)")
        }
    }
}
