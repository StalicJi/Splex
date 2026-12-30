import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotGroupChatTests: XCTestCase {
    func testGroupRowAnnouncesMembersInRoleOrderAndSurvivesMemoryEdit() async throws {
        let f = try await BotWorkFixture()
        let host = try botTestWindow(center: f.center, projects: f.workspaces.projects)
        func groupRow() throws -> NSButton {
            try XCTUnwrap(botViews(NSButton.self, in: host.window.contentView).first {
                $0.accessibilityLabel()?.hasPrefix(f.group.name + "，") == true
            })
        }
        let row = try groupRow()
        let label = try XCTUnwrap(row.accessibilityLabel())
        let members = BotGroupMemberPresentation.members(of: f.group, in: f.coordinator)
        XCTAssertEqual(members.map(\.name), ["總監", "主程"])
        XCTAssertEqual(members.map(\.roleName), ["負責人", "開發者"])
        XCTAssertTrue(label.contains("負責人 總監，開發者 主程"), label)
        try f.center.rewriteMemory(f.group.leadID, memory: "模擬新記憶")
        XCTAssertTrue(try groupRow() === row)
    }

    func testQueuedGroupReplyShowsTheRecipientNameAndAvatar() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        let work = try XCTUnwrap(controller.botWork)
        try work.send("先請負責人確認", in: f.group.id)
        let runner = try await f.runner(0)
        defer {
            f.center.stop(f.group.conversationID)
            runner.finish(.stopped)
        }
        try work.send("@主程 下一則由開發者回覆", in: f.group.id)
        XCTAssertEqual(f.center.messages(in: f.group.conversationID).last?.state, .queued)
        let avatar = try XCTUnwrap(botViews(BotAvatar.self, in: chat.history.documentView).last)
        XCTAssertEqual(avatar.style, .visor)
        XCTAssertEqual(botViews(NSTextField.self, in: avatar.superview).first?.stringValue, "主程")
    }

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

extension BotGroupChatTests {
    func testRetryKeepsOriginalDeveloperAfterRename() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        try XCTUnwrap(controller.botWork).send("@主程 確認現況", in: f.group.id)
        try await f.runner(0).finish(.failed("模擬失敗"))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.state == .failed }
        let developer = try XCTUnwrap(f.coordinator.members(of: f.group).developer)
        var configuration = developer.configuration
        configuration.name = "新名字"
        try f.center.edit(developer.id, configuration: configuration)
        try botButton("再試一次", in: chat.history.documentView).performClick(nil)
        let retry = try await f.runner(1)
        defer { retry.finish(.stopped) }
        XCTAssertEqual(f.center.messages(in: f.group.conversationID).last?.botID, developer.id)
        XCTAssertEqual(retry.request?.agent, .codex)
        XCTAssertEqual(retry.request?.permission, .readOnly)
    }

    func testAvatarOnlyEditPreservesSelectedReplyAndItsView() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        try XCTUnwrap(controller.botWork).send("模擬問題", in: f.group.id)
        try await f.runner(0).finish(reply: BotLeadReply(reply: "保持原本選取的回覆", remember: "", work: nil, plans: []))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.state == .completed }
        let history = try XCTUnwrap(controller.botChat?.history.documentView)
        let reply = try XCTUnwrap(botViews(NSTextView.self, in: history).first { $0.string == "保持原本選取的回覆" })
        XCTAssertTrue(window.makeFirstResponder(reply))
        let editor = reply
        let selected = NSRange(location: 1, length: 4)
        editor.selectedRange = selected
        let avatar = try XCTUnwrap(botViews(BotAvatar.self, in: history).first)

        var config = try XCTUnwrap(f.coordinator.members(of: f.group).lead?.configuration)
        config.avatar = .testing
        try f.center.edit(f.group.leadID, configuration: config)
        XCTAssertTrue(botViews(NSTextView.self, in: history).contains { $0 === reply })
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(reply.selectedRange, selected)
        XCTAssertTrue(botViews(BotAvatar.self, in: history).first === avatar)
        XCTAssertEqual(avatar.style, .testing)
    }

    func testBackgroundRoundUpdateKeepsSelectedTextAfterWorkCard() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let work = BotWorkTestSupport.work(.awaitingDecision, in: f.group.id, rounds: [BotWorkTestSupport.round()])
        f.center.updateWorks({ $0.append(work) },
                             notice: (f.group, work.id, .init(kind: .approved, text: "模擬通過")))
        try XCTUnwrap(controller.botWork).send("模擬後續問題", in: f.group.id)
        try await f.runner(0).finish(reply: BotLeadReply(reply: "可選取的模擬回覆", remember: "", work: nil, plans: []))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.state == .completed }
        let chat = try XCTUnwrap(controller.botChat)
        let reply = try XCTUnwrap(botViews(NSTextView.self, in: chat.history.documentView).first {
            $0.string == "可選取的模擬回覆"
        })
        XCTAssertTrue(reply.isSelectable)
        XCTAssertTrue(window.makeFirstResponder(reply))
        let selection = NSRange(location: 0, length: 3)
        let editor = reply
        editor.selectedRange = selection
        XCTAssertTrue(window.firstResponder === editor)
        f.center.updateWorks { $0[0].rounds[0].changes = [] }
        XCTAssertTrue(botViews(NSTextView.self, in: chat.history.documentView).contains { $0 === reply })
        XCTAssertEqual(reply.selectedRange, selection)

        f.center.updateWorks { $0[0].state = .needsAttention }
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains { $0.stringValue == "需要你" })
        XCTAssertEqual(reply.selectedRange, selection)
        XCTAssertTrue(window.firstResponder === reply)
        let pasteboard = NSPasteboard(name: .init("Bot-selected-reply"))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(reply.writeSelection(to: pasteboard, types: reply.writablePasteboardTypes))
        let rtf = pasteboard.data(forType: .rtf).flatMap {
            NSAttributedString(rtf: $0, documentAttributes: nil)?.string
        }
        XCTAssertEqual(pasteboard.string(forType: .string) ?? rtf, "可選取")

        try botButton("看工作", in: chat.history.documentView).performClick(nil)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        XCTAssertEqual(panel.selectedWork, work.id)
        XCTAssertTrue(window.makeFirstResponder(reply))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(escape)
        XCTAssertNil(panel.selectedWork)
        XCTAssertTrue(try botContent(window).isShowingBotChat)
        window.sendEvent(escape)
        XCTAssertFalse(try botContent(window).isShowingBotChat)
    }
}

extension BotGroupChatTests {
    func testWorkCardHeightChangeKeepsTheVisibleTurnInPlace() async throws {
        let fixture = try await BotWorkFixture()
        let work = BotWorkTestSupport.work(.awaitingDecision, in: fixture.group.id)
        let conversation = fixture.group.conversationID
        fixture.center.updateWorks({ $0.append(work) },
                                   notice: (fixture.group, work.id, .init(kind: .approved, text: "審查已通過")))
        guard case .loaded(var document) = fixture.botStore.load() else { return XCTFail("缺少測試對話") }
        let bot = try XCTUnwrap(fixture.coordinator.members(of: fixture.group).lead)
        document.conversations[conversation, default: []] += (1...24).map {
            BotMessage(id: BotMessageID(), botID: bot.id, sender: .user, content: "第 \($0) 則",
                       time: Date(timeIntervalSince1970: 100), state: .completed, reply: "模擬回覆 \($0)")
        }
        try fixture.botStore.save(document)
        fixture.reload()
        let host = try groupWindow(fixture)
        host.showBotGroup(fixture.group.id)
        let scroll = try XCTUnwrap(host.botChat?.history)
        let rows = botViews(BotChatHistoryRow.self, in: scroll.documentView)
        XCTAssertEqual(rows.count, 25)
        let row = rows[10]
        let oldTop = row.frame.minY
        scroll.contentView.scroll(to: NSPoint(x: 0, y: oldTop + 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        fixture.center.updateWorks { $0.removeAll() }
        XCTAssertLessThan(row.frame.minY, oldTop)
        XCTAssertEqual(row.frame.minY - scroll.contentView.bounds.minY, -2, accuracy: 1)
        XCTAssertTrue(botViews(BotChatHistoryRow.self, in: scroll.documentView)[10] === row)
    }
}
