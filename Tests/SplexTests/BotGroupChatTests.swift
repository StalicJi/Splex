import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotGroupChatTests: XCTestCase {
    func testSidebarOpensSimulatedGroupWithoutSwitchingWorkspace() async throws {
        let fixture = try await BotWorkFixture()
        let host = try botTestWindow(center: fixture.center, projects: fixture.workspaces.projects)
        let original = host.manager.selectedWorkspace?.id
        let groupRow = try XCTUnwrap(botViews(NSButton.self, in: host.window.contentView).first {
            $0.accessibilityLabel()?.hasPrefix(fixture.group.name) == true
        })
        groupRow.performClick(nil)
        let chat = try XCTUnwrap(host.controller.botChat)
        XCTAssertTrue(try botContent(host.window).isShowingBotChat)
        XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { $0.stringValue.contains("總監先回覆") })
        chat.composer.string = "@主程 看一下"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { $0.stringValue.contains("主程先回覆") })
        XCTAssertEqual(host.manager.selectedWorkspace?.id, original)
    }
}

extension XCTestCase {
    @MainActor
    func groupWindow(
        _ fixture: BotWorkFixture, comments: ReviewCommentBook = ReviewCommentBook(),
        makeCheck: @escaping () -> TaskCheckRunning = { BotTestCheckRunner() }
    ) throws -> MainWindowController {
        let issues = makeIssueListDoubles(isGitHubEnabled: false)
        let controller = MainWindowController(
            manager: fixture.workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: fixture.tasks, botCenter: fixture.center, reviewComments: comments, git: fixture.git,
            makeCheckRunner: makeCheck, logRoot: fixture.directory.url.appendingPathComponent("window-logs"),
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
            issueListDefaults: issues.defaults)
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 720))
        window.contentView?.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor [controller] in
            if let window = controller.window {
                if let sheet = window.attachedSheet { window.endSheet(sheet) }
                window.orderOut(nil)
            }
        }
        return controller
    }

    @MainActor
    func groupAction(_ action: BotAction) throws -> NSMenuItem {
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.submenu?.title == "Bot" }?.submenu)
        return try XCTUnwrap(menu.items.first { $0.representedObject as? BotAction == action })
    }
}

extension BotGroupChatTests {
    func testSimulatedReturnApprovalAndStoppedCardsOpenInspector() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        if controller.isInspectorVisible { controller.toggleInspectorPanel(nil) }
        chat.composer.string = "請新增延遲欄位"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        chat.send()
        try await f.runner(0).finish(reply: BotLeadReply(reply: "我會交辦", remember: "",
                                                         work: BotWorkTestSupport.brief, plans: []))
        let developer = try await f.runner(1)
        try f.write("sample.txt", "模擬開發\n", in: developer.request?.directory)
        try developer.develop()
        try await f.runner(2).review(.returnForChanges, reason: "也測零值")
        try await f.runner(3).develop()
        try await f.runner(4).review(.pass)
        try await f.wait { f.center.works.first?.state == .awaitingDecision }
        let approved = try XCTUnwrap(f.center.works.first)
        XCTAssertEqual(f.center.messages(in: f.group.conversationID).compactMap(\.workNoticeKind),
                       [.dispatch, .check, .returned, .check, .approved])
        XCTAssertEqual(f.workspaces.selectedWorkspace?.id, f.selected)
        XCTAssertTrue(f.engine.createdSessions.allSatisfy { $0.sentTexts.isEmpty })
        try botButton("看工作", in: chat.history.documentView).performClick(nil)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        XCTAssertTrue(controller.isInspectorVisible)
        XCTAssertEqual(panel.selectedWork, approved.id)
        chat.composer.cancelOperation(nil)
        XCTAssertNil(panel.selectedWork)
        XCTAssertEqual(chat.groupID, f.group.id)

        let stopped = try f.plan(start: false)
        try XCTUnwrap(controller.botWork).start(stopped)
        let active = try await f.runner(5)
        try XCTUnwrap(controller.botWork).stop(stopped)
        active.finish(.stopped)
        try await f.waitForState(.needsAttention, stopped)
        let cards = botViews(NSButton.self, in: chat.history.documentView).filter { $0.title == "看工作" }
        XCTAssertEqual(cards.count, 2)
        cards.last?.performClick(nil)
        XCTAssertEqual(panel.selectedWork, stopped)

        let failed = try f.plan(start: false)
        let coordinator = try XCTUnwrap(controller.botWork)
        try await f.wait { coordinator.actions(for: failed).contains(.start) }
        try coordinator.start(failed)
        try await f.runner(6).finish(.failed("模擬開發失敗"))
        try await f.waitForState(.needsAttention, failed)
        let failedCards = botViews(NSButton.self, in: chat.history.documentView).filter { $0.title == "看工作" }
        XCTAssertEqual(failedCards.count, 3)
        failedCards.last?.performClick(nil)
        XCTAssertEqual(panel.selectedWork, failed)
        controller.cancelOperation(nil)
        controller.cancelOperation(nil)
        XCTAssertFalse(try botContent(window).isShowingBotChat)
    }

    func testOnlyExistingWorkGetsACard() async throws {
        let f = try await BotWorkFixture()
        let plan = BotWorkTestSupport.work(.planned, in: f.group.id)
        f.center.updateWorks({ $0.append(plan) },
                             notice: (f.group, plan.id, .init(kind: .needsAttention, text: "模擬派工失敗")))
        let controller = try groupWindow(f)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        XCTAssertNoThrow(try botButton("看工作", in: chat.history.documentView))
        try XCTUnwrap(controller.botWork).deletePlan(plan.id)
        XCTAssertFalse(botViews(NSButton.self, in: chat.history.documentView).contains { $0.title == "看工作" })
    }
}
