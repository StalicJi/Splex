import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotHandoffScreenshotTests: XCTestCase {
    func testSimulatedHandoffLayoutAndSharedContinueAction() async throws {
        let f = try BotDiscussionFixture()
        let host = try f.bot("甲")
        let peer = try f.bot("跨專案確認規格的乙助理")
        let group = try f.create([host, peer, f.bot("丙")])
        let id = group.id
        defer { f.runners.forEach { $0.finish(.stopped) } }
        let controller = try f.window(self)
        controller.showBotDiscussion(id)
        let window = try XCTUnwrap(controller.window)
        let chat = try XCTUnwrap(controller.botChat)
        let history = try XCTUnwrap(chat.history.documentView)
        let menu = try groupAction(.continueDiscussion)
        XCTAssertEqual(menu.title, "繼續討論")
        XCTAssertFalse(controller.validateMenuItem(menu))
        XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { $0.stringValue == "甲先回覆" })
        XCTAssertTrue(botViews(NSTextField.self, in: chat).contains { $0.stringValue == "最多 6 次回覆" })

        try f.discussion.send("請討論", in: id)
        for index in 0..<4 {
            _ = try await f.request(index)
            let next = index == 3 ? "未加入的人" : index.isMultiple(of: 2) ? peer.name : host.name
            try f.runners[index].handoff("可選取的規格回覆", to: next, message: "請查同名欄位與專案規格。")
        }
        try await f.wait { f.discussion.state(id) == .idle }
        let handoffRow = try XCTUnwrap(botViews(BotChatHistoryRow.self, in: history).dropFirst().first)
        let title = try XCTUnwrap(botViews(NSTextField.self, in: handoffRow).first { $0.stringValue == "甲 → \(peer.name)" })
        XCTAssertEqual(title.accessibilityLabel(), "甲交接給\(peer.name)")
        XCTAssertTrue(botViews(NSTextField.self, in: handoffRow).contains { $0.stringValue == "請查同名欄位與專案規格。" })
        XCTAssertTrue(try botButton("回覆", in: handoffRow).isEnabled)
        XCTAssertTrue(botViews(NSTextField.self, in: history).contains { $0.stringValue.contains("未交接") })

        try f.discussion.send("再討論一次", in: id)
        for index in 4..<10 {
            _ = try await f.request(index)
            XCTAssertEqual(botViews(NSTextField.self, in: chat).first { $0.accessibilityLabel() == "討論狀態" }?.stringValue,
                           "回答中，第 \(index - 3)／6 次")
            try f.runners[index].handoff("模擬回答", to: index.isMultiple(of: 2) ? peer.name : host.name, message: "接手吧")
        }
        try await f.wait { f.discussion.state(id) == .pending }
        XCTAssertEqual(f.discussion.statusText(id), "已達 6 次，還有甲要接著說")
        let clip = chat.history.contentView
        for width: CGFloat in [760, 1180] {
            for appearance: NSAppearance.Name in [.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                window.setContentSize(NSSize(width: width, height: 650))
                window.contentView?.layoutSubtreeIfNeeded()
                func capture(at offset: CGFloat, name: String) throws {
                    clip.scroll(to: NSPoint(x: 0, y: max(0, offset)))
                    chat.history.reflectScrolledClipView(clip)
                    try captureGroupUI(chat, as: "chat-handoff-\(name)-\(Int(width))-\(appearance.rawValue)")
                }
                try capture(at: handoffRow.frame.minY, name: "turn")
                try capture(at: history.bounds.height - clip.bounds.height, name: "limit")
                XCTAssertGreaterThan(title.frame.width, 0)
                XCTAssertTrue(controller.validateMenuItem(menu))
                XCTAssertTrue(try botButton("繼續討論", in: history).isEnabled)
            }
        }

        let reply = try XCTUnwrap(botViews(GitLabTextView.self, in: handoffRow).first)
        XCTAssertTrue(window.makeFirstResponder(reply))
        let selection = NSRange(location: 1, length: 3)
        reply.setSelectedRange(selection)
        clip.scroll(to: NSPoint(x: 0, y: handoffRow.frame.minY + 2))
        chat.history.reflectScrolledClipView(clip)
        let offset = clip.bounds.minY
        let root = group.members[0].projectRoot
        try FileManager.default.moveItem(atPath: root, toPath: root + "-暫停")
        controller.showBotDiscussion(id)
        XCTAssertFalse(controller.validateMenuItem(menu))
        let disabled = try botButton("繼續討論", in: history)
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertTrue(disabled.toolTip?.contains("甲暫停") == true)
        XCTAssertEqual(disabled.toolTip, menu.toolTip)
        XCTAssertEqual(reply.selectedRange(), selection)
        XCTAssertEqual(clip.bounds.minY, offset, accuracy: 1)

        try FileManager.default.moveItem(atPath: root + "-暫停", toPath: root)
        controller.showBotDiscussion(id)
        let button = try botButton("繼續討論", in: history)
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(controller.validateMenuItem(menu))
        controller.groupBotAction(menu)
        button.performClick(nil)
        _ = try await f.request(10)
        XCTAssertFalse(controller.validateMenuItem(menu))
        XCTAssertEqual(f.starts.count, 11)
        XCTAssertEqual(f.starts[10].discussions[0].round?.limit, 12)
        for index in 10..<16 {
            _ = try await f.request(index)
            try f.runners[index].handoff("繼續回答", to: index.isMultiple(of: 2) ? peer.name : host.name, message: "再次接手")
        }
        try await f.wait { f.discussion.state(id) == .pending }
        try botButton("繼續討論", in: history).performClick(nil)
        _ = try await f.request(16)
        XCTAssertEqual(f.starts[16].discussions[0].round?.limit, 18)
        try f.runners[16].handoff("討論完成")
        try await f.wait { f.discussion.state(id) == .idle }
    }

    func testWorkGroupDoesNotOfferDiscussionContinuation() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        controller.showBotGroup(f.group.id)
        let chat = try XCTUnwrap(controller.botChat)
        try f.coordinator.send("請提供工作建議", in: f.group.id)
        try await f.runner(0).finish(reply: BotLeadReply(reply: "建議", remember: "", work: nil, plans: []))
        try await f.wait { f.center.messages(in: f.group.conversationID).last?.state == .completed }
        XCTAssertFalse(controller.validateMenuItem(try groupAction(.continueDiscussion)))
        XCTAssertFalse(botViews(NSButton.self, in: chat).contains { $0.title == "繼續討論" })
    }
}
