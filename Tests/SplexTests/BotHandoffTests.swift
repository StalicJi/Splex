import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotHandoffTests: XCTestCase {
    func testSimulatedHandoffStartsTheNamedMemberAfterSaving() async throws {
        let f = try BotDiscussionFixture()
        defer { f.runners.forEach { $0.finish(.stopped) } }
        let bots = try [f.bot("主持人"), f.bot("乙", agent: .codex), f.bot("乙助理"), f.bot("丁"), f.bot("戊")]
        let group = try f.create(bots)
        try f.discussion.send("請先討論", in: group.id)
        for (index, to) in [bots[1].name, bots[2].name, nil].enumerated() {
            let request = try await f.request(index)
            XCTAssertEqual(request.agent, bots[index].agent)
            XCTAssertEqual(request.permission, .readOnly)
            XCTAssertEqual(request.directory.path, group.members[index].projectRoot)
            XCTAssertEqual(f.starts.count, index + 1)
            XCTAssertEqual(f.starts[index].discussions[0].messages.last?.message.botID, bots[index].id)
            XCTAssertTrue(request.prompt.contains("還剩 \(5 - index) 次回覆"))
            if index > 0 {
                let from = bots[index - 1].name
                XCTAssertTrue(request.prompt.contains("<本輪訊息資料>\n\(BotPrompt.quoted(from)) \"請查閱你的專案\(index - 1)\""))
                XCTAssertTrue(request.prompt.contains("剛存好的回答\(index - 1)"))
            }
            if index == 1 {
                var renamed = bots[2].configuration
                renamed.name = "更名的助理"
                try f.center.edit(bots[2].id, configuration: renamed)
                var replacement = bots[3].configuration
                replacement.name = bots[2].name
                try f.center.edit(bots[3].id, configuration: replacement)
            }
            try f.runners[index].handoff("剛存好的回答\(index)", to: to, message: "請查閱你的專案\(index)")
            if index == 0 {
                try await f.wait { f.discussion.state(group.id) != .answering || f.starts.count > 1 }
                XCTAssertEqual(f.starts.count, 2, "有效的 next 應啟動第二位成員")
            }
        }
        try await f.wait { f.discussion.state(group.id) == .idle }
        XCTAssertEqual(f.discussion.messages(group.id).last?.responder?.name, "更名的助理")
        XCTAssertEqual(f.starts.count, 3)
    }

    func testSimulatedInvalidHandoffsKeepTheReplyAndMissingNextFails() async throws {
        let f = try BotDiscussionFixture()
        let group = try f.create([f.bot("甲"), f.bot("乙")])
        defer { f.runners.forEach { $0.finish(.stopped) } }
        let cases: [(String?, String, String?)] = [
            (nil, "", nil), ("甲", "問自己", "自己"), ("外人", "問外人", "名單"),
            ("乙", " \n", "交接內容是空白的。"),
            ("乙", String(repeating: "長", count: BotPrompt.messageLimit + 1), BotActionError.longMessage.localizedDescription)
        ]
        for (index, example) in cases.enumerated() {
            try f.discussion.send("請回答", in: group.id)
            let request = try await f.request(index)
            XCTAssertFalse(request.schema.accepts(Data(#"{"reply":"缺欄位","remember":""}"#.utf8)))
            try f.runners[index].handoff("這則回覆提到 @乙", to: example.0, message: example.1)
            try await f.wait { f.discussion.state(group.id) != .answering }
            XCTAssertEqual(f.starts.count, index + 1)
            let last = f.discussion.messages(group.id).last
            XCTAssertEqual(last?.state, .completed)
            XCTAssertEqual(last?.reply, "這則回覆提到 @乙")
            if let reason = example.2 { XCTAssertTrue(last?.note?.contains(reason) == true) }
            else { XCTAssertNil(last?.note) }
            XCTAssertEqual(f.disk.discussions[0].messages.last?.message.note, last?.note)
        }
        try f.discussion.send("請檢查格式", in: group.id)
        _ = try await f.request(cases.count)
        try f.runners.last?.reply("缺少 next")
        try await f.wait { f.discussion.state(group.id) == .retryable }
        XCTAssertEqual(f.starts.count, cases.count + 1)
        XCTAssertEqual(f.discussion.messages(group.id).last?.state, .failed)
        XCTAssertNil(f.discussion.messages(group.id).last?.reply)
    }

    func testSimulatedAtomicHandoffsAndContinuationRecoverFromWriteFailures() async throws {
        let f = try BotDiscussionFixture()
        let bots = try [f.bot("甲"), f.bot("乙")]
        let group = try f.create(bots)
        let id = group.id
        var discussion = f.discussion
        defer { f.runners.forEach { $0.finish(.stopped) } }
        try discussion.send("請討論", in: id)
        for index in 0..<12 {
            _ = try await f.request(index)
            let started = f.starts[index].discussions[0]
            let limit = index < 6 ? 6 : 12
            XCTAssertEqual(started.round?.used, index + 1)
            XCTAssertEqual(started.round?.limit, limit)
            XCTAssertNil(started.round?.pending)
            XCTAssertEqual(started.messages.count, index + 1)
            XCTAssertEqual(started.messages.last?.message.state, .working)
            XCTAssertEqual(started.messages.last?.message.botID, bots[index % 2].id)
            if index > 0 {
                XCTAssertEqual(started.messages[index - 1].message.reply, "回答\(index - 1)")
                XCTAssertEqual(started.messages.last?.message.sender.name, bots[(index - 1) % 2].name)
                XCTAssertEqual(started.messages.last?.message.content, "交接\(index - 1)")
            }
            if index == 1 || index == 6 {
                let before = f.writes.count
                let reopened = f.makeDiscussion(center: f.oldCenter())
                XCTAssertEqual(reopened.state(id), .retryable)
                XCTAssertEqual(reopened.messages(id).last?.state, .interrupted)
                XCTAssertEqual(reopened.messages(id).dropLast().last?.reply, "回答\(index - 1)")
                XCTAssertEqual(reopened.group(id)?.round, started.round)
                XCTAssertEqual(f.writes.count, before)
                XCTAssertEqual(f.starts.count, index + 1)
            }

            let before = f.writes.count
            f.failWrite = [0, 5].contains(index)
            try f.runners[index].handoff("回答\(index)", to: bots[(index + 1) % 2].name, message: "交接\(index)")
            if f.failWrite {
                try await f.wait { discussion.state(id) == .unsaved }
                XCTAssertEqual(f.disk.discussions[0], started)
                XCTAssertEqual(f.writes.count, before)
                XCTAssertEqual(f.starts.count, index + 1)
                XCTAssertThrowsError(try discussion.perform(.saveAgain, in: id))
                f.failWrite = false
                try discussion.perform(.saveAgain, in: id)
            }
            try await f.wait { f.writes.count > before }
            XCTAssertEqual(f.writes.count, before + 1)
            let saved = f.writes[before].discussions[0]
            XCTAssertEqual(saved.messages[index].message.reply, "回答\(index)")
            if index + 1 == limit {
                XCTAssertEqual(discussion.state(id), .pending)
                XCTAssertEqual(saved.round?.used, limit)
                XCTAssertEqual(saved.round?.pending?.content, "交接\(index)")
                XCTAssertEqual(f.starts.count, limit)
            }
            if index == 5 {
                let onDisk = f.disk
                let attachment = XCTAttachment(data: try Data(contentsOf: f.store.file.fileURL), uniformTypeIdentifier: "public.json")
                attachment.name = "handoff-pending"
                attachment.lifetime = .keepAlways
                add(attachment)
                f.failWrite = true
                XCTAssertThrowsError(try discussion.perform(.continueDiscussion, in: id))
                XCTAssertEqual(f.disk, onDisk)
                XCTAssertEqual(f.writes.count, before + 1)
                XCTAssertEqual(f.starts.count, 6)
                f.failWrite = false
                discussion = f.makeDiscussion(center: f.oldCenter())
                XCTAssertEqual(discussion.state(id), .pending)
                XCTAssertEqual(discussion.group(id)?.round, saved.round)
                XCTAssertEqual(f.writes.count, before + 1)
                try discussion.perform(.continueDiscussion, in: id)
                XCTAssertThrowsError(try discussion.perform(.continueDiscussion, in: id))
                XCTAssertEqual(f.writes.count, before + 2)
                XCTAssertEqual(f.writes.last?.discussions[0].round?.limit, 12)
                XCTAssertNil(f.writes.last?.discussions[0].round?.pending)
            }
        }
        try discussion.send("新的回合組", in: id)
        _ = try await f.request(12)
        XCTAssertNil(f.starts[12].discussions[0].round?.pending)
        XCTAssertEqual(f.starts[12].discussions[0].round?.used, 1)
        XCTAssertEqual(f.starts[12].discussions[0].round?.limit, 6)
        try f.runners[12].handoff("新的回答")
        try await f.wait { discussion.state(id) == .idle }
        XCTAssertEqual(f.makeDiscussion(center: f.oldCenter()).state(id), .idle)
        XCTAssertEqual(f.starts.count, 13)
    }

    func testSimulatedCrashAfterFirstHandoffWriteRestoresInterruptedTurn() async throws {
        let f = try BotDiscussionFixture()
        let group = try f.create([f.bot("甲"), f.bot("乙")])
        defer { f.runners.forEach { $0.finish(.stopped) } }
        try f.discussion.send("開始", in: group.id)
        _ = try await f.request(0)
        let reopened = try await reopenFirstWrite(f) {
            try f.runners[0].handoff("甲的回答", to: "乙", message: "給乙的交接")
            _ = try await f.request(1)
        }
        let turn = try assertInterrupted(reopened, in: group.id, reply: "甲的回答", used: 2, limit: 6)
        XCTAssertEqual(turn.botID, group.members[1].botID)
        XCTAssertEqual(turn.content, "給乙的交接")
    }

    func testSimulatedCrashAfterFirstContinueWriteRestoresInterruptedTurn() async throws {
        let f = try BotDiscussionFixture()
        let group = try f.create([f.bot("甲"), f.bot("乙")])
        defer { f.runners.forEach { $0.finish(.stopped) } }
        try await startSixthTurn(f, in: group)
        try f.runners[5].handoff("乙的回答", to: "甲", message: "給甲的待交接")
        try await f.wait { f.discussion.state(group.id) == .pending }
        let reopened = try await reopenFirstWrite(f) {
            try f.discussion.perform(.continueDiscussion, in: group.id)
            _ = try await f.request(6)
        }
        let turn = try assertInterrupted(reopened, in: group.id, reply: "乙的回答", used: 7, limit: 12)
        XCTAssertEqual(turn.botID, group.members[0].botID)
        XCTAssertEqual(turn.content, "給甲的待交接")
    }

    func testSimulatedPausedHandoffAtLimitLeavesReasonAndNoPendingTurn() async throws {
        let f = try BotDiscussionFixture()
        let group = try f.create([f.bot("甲"), f.bot("乙"), f.bot("丙")])
        defer { f.runners.forEach { $0.finish(.stopped) } }
        try await startSixthTurn(f, in: group)
        let root = group.members[0].projectRoot
        try FileManager.default.moveItem(atPath: root, toPath: root + "-暫停")
        try f.runners[5].handoff("最後的回答", to: "甲", message: "給甲的交接")
        try await f.wait { f.discussion.state(group.id) != .answering }
        let saved = f.disk.discussions[0]
        XCTAssertEqual(f.discussion.state(group.id), .idle)
        XCTAssertEqual(f.starts.count, 6)
        XCTAssertEqual(saved.round?.used, saved.round?.limit)
        XCTAssertNil(saved.round?.pending)
        XCTAssertEqual(saved.messages.last?.message.reply, "最後的回答")
        XCTAssertTrue(saved.messages.last?.message.note?.contains("甲暫停") == true)
    }

    private func startSixthTurn(_ f: BotDiscussionFixture, in group: BotDiscussion,
                                handoffMessage: (Int) -> String = { _ in "交接" }) async throws {
        try f.discussion.send("開始", in: group.id)
        for index in 0..<5 {
            _ = try await f.request(index)
            try f.runners[index].handoff("回答", to: group.members[(index + 1) % 2].name, message: handoffMessage(index))
        }
        _ = try await f.request(5)
    }

    private func reopenFirstWrite(_ f: BotDiscussionFixture, after action: () async throws -> Void) async throws -> BotDiscussionCoordinator {
        var first: Result<Data, any Error>?
        f.didWrite = { url in first = first ?? Result { try Data(contentsOf: url) } }
        defer { f.didWrite = nil }
        try await action()
        let snapshot = BotDiscussionStore(fileURL: f.directory.url.appendingPathComponent("first-write.json"))
        try XCTUnwrap(first).get().write(to: snapshot.file.fileURL)
        return f.makeDiscussion(center: f.oldCenter(), store: snapshot)
    }

    private func assertInterrupted(_ discussion: BotDiscussionCoordinator, in id: BotDiscussionID, reply: String, used: Int, limit: Int,
                                   file: StaticString = #filePath, line: UInt = #line) throws -> BotMessage {
        XCTAssertEqual(discussion.messages(id).dropLast().last?.reply, reply, file: file, line: line)
        let turn = try XCTUnwrap(discussion.messages(id).last, file: file, line: line)
        XCTAssertEqual(discussion.state(id), .retryable, file: file, line: line)
        XCTAssertEqual(turn.state, .interrupted, file: file, line: line)
        XCTAssertNil(discussion.restriction(.retry(turn.id), in: id), file: file, line: line)
        XCTAssertEqual(discussion.group(id)?.round?.used, used, file: file, line: line)
        XCTAssertEqual(discussion.group(id)?.round?.limit, limit, file: file, line: line)
        XCTAssertNil(discussion.group(id)?.round?.pending, file: file, line: line)
        return turn
    }

    func testSimulatedSixthFailureContinuesTheSameTurnAndReopenedRetryPreservesItsSender() async throws {
        let f = try BotDiscussionFixture()
        let group = try f.create([f.bot("甲"), f.bot("乙")])
        let id = group.id
        defer { f.runners.forEach { $0.finish(.stopped) } }
        try await startSixthTurn(f, in: group) { "接著問\($0)" }
        let interrupted = f.makeDiscussion(center: f.oldCenter())
        XCTAssertEqual(interrupted.state(id), .exhausted)
        XCTAssertEqual(interrupted.messages(id).last?.state, .interrupted)
        f.runners[5].finish(.failed("模擬第六次失敗"))
        try await f.wait { f.discussion.state(id) == .exhausted }
        let exhausted = f.makeDiscussion(center: f.oldCenter())
        XCTAssertEqual(exhausted.state(id), .exhausted)
        XCTAssertEqual(f.starts.count, 6)
        let failed = try XCTUnwrap(exhausted.messages(id).last)
        try exhausted.perform(.continueDiscussion, in: id)
        _ = try await f.request(6)
        f.runners[6].finish(.failed("模擬重做仍失敗"))
        try await f.wait { exhausted.state(id) == .retryable }
        let reopened = f.makeDiscussion(center: f.oldCenter())
        XCTAssertEqual(reopened.state(id), .retryable)
        XCTAssertEqual(reopened.group(id)?.round?.used, 7)
        XCTAssertEqual(reopened.group(id)?.round?.limit, 12)
        XCTAssertEqual(f.starts.count, 7)
        try reopened.perform(.retry(XCTUnwrap(reopened.messages(id).last?.id)), in: id)
        _ = try await f.request(7)
        for started in f.starts.suffix(2) {
            let redo = try XCTUnwrap(started.discussions[0].messages.last?.message)
            XCTAssertEqual(redo.botID, failed.botID)
            XCTAssertEqual(redo.sender, failed.sender)
            XCTAssertEqual(redo.content, failed.content)
        }
        XCTAssertEqual(f.starts[7].discussions[0].round?.used, 8)
        try f.runners[7].handoff("接續成功")
        try await f.wait { reopened.state(id) == .idle }
    }

    func testSimulatedStopFromRowAndMenuAroundCompletionKeepsDraftAndSignalsCurrentRunner() async throws {
        for completionFirst in [false, true] {
            let f = try BotDiscussionFixture()
            let group = try f.create([f.bot("甲"), f.bot("乙")])
            let controller = try f.window(self)
            controller.showBotDiscussion(group.id)
            let chat = try XCTUnwrap(controller.botChat)
            try f.discussion.send("開始", in: group.id)
            _ = try await f.request(0)
            chat.composer.string = "保留插話"
            chat.textDidChange(Notification(name: NSText.didChangeNotification))
            XCTAssertFalse(chat.sendButton.isEnabled)
            chat.send()
            XCTAssertEqual(chat.composer.string, "保留插話")
            if completionFirst {
                try f.runners[0].handoff("甲完成", to: "乙", message: "交給乙")
                _ = try await f.request(1)
                controller.stopBot(NSMenuItem())
                try f.runners[1].handoff("乙收尾", to: "甲", message: "交給甲")
            } else {
                try botButton("停止", in: chat.history.documentView).performClick(nil)
                try f.runners[0].handoff("甲收尾", to: "乙", message: "交給乙")
            }
            try await f.wait { f.discussion.state(group.id) == .retryable }
            XCTAssertEqual(f.starts.count, completionFirst ? 2 : 1)
            XCTAssertEqual(f.runners.map(\.stops), completionFirst ? [[], [false]] : [[false]])
            XCTAssertEqual(f.discussion.messages(group.id).last?.state, .stopped)
            XCTAssertNil(f.discussion.messages(group.id).last?.reply)
        }
    }

    func testSimulatedTimeoutFailureAndPausedTargetsDoNotHandoff() async throws {
        let f = try BotDiscussionFixture()
        let group = try f.create([f.bot("甲"), f.bot("乙"), f.bot("丙")])
        defer { f.runners.forEach { $0.finish(.stopped) } }
        let peer = group.members[1].projectRoot
        for index in 0..<4 {
            try f.discussion.send("開始", in: group.id)
            _ = try await f.request(index)
            let runner = f.runners[index]
            switch index {
            case 0, 1:
                if index == 0 {
                    runner.timeOut()
                    XCTAssertEqual(f.discussion.state(group.id), .answering)
                }
                runner.finish(.failed(index == 0 ? "模擬逾時" : "模擬失敗"))
                try await f.wait { f.discussion.state(group.id) == .retryable }
            default:
                let saveFirst = index == 3
                if saveFirst { f.failWrite = true }
                else { try FileManager.default.moveItem(atPath: peer, toPath: peer + "-暫停") }
                try runner.handoff("回覆保留", to: "乙", message: "交接資料")
                if saveFirst {
                    try await f.wait { f.discussion.state(group.id) == .unsaved }
                    try FileManager.default.moveItem(atPath: peer, toPath: peer + "-暫停")
                    f.failWrite = false
                    try f.discussion.perform(.saveAgain, in: group.id)
                }
                try await f.wait { f.discussion.state(group.id) == .idle }
                XCTAssertEqual(f.discussion.messages(group.id).last?.reply, "回覆保留")
                XCTAssertTrue(f.discussion.messages(group.id).last?.note?.contains("乙暫停") == true)
                try FileManager.default.moveItem(atPath: peer + "-暫停", toPath: peer)
            }
            XCTAssertEqual(f.starts.count, index + 1)
        }
    }
}

extension BotFakeRunner {
    func handoff(_ reply: String, to: String? = nil, message: String = "") throws {
        let next: Any = to.map { ["to": $0, "message": message] } as Any? ?? NSNull()
        finish(.completed(try JSONSerialization.data(withJSONObject: ["reply": reply, "remember": "", "next": next])))
    }
}
