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
        XCTAssertTrue(botViews(NSTextField.self, in: avatar.superview).contains { $0.stringValue == "等待中" })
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
        let plan = BotWorkTestSupport.work(.needsAttention, in: f.group.id)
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

extension BotGroupChatTests {
    func testWorkThreadUpdatesInTheOpenGroup() async throws {
        let f = try await BotWorkFixture(leadName: "Splex總監", developerName: "Splex 技術主管")
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        try XCTUnwrap(botViews(NSButton.self, in: window.contentView).first {
            $0.accessibilityLabel()?.hasPrefix(f.group.name + "，") == true
        }).performClick(nil)
        let chat = try XCTUnwrap(controller.botChat)
        let history = try XCTUnwrap(chat.history.documentView)
        let brief = BotWorkBrief(title: "在 README.md 最後加一行", items: ["新增一行「Bot 測試」", "不改其他檔案"])
        chat.composer.string = "@Splex總監 請技術主管在 README.md 最後加一行「Bot 測試」，不要改其他檔案"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        chat.send()
        try await f.runner(0).finish(reply: BotLeadReply(
            reply: "已交給技術主管：在 `README.md` 最後加一行「Bot 測試」，不改其他檔案。完成後我會看差異。",
            remember: "", work: brief, plans: []))
        let developer = try await f.runner(1)
        let job = try XCTUnwrap(f.center.works.first)
        let base = try XCTUnwrap(job.base)
        func labels() -> [String] { botViews(NSTextField.self, in: history).map(\.stringValue) }
        XCTAssertTrue(labels().contains("從 \(base.branch) \(base.commit.prefix(7)) 開工"))
        XCTAssertFalse(labels().contains("Splex · 開發"))
        let root = try XCTUnwrap(window.contentView)
        func shot(_ name: String, _ appearance: NSAppearance.Name) throws {
            window.appearance = NSAppearance(named: appearance)
            root.layoutSubtreeIfNeeded()
            let segment = botViews(BotChatHistoryItem.self, in: history).filter { $0.thread == job.id }
                .sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertGreaterThanOrEqual(segment.count, 2)
            for (upper, lower) in zip(segment, segment.dropFirst()) {
                XCTAssertEqual(upper.frame.maxY, lower.frame.minY, accuracy: 0.01)
                if botViews(NSTextField.self, in: upper).contains(where: { $0.stringValue == "沒有設定檢查" }) {
                    XCTAssertEqual(upper.frame.height - upper.measuredHeight, 18, "檢查小字到下一回合的距離")
                }
            }
            let bitmap = try groupSnapshot(XCTUnwrap(segment.first))
            let line = try XCTUnwrap(bitmap.colorAt(x: 23, y: bitmap.pixelsHigh / 2))
            let beside = try XCTUnwrap(bitmap.colorAt(x: 19, y: bitmap.pixelsHigh / 2))
            XCTAssertNotEqual(line, beside, "段首左側應畫出工作線")
            try captureGroupUI(root, as: "thread-\(name)")
        }
        if f.center.isGroupCollapsed(f.group.id) == false {
            controller.groupBotAction(try groupAction(.toggleGroup))
        }
        try botButton(brief.title, in: history).performClick(nil)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: root).first)
        XCTAssertEqual(panel.selectedWork, job.id, "段首應開啟這件工作的明細")
        try shot("dev-dark", .darkAqua)
        try f.write("README.md", "\nBot 測試\n", in: developer.request?.directory)
        try developer.finish(reply: BotDevelopmentReply(reply: """
            已完成，檔尾新增一個空行與「Bot 測試」。

            ```text
            +
            +Bot 測試
            ```

            - `git diff --check` 通過
            - 只有 README.md 變更
            """))
        let review = try await f.runner(2)
        let turns = botViews(BotChatHistoryRow.self, in: history).filter {
            $0.thread == job.id && !botViews(BotAvatar.self, in: $0).isEmpty
        }
        XCTAssertEqual(turns.map { botViews(NSTextField.self, in: $0).first?.stringValue }, ["Splex 技術主管", "Splex總監"])
        let reply = try XCTUnwrap(botViews(NSTextView.self, in: history).first { $0.string.hasPrefix("已完成，檔尾新增") })
        let selected = NSRange(location: 0, length: 2)
        reply.setSelectedRange(selected)
        try review.finish(reply: BotReviewReply(reply: "檔尾少了換行，請補上。", verdict: .returnForChanges,
                                                reason: "檔尾少了換行"))
        let revision = try await f.runner(3)
        XCTAssertTrue(labels().contains("第 1 次退回：檔尾少了換行"))
        XCTAssertEqual(labels().filter { $0.hasPrefix("從 ") }.count, 1)
        try shot("back-light", .aqua)
        try revision.develop()
        try await f.runner(4).finish(reply: BotReviewReply(reply: "**通過。** 只有 README.md 多兩行，沒有動到其他內容。",
                                                          verdict: .pass, reason: ""))
        try await f.waitForState(.awaitingDecision, job.id)
        XCTAssertTrue(labels().contains("審查已通過"))
        XCTAssertFalse(labels().contains("Splex · 審查"))
        XCTAssertTrue(botViews(NSTextView.self, in: history).contains { $0 === reply })
        XCTAssertEqual(reply.selectedRange(), selected)
        let heading = try botButton(brief.title, in: history)
        XCTAssertEqual(heading.accessibilityLabel(), "\(brief.title)，等你決定")
        XCTAssertEqual(botViews(StatusBadge.self, in: heading.superview).first?.indicator?.token, "WAIT")
        for (id, name) in [(f.group.leadID, "更名負責人"), (f.group.developerID, "更名開發者")] {
            var configuration = try XCTUnwrap(f.center.bots.first { $0.id == id }).configuration
            configuration.name = name
            try f.center.edit(id, configuration: configuration)
        }
        XCTAssertEqual(turns.map { botViews(NSTextField.self, in: $0).first?.stringValue }, ["Splex 技術主管", "Splex總監"])
        let reviewButton = try botButton("開啟審閱", in: history)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: appearance)
            root.layoutSubtreeIfNeeded()
            let background = try XCTUnwrap(reviewButton.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)))
            let foreground = try XCTUnwrap(reviewButton.attributedTitle.attribute(.foregroundColor, at: 0,
                                                                                  effectiveRange: nil) as? NSColor)
            XCTAssertGreaterThanOrEqual(foreground.contrastRatio(with: background), 4.5)
        }
        let before = f.center.messages(in: f.group.conversationID)
        guard case .loaded(let storedBefore) = f.botStore.load() else { return XCTFail("找不到合併前的存檔") }
        XCTAssertEqual(storedBefore.conversations[f.group.conversationID]?.map(\.content), before.map(\.content))
        XCTAssertEqual(storedBefore.conversations[f.group.conversationID]?.map(\.workNoticeKind), before.map(\.workNoticeKind))
        let task = try f.task(job.id)
        _ = try await f.tasks.beginMerge(task.id)
        try await f.tasks.finishMerge(task.id, message: "合併測試工作")
        try await f.waitForState(.finished, job.id)
        XCTAssertTrue(labels().contains("任務已合併。"))
        XCTAssertTrue(botViews(StatusBadge.self, in: history).contains { $0.symbolName == "checkmark.circle" })
        XCTAssertTrue(botViews(NSTextView.self, in: history).contains { $0 === reply })
        XCTAssertEqual(reply.selectedRange(), selected)
        XCTAssertFalse(botViews(NSButton.self, in: history).contains { $0.title == "看工作" })
        XCTAssertEqual(f.center.messages(in: f.group.conversationID), before)
        guard case .loaded(let saved) = f.botStore.load() else { return XCTFail("找不到已存對話") }
        XCTAssertEqual(saved.conversations[f.group.conversationID], storedBefore.conversations[f.group.conversationID])
    }
}

extension BotGroupChatTests {
    func testDecisionCardButtonsFollowWorkAndMergeAvailability() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        let approved = try await f.approve(in: controller)
        let task = try f.task(approved)
        var stopped = threadWork("需續作的工作", in: f.group.id, state: .needsAttention)
        stopped.reason = "請確認測試條件"
        let stoppedJob = stopped
        for _ in 0..<2 {
            f.center.updateWorks({ works in
                if !works.contains(where: { $0.id == stoppedJob.id }) { works.insert(stoppedJob, at: 0) }
            }, notice: (f.group, stopped.id, .init(kind: .needsAttention, text: "請確認測試條件")))
        }
        let active = threadWork("進行中的工作", in: f.group.id)
        f.center.updateWorks { $0.append(active) }
        func openGroup() throws {
            try XCTUnwrap(botViews(NSButton.self, in: window.contentView).first {
                $0.accessibilityLabel()?.hasPrefix(f.group.name + "，") == true
            }).performClick(nil)
        }
        try openGroup()
        let chat = try XCTUnwrap(controller.botChat)
        let history = try XCTUnwrap(chat.history.documentView)
        func cards() -> [BotChatHistoryItem] {
            botViews(BotChatHistoryItem.self, in: history).filter { row in
                botViews(NSButton.self, in: row).contains { $0.title == "看工作" }
            }.sorted { $0.frame.minY < $1.frame.minY }
        }
        func buttons(_ card: BotChatHistoryItem?) -> Set<String> { Set(botViews(NSButton.self, in: card).map(\.title)) }
        try XCTUnwrap(controller.botWork).send("後續問題", in: f.group.id)
        try await f.runner(2).finish(reply: BotLeadReply(reply: "收到", remember: "", work: nil, plans: []))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.reply == "收到" }
        XCTAssertEqual(cards().count, 2)
        let first = try XCTUnwrap(cards().first)
        let last = try XCTUnwrap(cards().last)
        XCTAssertTrue(botViews(NSTextField.self, in: last).contains { $0.stringValue == "請確認測試條件" })
        XCTAssertGreaterThan(first.frame.minY, try XCTUnwrap(botViews(BotChatHistoryRow.self, in: history).last).frame.maxY)

        if controller.isInspectorVisible { controller.toggleInspectorPanel(nil) }
        try botButton("看工作", in: last).performClick(nil)
        let panel = try XCTUnwrap(botViews(BotWorkPanel.self, in: window.contentView).first)
        XCTAssertTrue(controller.isInspectorVisible)
        XCTAssertEqual(panel.selectedWork, stopped.id)
        try botButton("開啟審閱", in: first).performClick(nil)
        XCTAssertFalse(try botContent(window).isShowingBotChat)
        XCTAssertEqual(f.workspaces.selectedWorkspace?.id, task.workspaceID)
        try openGroup()
        XCTAssertEqual(buttons(cards().first), ["看工作", "繼續…", "開啟審閱"])

        let retained = try botButton("看工作", in: cards().first)
        XCTAssertTrue(window.makeFirstResponder(retained))
        let approvedIndex = try XCTUnwrap(f.center.works.firstIndex { $0.id == approved })
        f.center.updateWorks { $0[approvedIndex].state = .needsAttention }
        XCTAssertTrue(try botButton("看工作", in: cards().first) === retained)
        XCTAssertTrue(window.firstResponder === retained, "決定卡片換內容時維持鍵盤焦點")
        f.center.updateWorks { $0[approvedIndex].state = .awaitingDecision }
        controller.mergeSelectedTask(nil)
        try await f.wait { window.attachedSheet != nil && f.tasks.isBusy(task.id) }
        XCTAssertEqual(buttons(cards().first), ["看工作"])
        XCTAssertTrue(try botButton("看工作", in: cards().first) === retained)
        try botButton("取消", in: window.attachedSheet?.contentView).performClick(nil)
        try await f.wait { window.attachedSheet == nil && !f.tasks.isBusy(task.id) }
        XCTAssertEqual(buttons(cards().first), ["看工作", "繼續…", "開啟審閱"])

        let path = URL(fileURLWithPath: task.worktreePath)
        let moved = f.directory.url.appendingPathComponent("移走的測試工作樹")
        try FileManager.default.moveItem(at: path, to: moved)
        defer { try? FileManager.default.moveItem(at: moved, to: path) }
        f.center.updateWorks { _ in }
        XCTAssertEqual(buttons(cards().first), ["看工作"])
        try botButton("繼續…", in: cards().last).performClick(nil)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let editor = try XCTUnwrap(botViews(NSTextView.self, in: sheet.contentView).first)
        editor.string = "只重做這件工作"
        try botButton("繼續", in: sheet.contentView).performClick(nil)
        let resumed = try await f.runner(3)
        defer { resumed.finish(.stopped) }
        XCTAssertEqual(f.center.works.first { $0.id == stopped.id }?.rounds.last?.continuationNote, "只重做這件工作")
        XCTAssertEqual(f.center.works.first { $0.id == approved }?.state, .awaitingDecision)
    }

    func testVersionOneHistoryReadsInterruptionAndUnknownSystemNoticesInPlace() async throws {
        let f = try await BotWorkFixture()
        let lead = f.group.leadID
        let dev = f.group.developerID
        let work = threadWork("原本的工作", in: f.group.id, state: .planned)
        let missing = BotWorkID()
        let unknown = BotID()
        let messages = [
            threadMessage("已派工的原文", bot: dev, work: work.id, kind: .dispatch),
            threadMessage("開發", bot: dev, work: work.id, reply: "開發回覆"),
            threadMessage("中途補充", bot: lead, user: true, reply: "插話的回覆"),
            threadMessage("舊版檢查通知", bot: lead, work: work.id),
            threadMessage("審查", bot: unknown, work: work.id, reply: "審查回覆"),
            threadMessage("已刪除工作留下的通知", bot: lead, work: missing),
        ]
        guard case .loaded(var document) = f.botStore.load() else { return XCTFail("缺少測試存檔") }
        document.works = [work]
        document.conversations[f.group.conversationID] = messages
        // 479e0eb 還沒有頭像、收合與側欄排序欄位，舊通知也可省略 workNoticeKind。
        for index in document.bots.indices { document.bots[index].configuration.avatar = nil }
        document.collapsedGroupIDs = nil
        document.sidebarOrder = nil
        try f.botStore.save(document)
        f.reload()
        XCTAssertEqual(f.center.messages(in: f.group.conversationID), messages)
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        try XCTUnwrap(botViews(NSButton.self, in: window.contentView).first {
            $0.accessibilityLabel()?.hasPrefix(f.group.name + "，") == true
        }).performClick(nil)
        let chat = try XCTUnwrap(controller.botChat)
        let history = try XCTUnwrap(chat.history.documentView)
        let rows = botViews(BotChatHistoryItem.self, in: history).sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(rows.map(\.thread), [work.id, work.id, nil, work.id, work.id, work.id, missing, missing])
        XCTAssertEqual(rows[0].toolTip, messages[0].content)
        XCTAssertEqual(botViews(BotAvatar.self, in: rows[5]).first?.style, .legacyAvatar(for: unknown))
        let labels = botViews(NSTextField.self, in: history).map(\.stringValue)
        for text in ["接續", "舊版檢查通知", "工作紀錄已不在", "已刪除工作留下的通知"] {
            XCTAssertTrue(labels.contains(text), text)
        }
        window.appearance = NSAppearance(named: .darkAqua)
        try captureGroupUI(try XCTUnwrap(window.contentView), as: "thread-interleaved-dark")
        let creating = threadWork("新的工作", in: f.group.id, state: .dispatching)
        f.center.updateWorks { $0.append(creating) }
        let pending = botViews(BotChatHistoryItem.self, in: history).filter { $0.thread == creating.id }
        XCTAssertNoThrow(try botButton("新的工作", in: pending.first))
        XCTAssertTrue(botViews(NSTextField.self, in: pending.last).contains { $0.stringValue == "建立任務中" })
        var plan = threadWork("另一件規劃", in: f.group.id, state: .planned)
        plan.base = nil
        let savedPlan = plan
        let notice = "小組正在處理另一件工作，已儲存為規劃。"
        f.center.updateWorks({ $0.append(savedPlan) }, notice: (f.group, plan.id, .init(kind: .dispatch, text: notice)))
        let planRows = botViews(BotChatHistoryItem.self, in: history).filter { $0.thread == savedPlan.id }
        XCTAssertTrue(planRows.flatMap { botViews(NSTextField.self, in: $0).map(\.stringValue) }.contains(notice))
    }
}

extension BotGroupChatTests {
    func testExtendingTheLineKeepsTheSelectedReplyAndReadingPosition() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        let job = threadWork("一件長工作", in: f.group.id)
        f.center.updateWorks { $0.append(job) }
        let body = Array(repeating: "這是需要保留選取的回覆。", count: 64).joined(separator: "\n\n")
        let sender = BotSender(id: "system", name: "Splex", kind: .system)
        try f.center.send("開發", to: f.group.developerID, in: f.group.conversationID, from: sender,
                          options: BotTurnOptions(workID: job.id))
        try await f.runner(0).finish(reply: BotDevelopmentReply(reply: body))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.state == .completed }
        let history = try XCTUnwrap(chat.history.documentView)
        let row = try XCTUnwrap(botViews(BotChatHistoryRow.self, in: history).first)
        let editor = try XCTUnwrap(botViews(GitLabTextView.self, in: row).first)
        XCTAssertTrue(window.makeFirstResponder(editor))
        let selected = NSRange(location: 2, length: 6)
        editor.setSelectedRange(selected)
        let clip = chat.history.contentView
        clip.scroll(to: NSPoint(x: 0, y: row.frame.minY + 40))
        chat.history.reflectScrolledClipView(clip)
        let y = clip.bounds.minY
        let height = row.frame.height
        f.center.updateWorks({ $0[0].state = .checking },
                             notice: (f.group, job.id, .init(kind: .check, text: "檢查完成")))
        XCTAssertGreaterThan(row.frame.height, height)
        XCTAssertTrue(botViews(GitLabTextView.self, in: history).first === editor)
        XCTAssertEqual(editor.selectedRange(), selected)
        XCTAssertEqual(clip.bounds.minY, y, accuracy: 1)

        clip.scroll(to: NSPoint(x: 0, y: history.bounds.height - clip.bounds.height))
        chat.history.reflectScrolledClipView(clip)
        f.center.updateWorks({ $0[0].state = .awaitingDecision },
                             notice: (f.group, job.id, .init(kind: .approved, text: "審查已通過")))
        XCTAssertEqual(clip.bounds.maxY, history.bounds.height, accuracy: 1)
        XCTAssertNoThrow(try botButton("看工作", in: history))
    }
}

extension BotGroupChatTests {
    func testHeadingKeepsFocusAndReadingPositionWhenDispatchChanges() async throws {
        let f = try await BotWorkFixture()
        let work = threadWork(String(repeating: "設定", count: 16), in: f.group.id, state: .dispatching)
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        let history = try XCTUnwrap(chat.history.documentView)
        f.center.updateWorks({ $0.append(work) }, notice: (f.group, work.id, .init(kind: .dispatch, text: "先存成規劃")))
        f.center.updateWorks({ _ in }, notice: (f.group, work.id, .init(kind: .check, text: String(repeating: "文字\n", count: 60))))
        let button = try botButton(work.brief.title, in: history)
        XCTAssertTrue(window.makeFirstResponder(button))
        let clip = chat.history.contentView
        clip.scroll(to: NSPoint(x: 0, y: 18))
        chat.history.reflectScrolledClipView(clip)
        let previousY = clip.bounds.minY
        XCTAssertGreaterThan(previousY, 0)
        let branch = "feature/" + String(repeating: "a", count: 22)
        f.center.updateWorks({
            $0[0].state = .developing
            $0[0].base = .init(branch: branch, commit: "479e0eb12345", hasUncommittedChanges: true)
        }, notice: (f.group, work.id, .init(kind: .dispatch, text: "已派工")))
        XCTAssertTrue(try botButton(work.brief.title, in: history) === button)
        XCTAssertTrue(window.firstResponder === button)
        XCTAssertEqual(clip.bounds.minY, previousY, accuracy: 0.5)
        XCTAssertEqual(button.accessibilityLabel(), "\(work.brief.title)，開發中")
        let labels = botViews(NSTextField.self, in: history)
        XCTAssertTrue(labels.contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == "主工作目錄有未提交的修改，開發者拿不到這些修改。"
        }, "段首應顯示未提交修改提醒")
        window.setContentSize(NSSize(width: 640, height: 720))
        window.contentView?.layoutSubtreeIfNeeded()
        let title = try botButton(work.brief.title, in: history)
        let base = try XCTUnwrap(labels.first { $0.stringValue.hasPrefix("從 \(branch)") })
        XCTAssertLessThan(title.convert(title.bounds, to: history).maxY, base.convert(base.bounds, to: history).minY + 1)
        XCTAssertEqual(title.lineBreakMode, .byTruncatingTail)
        XCTAssertGreaterThan(title.bounds.width, 48)
        XCTAssertGreaterThan(base.bounds.width, 48)
    }
}
