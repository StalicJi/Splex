import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotDiscussionScreenshotTests: XCTestCase {
    func testSimulatedRosterAndFormAcrossWidthsAndAppearances() async throws {
        let f = try BotDiscussionFixture()
        let bots = try ["甲", "很長的成員名稱甲乙丙丁戊己", "丙", "丁", "戊", "己"].map { try f.bot($0) }
        let form = BotDiscussionSheet(center: f.center, discussion: f.discussion, project: f.manager.project)
        try captureGroupUI(try XCTUnwrap(form.window?.contentView), as: "討論小組-表單")
        let group = try f.create(bots)
        let old = f.oldCenter()
        try old.delete(bots[2].id)
        let paused = try XCTUnwrap(f.manager.project(bots[1].projectID))
        try FileManager.default.moveItem(atPath: paused.rootDirectory, toPath: paused.rootDirectory + "-移走")
        let center = f.oldCenter()
        let discussion = f.makeDiscussion(center: center)
        try discussion.send("模擬狀態", in: group.id)
        _ = try await f.request(0)
        for (appearance, style) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for width: CGFloat in [200, 320] {
                let frame = NSRect(x: 0, y: 0, width: width, height: 480)
                let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
                window.appearance = NSAppearance(named: appearance)
                let sidebar = BotSidebarView(leading: 12)
                let background = ChromePanelView(frame: frame)
                window.contentView = background
                BotUI.embed(sidebar, in: background)
                window.setContentSize(frame.size)
                sidebar.show(center, work: nil, selection: .discussion(group.id), discussion: discussion)
                try captureGroupUI(background, as: "討論小組-側欄-\(Int(width))-\(style)")
                let rows = botViews(BotSidebarRow.self, in: sidebar)
                XCTAssertEqual(rows.map(\.entry.name), [group.name] + bots.map(\.name))
                XCTAssertEqual(rows.filter(\.entry.working).map(\.entry.name), [bots[0].name])
                XCTAssertEqual(rows.filter { $0.entry.pausedReason != nil }.count, 2)
                XCTAssertTrue(rows[3].entry.accessibilityLabel.contains("Bot 已刪除"))
                XCTAssertNil(sidebar.makeDrag(.discussion(group.id)))
                let inspector = InspectorViewController(manager: f.manager)
                window.contentViewController = inspector
                window.setContentSize(frame.size)
                inspector.showDiscussion(group, members: discussion.members(group))
                inspector.view.layoutSubtreeIfNeeded()
                XCTAssertEqual(inspector.view.bounds.width, width, accuracy: 0.5)
                try captureGroupUI(inspector.view, as: "討論小組-成員-\(Int(width))-\(style)")
                XCTAssertTrue(botViews(NSTextField.self, in: inspector.view).contains { $0.stringValue.contains("主持人") })
            }
        }
        try f.runners[0].reply("模擬完成")
        try await f.wait { discussion.state(group.id) == .idle }
    }

    func testSharedRowAndMenuUpdateWhenMessageIsUnchanged() async throws {
        let f = try BotDiscussionFixture()
        let bots = try [f.bot("甲"), f.bot("乙"), f.bot("丙")]
        let group = try f.create(bots)
        let controller = try f.window(self)
        let chat = try XCTUnwrap(controller.botChat)
        controller.showBotDiscussion(group.id)
        let stopMenu = NSMenuItem(title: "停止", action: #selector(MainWindowController.stopBot(_:)), keyEquivalent: "")
        let retryMenu = try groupAction(.retryDiscussion)
        XCTAssertFalse(controller.validateMenuItem(stopMenu))
        let sent = try f.discussion.send("模擬回答中", in: group.id)
        _ = try await f.request(0)
        let row = try XCTUnwrap(botViews(BotChatHistoryRow.self, in: chat.history.documentView).first)
        let stop = try botButton("停止", in: row)
        XCTAssertTrue(controller.validateMenuItem(stopMenu))
        let message = f.discussion.messages(group.id).last
        stop.performClick(nil)
        XCTAssertEqual(f.discussion.messages(group.id).last, message)
        XCTAssertTrue(row === botViews(BotChatHistoryRow.self, in: chat.history.documentView).first)
        XCTAssertFalse(try botButton("停止", in: row).isEnabled)
        XCTAssertFalse(controller.validateMenuItem(stopMenu))
        XCTAssertEqual(f.runners[0].stops, [false])
        try captureGroupUI(chat, as: "討論小組-停止中")
        f.runners[0].finish(.stopped)
        try await f.wait { f.discussion.state(group.id) == .retryable }
        XCTAssertTrue(controller.validateMenuItem(retryMenu))
        let project = try XCTUnwrap(f.manager.project(bots[0].projectID))
        try FileManager.default.moveItem(atPath: project.rootDirectory, toPath: project.rootDirectory + "-移走")
        controller.showBotDiscussion(group.id)
        XCTAssertTrue(row === botViews(BotChatHistoryRow.self, in: chat.history.documentView).first)
        XCTAssertFalse(try botButton("再試一次", in: row).isEnabled)
        XCTAssertFalse(controller.validateMenuItem(retryMenu))
        XCTAssertEqual(f.discussion.messages(group.id).last?.id, sent)
        try FileManager.default.moveItem(atPath: project.rootDirectory + "-移走", toPath: project.rootDirectory)
        controller.showBotDiscussion(group.id)
        XCTAssertTrue(try botButton("再試一次", in: row).isEnabled)
        XCTAssertTrue(controller.validateMenuItem(retryMenu))
        chat.composer.string = "討論的草稿"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        controller.showBot(bots[1].id)
        XCTAssertTrue(chat.composer.string.isEmpty)
        controller.showBotDiscussion(group.id)
        XCTAssertEqual(chat.composer.string, "討論的草稿")
        XCTAssertTrue(row === botViews(BotChatHistoryRow.self, in: chat.history.documentView).first)
        controller.groupBotAction(retryMenu)
        _ = try await f.request(1)
        try f.runners[1].reply("模擬完成")
        try await f.wait { f.discussion.state(group.id) == .idle }
    }
}
