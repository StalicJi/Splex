import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotSheetTests: XCTestCase {
    func testCreateValidatesNameShowsAgentPrivacyAndOpensChat() async throws {
        let fixture = try BotCenterFixture()
        try fixture.createBot("現有 Bot")
        let secondProjectID = ProjectID()
        let host = try botTestWindow(center: fixture.center, projects: [
            ProjectModel(id: fixture.projectID, name: "專案一", rootDirectory: fixture.directory.url.path),
            ProjectModel(id: secondProjectID, name: "專案二", rootDirectory: "/work/2"),
        ])
        host.controller.newBot(nil)
        let panel = try XCTUnwrap(host.window.attachedSheet)
        let sheet = try XCTUnwrap(panel.windowController as? BotConfigurationSheet)
        XCTAssertEqual(sheet.project.itemTitles, ["專案一", "專案二"])
        XCTAssertTrue(sheet.privacy.stringValue.contains("Anthropic"))
        sheet.agent.selectItem(at: 1)
        sheet.updatePrivacy()
        XCTAssertEqual(sheet.privacy.stringValue, "對話會傳給 OpenAI，使用你的訂閱額度。它不能改檔，但讀得到你電腦上的其他檔案。")
        for (name, error) in [(" ", BotActionError.emptyName), ("現有 Bot", .duplicateName)] {
            sheet.name.stringValue = name
            sheet.saveSheet()
            XCTAssertEqual(sheet.nameError.stringValue, error.localizedDescription)
            XCTAssertFalse(sheet.nameError.isHidden)
            XCTAssertEqual(fixture.center.bots.count, 1)
            XCTAssertTrue(host.window.attachedSheet === panel)
        }
        sheet.name.stringValue = "模擬助理"
        sheet.responsibility.stringValue = "核對資料"
        sheet.project.selectItem(at: 1)
        sheet.saveSheet()
        let created = try XCTUnwrap(fixture.center.bots.last)
        XCTAssertEqual(created.projectID, secondProjectID)
        XCTAssertEqual(created.agent, .codex)
        XCTAssertEqual(created.responsibility, "核對資料")
        let id = created.id
        let opened = await botEventually { host.controller.botChat?.botID == id }
        XCTAssertTrue(opened)
        let sidebar = try XCTUnwrap(botViews(BotSidebarView.self, in: host.window.contentView).first)
        XCTAssertTrue(botViews(NSButton.self, in: sidebar).contains { $0.accessibilityLabel()?.contains("模擬助理") == true })
        XCTAssertTrue(host.window.firstResponder === host.controller.botChat?.composer)
    }

    func testNoProjectExplainsHowToEnableCreation() throws {
        let fixture = try BotCenterFixture()
        let host = try botTestWindow(center: fixture.center)
        host.controller.newBot(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotConfigurationSheet)
        XCTAssertFalse(sheet.save.isEnabled)
        XCTAssertEqual(sheet.projectError.stringValue, "請先建立 Workspace 並關聯 Project。")
        sheet.saveSheet()
        XCTAssertTrue(fixture.center.bots.isEmpty)
    }

    func testMemoryEditAndCancelChangeInspectorAndNextPrompt() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(bot.id)
        try fixture.center.send("記住", to: bot.id)
        try await fixture.runner(0).reply("好", remember: "原本的記憶")
        let stored = await botEventually { fixture.center.bots.first?.memory == "原本的記憶" }
        XCTAssertTrue(stored)
        let chat = try XCTUnwrap(host.controller.botChat)
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains { $0.stringValue == "已加到記憶" })
        let panel = try XCTUnwrap(botViews(BotInspectorView.self, in: host.window.contentView).first)
        try botButton("查看與修改…", in: panel).performClick(nil)
        let sheet = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotMemorySheet)
        XCTAssertEqual(sheet.textView.string, "原本的記憶")
        sheet.textView.string = "改過的記憶"
        sheet.textDidChange(Notification(name: NSText.didChangeNotification))
        XCTAssertTrue(sheet.countLabel.stringValue.hasPrefix("5 / "))
        sheet.saveSheet()
        let closed = await botEventually { host.window.attachedSheet == nil }
        XCTAssertTrue(closed)
        XCTAssertTrue(botViews(NSTextField.self, in: panel).contains { $0.stringValue == "改過的記憶" })

        host.controller.editBotMemory(nil)
        let cancelled = try XCTUnwrap(host.window.attachedSheet?.windowController as? BotMemorySheet)
        cancelled.textView.string = "不要存這次"
        cancelled.cancelSheet()
        try fixture.center.send("下一輪", to: bot.id)
        let runner = try await fixture.runner(1)
        defer { runner.finish(.stopped) }
        XCTAssertTrue(runner.request?.prompt.contains("改過的記憶") == true)
        XCTAssertFalse(runner.request?.prompt.contains("不要存這次") == true)
        XCTAssertFalse(runner.request?.prompt.contains("原本的記憶") == true)
    }
}
