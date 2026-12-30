import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotReplyTextTests: XCTestCase {
    func testReplyButtonFocusesComposerAndPreservesDraft() async throws {
        let fixture = try await BotWorkFixture()
        let host = try groupWindow(fixture)
        host.showBotGroup(fixture.group.id)
        let chat = try XCTUnwrap(host.botChat)
        try XCTUnwrap(host.botWork).send("@主程 測試", in: fixture.group.id)
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        let reply = try botButton("回覆", in: chat.history.documentView)
        let window = try XCTUnwrap(host.window)
        let editor = chat.composer
        let undo = try XCTUnwrap(editor.undoManager)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: appearance)
            editor.insertText("@", replacementRange: editor.selectedRange())
            let expected = try XCTUnwrap(editor.textStorage).attributes(at: 0, effectiveRange: nil)
            undo.undo()
            reply.performClick(nil)
            for _ in 0..<2 {
                XCTAssertEqual(editor.string, "@主程 ")
                let inserted = try XCTUnwrap(editor.textStorage).attributes(at: 0, effectiveRange: nil)
                XCTAssertEqual(inserted[.font] as? NSFont, expected[.font] as? NSFont)
                XCTAssertEqual(inserted[.foregroundColor] as? NSColor, expected[.foregroundColor] as? NSColor)
                undo.undo()
                XCTAssertTrue(editor.string.isEmpty)
                undo.redo()
            }
            undo.undo()
        }

        chat.composer.insertText("修正 邊界", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(reply.accessibilityLabel(), "回覆 主程")
        reply.performClick(nil)
        XCTAssertEqual(chat.composer.string, "@主程 修正 邊界")
        XCTAssertTrue(host.window?.firstResponder === chat.composer)
        let status = try XCTUnwrap(botViews(NSTextField.self, in: chat.history.documentView).first {
            $0.stringValue.hasPrefix("工作中 ·")
        })
        let initialStatus = status.stringValue
        let ticked = await botEventually { status.stringValue != initialStatus }
        XCTAssertTrue(ticked)
    }
}

extension BotReplyTextTests {
    func testReplyUsesCurrentMemberIDThroughUndoRenamingQueueAndRetry() async throws {
        let fixture = try await BotWorkFixture(leadName: "主程", developerName: "主程 修正")
        let host = try groupWindow(fixture)
        host.showBotGroup(fixture.group.id)
        let work = try XCTUnwrap(host.botWork)
        let chat = try XCTUnwrap(host.botChat)
        let lead = fixture.group.leadID
        try work.send("先確認", in: fixture.group.id)
        let first = try await fixture.runner(0)
        defer { first.finish(.stopped) }
        try first.finish(reply: BotLeadReply(reply: "舊名字回覆", remember: "", work: nil, plans: []))
        try await fixture.wait { fixture.center.messages(in: fixture.group.conversationID).last?.state == .completed }
        try work.send("@主程 修正 另一個回覆", in: fixture.group.id)
        let developer = try await fixture.runner(1)
        XCTAssertEqual(developer.request?.agent, .codex)
        defer { developer.finish(.stopped) }
        let buttons = botViews(NSButton.self, in: chat.history.documentView).filter { $0.title == "回覆" }
        XCTAssertEqual(buttons.count, 2)
        let leadReply = try XCTUnwrap(buttons.first)
        let developerReply = try XCTUnwrap(buttons.last)
        try exerciseDraft(chat, leadReply: leadReply, developerReply: developerReply)
        host.showBot(lead)
        host.showBotGroup(fixture.group.id)
        XCTAssertEqual(chat.composer.undoManager?.canUndo, false)
        XCTAssertEqual(recipient(in: chat), "主程先回覆")
        try await exerciseDelivery(fixture, host: host, chat: chat, developer: developer)
    }

    private func recipient(in chat: BotChatView) -> String? {
        botViews(NSTextField.self, in: chat).first { $0.stringValue.hasSuffix("先回覆") }?.stringValue
    }

    private func exerciseDraft(_ chat: BotChatView, leadReply: NSButton, developerReply: NSButton) throws {
        let editor = chat.composer
        let undo = try XCTUnwrap(editor.undoManager)
        let start = NSRange(location: 0, length: 0)
        leadReply.performClick(nil)
        XCTAssertEqual(editor.string, "@主程 ")
        undo.undo()
        XCTAssertEqual(editor.string, "")
        editor.setMarkedText("ㄓ", selectedRange: start, replacementRange: start)
        leadReply.performClick(nil)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "ㄓ")
        editor.unmarkText()
        editor.insertText("修正 邊界", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        leadReply.performClick(nil)
        XCTAssertEqual(recipient(in: chat), "主程先回覆")
        developerReply.performClick(nil)
        XCTAssertEqual(editor.string, "@主程 修正 修正 邊界")
        undo.undo()
        XCTAssertEqual(editor.string, "@主程 修正 邊界")
        XCTAssertEqual(recipient(in: chat), "主程先回覆")
        undo.undo()
        XCTAssertEqual(editor.string, "修正 邊界")
        undo.redo()
        undo.redo()
        XCTAssertEqual(recipient(in: chat), "主程 修正先回覆")
        leadReply.performClick(nil)

        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.insertText("別", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.insertText("主", replacementRange: editor.selectedRange())
        XCTAssertEqual(recipient(in: chat), "主程 修正先回覆")
        editor.string = "修正 邊界"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        leadReply.performClick(nil)
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.insertText("別", replacementRange: editor.selectedRange())
        undo.undo()
        XCTAssertEqual(editor.string, "@主程 修正 邊界")
        XCTAssertEqual(recipient(in: chat), "主程 修正先回覆")

        editor.string = "修正 邊界"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        leadReply.performClick(nil)
    }

    private func exerciseDelivery(_ fixture: BotWorkFixture, host: MainWindowController, chat: BotChatView,
                                  developer: BotFakeRunner) async throws {
        let lead = fixture.group.leadID
        let work = try XCTUnwrap(host.botWork)
        let editor = chat.composer
        var configuration = try XCTUnwrap(work.members(of: fixture.group).lead?.configuration)
        configuration.name = "新名字"
        try fixture.center.edit(lead, configuration: configuration)
        XCTAssertEqual(editor.string, "@主程 修正 邊界")
        XCTAssertEqual(recipient(in: chat), "新名字先回覆")
        try work.send("@主程 修正 排隊", in: fixture.group.id)
        chat.send()
        XCTAssertEqual(editor.string, "@主程 修正 邊界")
        XCTAssertEqual(recipient(in: chat), "新名字先回覆")
        try developer.reply("開發者回覆")
        let queued = try await fixture.runner(2)
        defer { queued.finish(.stopped) }
        chat.send()
        XCTAssertTrue(editor.string.isEmpty)
        queued.finish(.stopped)
        let target = try await fixture.runner(3)
        defer { target.finish(.stopped) }
        XCTAssertEqual(fixture.center.messages(in: fixture.group.conversationID).last?.botID, lead)
        XCTAssertEqual(target.request?.agent, .claude)
        target.finish(.failed("模擬失敗"))
        try await fixture.wait { fixture.center.messages(in: fixture.group.conversationID).last?.state == .failed }
        let retryButton = try XCTUnwrap(botViews(NSButton.self, in: chat.history.documentView).last { $0.title == "再試一次" })
        retryButton.performClick(nil)
        let retry = try await fixture.runner(4)
        defer { retry.finish(.stopped) }
        XCTAssertEqual(retry.request?.agent, .claude)

        let menu = try groupAction(.replyLatest)
        XCTAssertTrue(host.validateMenuItem(menu))
        host.groupBotAction(menu)
        XCTAssertEqual(editor.string, "@主程 修正 ")
        let originalReply = try botButton("回覆", in: chat.history.documentView)
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.insertText("@主程 修正 原有草稿", replacementRange: editor.selectedRange())
        originalReply.performClick(nil)
        XCTAssertEqual(editor.string, "@新名字 @主程 修正 原有草稿")
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains { $0.stringValue == "主程" })
        XCTAssertThrowsError(try work.send("模擬", in: fixture.group.id, preferred: BotID()))
    }
}

extension BotReplyTextTests {
    func testLatestReplySkipsUnansweredTurns() async throws {
        let fixture = try await BotWorkFixture()
        let host = try groupWindow(fixture)
        host.showBotGroup(fixture.group.id)
        let menu = try groupAction(.replyLatest)
        let work = try XCTUnwrap(host.botWork)
        try work.send("@主程 第一則", in: fixture.group.id)
        let first = try await fixture.runner(0)
        defer { first.finish(.stopped) }
        XCTAssertFalse(host.validateMenuItem(menu))
        try first.reply("已回覆")
        try await fixture.wait { host.validateMenuItem(menu) }
        try work.send("還沒回覆", in: fixture.group.id)
        let second = try await fixture.runner(1)
        defer { second.finish(.stopped) }
        try work.send("排隊", in: fixture.group.id)
        host.groupBotAction(menu)
        XCTAssertEqual(host.botChat?.composer.string, "@主程 ")
        second.finish(.failed("模擬失敗"))
        let third = try await fixture.runner(2)
        third.finish(.stopped)
        try await fixture.wait { fixture.center.messages(in: fixture.group.conversationID).last?.state == .stopped }
        host.groupBotAction(menu)
        XCTAssertEqual(host.botChat?.composer.string, "@主程 ")
    }
}

extension BotReplyTextTests {
    func testReplyAfterTypingLeavesTheEventUndoGroupOpen() async throws {
        let fixture = try await BotWorkFixture()
        let host = try groupWindow(fixture)
        host.showBotGroup(fixture.group.id)
        let chat = try XCTUnwrap(host.botChat)
        let editor = chat.composer
        let undo = try XCTUnwrap(editor.undoManager)
        undo.beginUndoGrouping()
        let initialLevel = undo.groupingLevel
        editor.insertText("同一輪輸入", replacementRange: editor.selectedRange())
        chat.reply(to: fixture.group.leadID)
        XCTAssertGreaterThanOrEqual(undo.groupingLevel, initialLevel)
        XCTAssertEqual(editor.string, "@總監 同一輪輸入")
        if undo.groupingLevel >= initialLevel { undo.endUndoGrouping() }
    }
}
