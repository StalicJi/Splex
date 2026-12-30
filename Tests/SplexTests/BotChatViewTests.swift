import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotChatViewTests: XCTestCase {
    func testSimulatedSendQueueStopFailureRetryAndPlainText() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let content = "<b>標記</b> **粗體** https://example.invalid/"
        func type(_ text: String) {
            chat.composer.string = text
            chat.textDidChange(Notification(name: NSText.didChangeNotification))
        }

        type(content)
        chat.sendButton.performClick(nil)
        let first = try await fixture.runner(0)
        defer { first.finish(.stopped) }
        let quoted = String(decoding: try JSONEncoder().encode(content), as: UTF8.self)
        XCTAssertTrue(first.request?.prompt.contains(quoted) == true)
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains {
            $0.stringValue == content && $0.isSelectable
        })
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains {
            $0.stringValue.hasPrefix("工作中 ·")
        })

        type("等一則")
        chat.sendButton.performClick(nil)
        type("不能再送")
        XCTAssertFalse(chat.sendButton.isEnabled)
        XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { !$0.isHidden && $0.stringValue == "已有一則訊息在等待。" })
        chat.send()
        XCTAssertEqual(fixture.center.messages(in: bot.directConversationID).map(\.state), [.working, .queued])
        XCTAssertEqual(fixture.runners.count, 1)

        try first.reply(content)
        let second = try await fixture.runner(1)
        defer { second.finish(.stopped) }
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains { $0.stringValue.hasPrefix("工作了 ") })
        second.finish(.failed("模擬失敗"))
        let failed = await botEventually { fixture.center.messages(in: bot.directConversationID).last?.state == .failed }
        XCTAssertTrue(failed)
        try botButton("再試一次", in: chat.history.documentView).performClick(nil)
        let third = try await fixture.runner(2)
        defer { third.finish(.stopped) }
        XCTAssertEqual(fixture.center.messages(in: bot.directConversationID).last?.content, "等一則")
        XCTAssertTrue(third.request?.prompt.contains("等一則") == true)
        try botButton("停止", in: chat.history.documentView).performClick(nil)
        XCTAssertEqual(third.stops, [false])
        XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains { $0.stringValue == "已停止" })
    }

    func testCommandReturnRespectsMarkedTextAndDraftsArePerBot() async throws {
        let fixture = try BotCenterFixture()
        let first = try fixture.createBot("模擬甲")
        let second = try fixture.createBot("模擬乙")
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(first.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let editor = chat.composer
        editor.insertText("第一份草稿", replacementRange: editor.selectedRange())
        host.controller.showBot(second.id)
        editor.insertText("另一份草稿", replacementRange: editor.selectedRange())
        host.controller.showBot(first.id)
        XCTAssertEqual(editor.string, "第一份草稿")

        let replacement = NSRange(location: (editor.string as NSString).length, length: 0)
        editor.setMarkedText("ㄧ", selectedRange: NSRange(location: 1, length: 0), replacementRange: replacement)
        XCTAssertTrue(editor.hasMarkedText())
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: 0, windowNumber: host.window.windowNumber, context: nil,
                                                  characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(editor.performKeyEquivalent(with: event))
        XCTAssertTrue(fixture.center.messages(in: first.directConversationID).isEmpty)
        editor.unmarkText()
        editor.insertNewline(nil)
        XCTAssertTrue(editor.string.contains("\n"))
        XCTAssertTrue(editor.performKeyEquivalent(with: event))
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        XCTAssertTrue(editor.string.isEmpty)
        host.controller.showBot(second.id)
        XCTAssertEqual(editor.string, "另一份草稿")
    }

    func testScrolledConversationKeepsPositionAndBottomFollowsNewMessages() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        var document = BotDocument()
        document.bots = [bot]
        document.conversations[bot.directConversationID] = (1...24).map {
            fixture.message(bot, content: "模擬歷史 \($0)")
        }
        try fixture.repository.save(document)
        let center = fixture.makeCenter()
        let host = try botTestWindow(center: center)
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let scroll = chat.history
        let clip = scroll.contentView
        let documentView = try XCTUnwrap(scroll.documentView)
        host.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(documentView.bounds.height, clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: 160))
        scroll.reflectScrolledClipView(clip)
        try center.send("模擬更新", to: bot.id)
        let runner = try await fixture.runner(0)
        try runner.reply("仍在上方閱讀")
        let updated = await botEventually { center.messages(in: bot.directConversationID).last?.state == .completed }
        XCTAssertTrue(updated)
        XCTAssertEqual(clip.bounds.minY, 160, accuracy: 1)
        clip.scroll(to: NSPoint(x: 0, y: documentView.bounds.height - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        try center.send("底部模擬更新", to: bot.id)
        let next = try await fixture.runner(1)
        defer { next.finish(.stopped) }
        XCTAssertEqual(clip.bounds.maxY, documentView.bounds.height, accuracy: 2)
    }
}

extension BotChatViewTests {
    func testQueueFeedbackReflowKeepsHistoryAtBottomAndScrolledPosition() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        var document = BotDocument()
        document.bots = [bot]
        document.conversations[bot.directConversationID] = (1...20).map { fixture.message(bot, content: "模擬歷史 \($0)") }
        try fixture.repository.save(document)
        let center = fixture.makeCenter()
        let host = try botTestWindow(center: center)
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        try center.send("執行中的訊息", to: bot.id)
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        let scroll = chat.history
        let clip = scroll.contentView
        let history = try XCTUnwrap(scroll.documentView)
        chat.layoutSubtreeIfNeeded()
        clip.scroll(to: NSPoint(x: 0, y: history.bounds.height - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        let oldHeight = clip.bounds.height

        chat.composer.string = "等待中的訊息"
        chat.textDidChange(Notification(name: NSText.didChangeNotification))
        chat.sendButton.performClick(nil)
        chat.layoutSubtreeIfNeeded()
        XCTAssertLessThan(clip.bounds.height, oldHeight)
        XCTAssertEqual(clip.bounds.maxY, history.bounds.height, accuracy: 1, "等待說明換行排版後仍看到最後一則")

        clip.scroll(to: NSPoint(x: 0, y: 160))
        scroll.reflectScrolledClipView(clip)
        center.stop(bot.directConversationID)
        chat.layoutSubtreeIfNeeded()
        XCTAssertEqual(clip.bounds.minY, 160, accuracy: 1, "等待說明消失時維持閱讀位置")
    }
}

extension BotChatViewTests {
    func testWindowResizeKeepsBottomAndPreservesReadingOffset() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        var document = BotDocument()
        document.bots = [bot]
        let longText = String(repeating: "模擬對話會隨著視窗寬度換行。", count: 12)
        document.conversations[bot.directConversationID] = (1...24).map {
            fixture.message(bot, content: "\($0) \(longText)")
        }
        try fixture.repository.save(document)
        let host = try botTestWindow(center: fixture.makeCenter())
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let scroll = chat.history
        let clip = scroll.contentView
        let history = try XCTUnwrap(scroll.documentView)
        func resize(_ size: NSSize) {
            host.window.setContentSize(size)
            host.window.contentView?.layoutSubtreeIfNeeded()
        }
        func move(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
        }
        move(to: history.bounds.height - clip.bounds.height)
        let oldHeight = clip.bounds.height
        resize(NSSize(width: 790, height: 480))
        XCTAssertLessThan(clip.bounds.height, oldHeight)
        XCTAssertEqual(clip.bounds.maxY, history.bounds.height, accuracy: 1)
        let anchor = botViews(BotChatHistoryRow.self, in: history)[9]
        move(to: anchor.frame.minY + 5)
        resize(NSSize(width: 1180, height: 720))
        XCTAssertEqual(clip.bounds.minY - anchor.frame.minY, 5, accuracy: 1)
    }
}

extension BotChatViewTests {
    func testUndoStaysWithinTheCurrentDraft() throws {
        let fixture = try BotCenterFixture()
        let first = try fixture.createBot("模擬甲")
        let second = try fixture.createBot("模擬乙")
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(first.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let editor = chat.composer
        for character in "hello world" {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber, context: nil,
                characters: String(character), charactersIgnoringModifiers: String(character),
                isARepeat: false, keyCode: character == " " ? 49 : 0))
            host.window.sendEvent(key)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(editor.string, "hello world")
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(editor.undoManager?.canUndo, false)
        editor.insertText("第一份草稿", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.undoManager?.canUndo, true)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "")
        editor.insertText("另一份草稿", replacementRange: editor.selectedRange())
        host.controller.showBot(second.id)
        XCTAssertEqual(editor.undoManager?.canUndo, false)
        editor.insertText("送出的草稿", replacementRange: editor.selectedRange())
        chat.send()
        XCTAssertEqual(editor.undoManager?.canUndo, false)
        fixture.center.stop(second.directConversationID)
    }

}

extension BotChatViewTests {
    func testQueuedMessageStillShowsPersistenceFailure() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        try fixture.center.send("模擬進行中", to: bot.id)
        let runner = try await fixture.runner(0)
        defer { runner.finish(.stopped) }
        let file = fixture.repository.fileURL
        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("original"))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try fixture.center.send("模擬等待中", to: bot.id)
        XCTAssertFalse(chat.sendButton.isEnabled)
        XCTAssertTrue(botViews(NSTextField.self, in: chat).contains {
            !$0.isHidden && $0.stringValue.contains("已有一則訊息在等待")
                && $0.stringValue.contains("無法儲存 bots.json")
        })
    }

    func testStoredDurationOutsideIntegerRangeRendersAsCompleted() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        var past = fixture.message(bot, content: "模擬已完成")
        past.duration = .greatestFiniteMagnitude
        var document = BotDocument()
        document.bots = [bot]
        document.conversations[bot.directConversationID] = [past]
        try fixture.repository.save(document)
        let host = try botTestWindow(center: fixture.makeCenter())
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { $0.stringValue == "已完成" })
    }
}

extension BotChatViewTests {
    func testResizingTallReplyKeepsTheVisibleParagraph() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        var document = BotDocument()
        document.bots = [bot]
        var message = fixture.message(bot)
        message.reply = (1...60).map { "\($0)段：" + String(repeating: "閱讀位置應該跟著文字。", count: 14) }.joined(separator: "\n\n")
        document.conversations[bot.directConversationID] = [message]
        try fixture.repository.save(document)
        let host = try botTestWindow(center: fixture.makeCenter())
        host.controller.showBot(bot.id)
        let chat = try XCTUnwrap(host.controller.botChat)
        let scroll = chat.history
        let clip = scroll.contentView
        let text = try XCTUnwrap(botViews(GitLabTextView.self, in: scroll.documentView).first)
        let layout = try XCTUnwrap(text.layoutManager)
        let container = try XCTUnwrap(text.textContainer)
        func setWidth(_ width: CGFloat) {
            host.window.setContentSize(NSSize(width: width, height: 720))
            host.window.contentView?.layoutSubtreeIfNeeded()
        }
        func topParagraph() -> Int {
            let y = text.convert(NSPoint(x: 0, y: clip.bounds.minY + 1), from: clip).y - text.textContainerOrigin.y
            let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
            let content = text.string as NSString
            return content.paragraphRange(for: NSRange(location: layout.characterIndexForGlyph(at: glyph), length: 0)).location
        }
        for (fraction, widths) in [(0.5, [1500, 640]), (0.8, [760, 900, 1100, 1500, 1100, 900, 760, 640])] {
            setWidth(640)
            clip.scroll(to: NSPoint(x: 0, y: text.bounds.height * fraction))
            scroll.reflectScrolledClipView(clip)
            let paragraph = topParagraph()
            for width in widths {
                setWidth(CGFloat(width))
                XCTAssertEqual(topParagraph(), paragraph, "讀到 \(fraction) 時改寬至 \(width)pt")
            }
        }
    }
}
