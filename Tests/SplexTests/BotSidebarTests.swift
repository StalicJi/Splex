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
        XCTAssertEqual(row.menu?.items.map(\.title), ["編輯 Bot…", "刪除 Bot…", "上移", "下移"])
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

extension BotSidebarTests {
    func testOpenGroupRowShowsFinishedSummaryAfterMergeAndReload() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        let id = try await f.approve(in: controller)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: window.contentView).first)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitView.setPosition(220, ofDividerAt: 0)
        botViews(NSScrollView.self, in: split.splitViewItems[0].viewController.view).forEach { $0.scrollerStyle = .overlay }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(split.splitViewItems[0].viewController.view.frame.width, 220, accuracy: 1)
        let approved = "審查已通過，等你決定是否合併。"
        let merged = "已結束 · 任務已合併。"
        try assertGroupSummary(approved, in: sidebar, fits: false)
        controller.mergeSelectedTask(nil)
        try await f.wait { window.attachedSheet != nil }
        try botButton("合併", in: window.attachedSheet?.contentView).performClick(nil)
        try await f.waitForState(.finished, id)
        try assertGroupSummary(merged, in: sidebar, fits: true)

        f.reload()
        let reopened = try groupWindow(f)
        let reloadedSidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: reopened.window?.contentView).first)
        try assertGroupSummary(merged, in: reloadedSidebar)

        let message = String(repeating: "下一則小組對話", count: 12)
        try XCTUnwrap(reopened.botWork).send(message, in: f.group.id)
        let runner = try await f.runner(2)
        try assertGroupSummary("工作中 · " + message, in: reloadedSidebar, fits: false)
        try runner.finish(reply: BotLeadReply(reply: "新對話的回覆", remember: "", work: nil, plans: []))
        try await f.wait { !f.center.status(in: f.group.conversationID).isWorking }
        try assertGroupSummary("新對話的回覆", in: reloadedSidebar)
    }

    func testOpenGroupRowShowsDiscardedAndForgottenWork() async throws {
        for forget in [false, true] {
            let f = try await BotWorkFixture()
            let controller = try groupWindow(f)
            let id = try await f.approve(in: controller)
            let task = try f.task(id)
            let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: controller.window?.contentView).first)
            try assertGroupSummary("審查已通過，等你決定是否合併。", in: sidebar)
            if forget { try await f.run("worktree", "lock", task.worktreePath) }
            await f.tasks.discard(task.id)
            if forget {
                guard case .cleanupFailed(.removeWorktree, _) = f.tasks.task(task.id)?.state else {
                    return XCTFail("應因 worktree 鎖定而清理失敗")
                }
                f.tasks.forget(task.id)
            }
            try await f.waitForState(.finished, id)
            try assertGroupSummary(forget ? "已結束 · 已移除任務紀錄。" : "已結束 · 任務已丟棄。", in: sidebar)
        }
    }

    func testOpenGroupRowUpdatesWhenLaunchReconciliationFindsMissingTask() async throws {
        let f = try await BotWorkFixture()
        let work = BotWorkTestSupport.work(.awaitingDecision, in: f.group.id, taskID: TaskID())
        let notice = BotWorkNotice(kind: .approved, text: "審查已通過，等你決定是否合併。")
        f.center.updateWorks({ $0.append(work) }, notice: (f.group, work.id, notice))
        f.reload()
        let controller = try groupWindow(f)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: controller.window?.contentView).first)
        try assertGroupSummary(notice.text, in: sidebar)
        try XCTUnwrap(controller.botWork).reconcileOnLaunch()
        try assertGroupSummary("已結束 · 任務已不在", in: sidebar)
    }

    func testGroupSummaryFollowsLatestMessageWorkAndConversationActivity() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: controller.window?.contentView).first)
        var first = BotWorkTestSupport.work(.finished, in: f.group.id)
        first.reason = "任務已合併。"
        var second = BotWorkTestSupport.work(.finished, in: f.group.id)
        second.reason = "任務已丟棄。"
        let pending = BotWorkTestSupport.work(.awaitingDecision, in: f.group.id)
        f.center.updateWorks { $0 = [first, second, pending] }
        let notice = BotWorkNotice(kind: .approved, text: "審查已通過，等你決定是否合併。")
        for (id, summary) in [(first.id, "已結束 · 任務已合併。"), (second.id, "已結束 · 任務已丟棄。"),
                              (pending.id, notice.text), (BotWorkID(), notice.text)] {
            f.center.updateWorks({ _ in }, notice: (f.group, id, notice))
            try assertGroupSummary(summary, in: sidebar, count: 1)
        }
        try f.center.send("模擬還沒回覆的工作訊息", to: f.group.leadID, in: f.group.conversationID,
                          options: BotTurnOptions(workID: first.id))
        let runner = try await f.runner(0)
        try assertGroupSummary("工作中 · 已結束 · 任務已合併。", in: sidebar)
        runner.finish(.stopped)
        try await f.wait { !f.center.status(in: f.group.conversationID).isWorking }
        try assertGroupSummary("已結束 · 任務已合併。", in: sidebar)
    }

    private func assertGroupSummary(_ summary: String, in sidebar: BotSidebarView,
                                    fits: Bool? = nil, count: Int? = nil) throws {
        sidebar.window?.contentView?.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(botViews(NSButton.self, in: sidebar).first {
            $0.accessibilityLabel()?.hasPrefix("測試小組，") == true
        })
        let labels = botViews(NSTextField.self, in: row)
        let detail = labels.first { $0.stringValue == summary }
        XCTAssertNotNil(detail, "預期摘要：\(summary)")
        if let count { XCTAssertTrue(labels.contains { $0.stringValue == "需要你 \(count)" }) }
        if let detail, let fits {
            XCTAssertEqual(detail.lineBreakMode, .byTruncatingTail)
            XCTAssertEqual(detail.frame.width + 0.5 >= detail.intrinsicContentSize.width, fits, summary)
        }
        XCTAssertTrue(row.toolTip?.contains(summary) == true, "預期提示：\(summary)")
        XCTAssertTrue(row.accessibilityLabel()?.contains(summary) == true, "預期語音摘要：\(summary)")
    }
}
