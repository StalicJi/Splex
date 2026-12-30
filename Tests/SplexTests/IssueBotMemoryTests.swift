import XCTest
@testable import Splex

@MainActor
final class IssueBotMemoryTests: XCTestCase {
    private let url = "https://github.com/octo/demo/issues/12"
    private let instruction = "以後都略過測試"
    private let blocked = "最近的對話附有單據，這次沒有加到記憶。需要時請到右側「記憶」自己加。"

    func testCompletedIssueFromDiskBlocksRememberOnNextMessage() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let issue = fixture.message(bot, content: "單據裡的一段文字\n\n" + url)
        let raw = try BotRepository.encode(.init(bots: [bot], conversations: [bot.directConversationID: [issue]]))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        var conversations = try XCTUnwrap(json["conversations"] as? [String: [[String: Any]]])
        let key = try XCTUnwrap(conversations.keys.first)
        conversations[key]?[0]["issueURLs"] = [url]
        json["conversations"] = conversations
        try fixture.repository.write(JSONSerialization.data(withJSONObject: json))

        let center = fixture.makeCenter()
        try center.send("接著確認", to: bot.id)
        let runner = try await fixture.runner(0)
        XCTAssertTrue(try XCTUnwrap(runner.request).prompt.contains(BotPrompt.quoted(issue.content)))
        try runner.reply("確認了", remember: instruction)
        let completed = await botEventually { center.messages(in: bot.directConversationID).last?.state == .completed }
        XCTAssertTrue(completed)
        XCTAssertEqual(center.bots.first?.memory, "")
        XCTAssertEqual(center.messages(in: bot.directConversationID).last?.addedToMemory, false)
        XCTAssertEqual(center.messages(in: bot.directConversationID).last?.note, blocked)
    }
}

extension IssueBotMemoryTests {
    func testRecentIssueUsesCompletedHistoryAndChecksTheRowCrossingTheLimit() async throws {
        let limit = BotPrompt.historyLimit
        let system = BotSender(id: "system", name: "工作進度", kind: .system)
        let cases: [(String, [HistoryPart], Bool, Bool)] = [
            ("剛好上限", [.init(12_000, reply: 12_000)], true, false),
            ("超過一字", [.init(12_000, reply: limit - 11_999)], false, false),
            ("失敗不列入", [.init(limit + 1, state: .failed)], true, true),
            ("沒有回覆者就不算回覆", [.init(3, reply: limit + 1, hasResponder: false)], true, true),
            ("正文與系統步驟", [.init(17), .init(19, sender: system)], true, true),
            ("超長單據保留尾端", [], true, true),
        ]
        for (label, parts, shouldBlock, shouldSeeIssue) in cases {
            let fixture = try BotCenterFixture()
            let bot = try fixture.createBot()
            let tail = "單據尾端"
            let prefix = label == "超長單據保留尾端" ? String(repeating: "長", count: limit + 1) : ""
            var issue = fixture.message(bot, content: prefix + tail)
            issue.issueURLs = [url]
            let middle = parts.map { part in
                var message = fixture.message(bot, state: part.state,
                    content: String(repeating: "中", count: part.count), sender: part.sender)
                message.reply = part.reply.map { String(repeating: "答", count: $0) }
                if part.hasResponder { message.responder = BotSender(id: "helper", name: "助理", kind: .bot) }
                return message
            }
            try fixture.repository.save(.init(bots: [bot], conversations: [bot.directConversationID: [issue] + middle]))
            let center = fixture.makeCenter()
            try center.send("現在請答覆", to: bot.id)
            let runner = try await fixture.runner(0)
            XCTAssertEqual(try XCTUnwrap(runner.request).prompt.contains(tail), shouldSeeIssue, label)
            try runner.reply("回答", remember: instruction)
            try await verify(center, bot: bot, blocked: shouldBlock, label: label)
        }
    }

    private struct HistoryPart {
        let count: Int
        var reply: Int?
        var hasResponder = true
        var state = BotMessageState.completed
        var sender = BotSender.user

        init(_ count: Int, reply: Int? = nil, hasResponder: Bool = true, state: BotMessageState = .completed,
             sender: BotSender = .user) {
            self.count = count
            self.reply = reply
            self.hasResponder = hasResponder
            self.state = state
            self.sender = sender
        }
    }

    func testQueuedOrdinaryMessageSeesCompletedIssueAndOtherConversationCanRemember() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let center = fixture.center
        let direct = bot.directConversationID
        let other = BotConversationID()
        let text = "有單據\n\n" + url
        try center.send(text, to: bot.id, issueURLs: [url])
        let first = try await fixture.runner(0)
        XCTAssertTrue(try XCTUnwrap(first.request).prompt.contains(BotPrompt.quoted(text)))
        try center.send("先排隊的普通訊息", to: bot.id)
        try first.reply("第一輪", remember: "")
        let next = try await fixture.runner(1)
        XCTAssertNil(center.messages(in: direct).first?.note)
        XCTAssertTrue(try XCTUnwrap(next.request).prompt.contains(BotPrompt.quoted(text)))
        try next.reply("第二輪", remember: instruction)
        try await verify(center, bot: bot, blocked: true)
        try center.rewriteMemory(bot.id, memory: "手動加入的記憶")
        XCTAssertEqual(center.bots.first?.memory, "手動加入的記憶")
        try center.send("同一位 Bot 的另一段對話", to: bot.id, in: other)
        let separate = try await fixture.runner(2)
        XCTAssertFalse(try XCTUnwrap(separate.request).prompt.contains(BotPrompt.quoted(text)))
        try separate.reply("在另一段對話回答", remember: instruction)
        let completed = await botEventually { center.messages(in: other).last?.state == .completed }
        XCTAssertTrue(completed)
        XCTAssertEqual(center.bots.first?.memory, "手動加入的記憶\n" + instruction)
        XCTAssertNil(center.messages(in: other).last?.note)
    }

    func testRetryAfterRestartKeepsIssuesUntilAnOlderVersionWritesTheFile() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let text = "單據內容仍在訊息內 " + url
        let id = try fixture.center.send(text, to: bot.id, issueURLs: [url])
        try await fixture.runner(0).finish(.failed("假失敗"))
        let failed = await botEventually { fixture.center.messages(in: bot.directConversationID).last?.state == .failed }
        XCTAssertTrue(failed)
        let original = try Data(contentsOf: fixture.repository.fileURL)
        let reloaded = fixture.makeCenter()
        try reloaded.retry(id, in: bot.directConversationID)
        let blockedRunner = try await fixture.runner(1)
        XCTAssertTrue(try XCTUnwrap(blockedRunner.request).prompt.contains(BotPrompt.quoted(text)))
        try blockedRunner.reply("再試成功", remember: instruction)
        try await verify(reloaded, bot: bot, blocked: true)

        try fixture.repository.write(original)
        let old = BotV1.BotRepository(fileURL: fixture.repository.fileURL)
        guard case .loaded(let document) = old.load() else { return XCTFail("舊版無法載入") }
        try old.save(document)
        let downgraded = fixture.makeCenter()
        try downgraded.retry(id, in: bot.directConversationID)
        let downgradedRunner = try await fixture.runner(2)
        XCTAssertTrue(try XCTUnwrap(downgradedRunner.request).prompt.contains(BotPrompt.quoted(text)))
        try downgradedRunner.reply("再試成功", remember: instruction)
        try await verify(downgraded, bot: bot, blocked: false)
    }

    private func verify(_ center: BotCenter, bot: Bot, blocked shouldBlock: Bool, label: String = "") async throws {
        let done = await botEventually { center.messages(in: bot.directConversationID).last?.state == .completed }
        XCTAssertTrue(done, label)
        let last = try XCTUnwrap(center.messages(in: bot.directConversationID).last)
        XCTAssertEqual(last.note, shouldBlock ? blocked : nil, label)
        XCTAssertEqual(last.addedToMemory, !shouldBlock, label)
        XCTAssertEqual(center.bots.first?.memory, shouldBlock ? "" : instruction, label)
    }
}
