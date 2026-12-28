import XCTest
@testable import Splex

@MainActor
final class BotCenterTests: XCTestCase {
    func testMemoryLimitIsAvailableToChatUI() async {
        XCTAssertEqual(BotCenter.memoryLimit, 8_000)
    }

    func testSimulatedDirectChatDefaultsToTenMinutesAndAllowsExplicitTimeout() async throws {
        let fixture = try BotCenterFixture()
        let center = fixture.center
        let bot = try fixture.createBot()
        try center.send("預設", to: bot.id)
        let first = try await fixture.runner(0)
        XCTAssertEqual(first.request?.timeout, .seconds(600))
        try center.send("自訂", to: bot.id, options: .init(timeout: .seconds(42)))
        first.finish(.stopped)
        let second = try await fixture.runner(1)
        XCTAssertEqual(second.request?.timeout, .seconds(42))
        second.finish(.stopped)
    }

    func testSimulatedStopIgnoresLateReplyAndRetainsSlotUntilCleanup() async throws {
        let fixture = try BotCenterFixture()
        let center = fixture.center
        let bot = try fixture.createBot()
        let conversation = bot.directConversationID
        let first = try center.send("第一則", to: bot.id)
        let runner = try await fixture.runner(0)
        XCTAssertTrue(center.status(in: conversation).isWorking)
        XCTAssertNotNil(center.status(in: conversation).startedAt)
        let queued = try center.send("排隊", to: bot.id)
        XCTAssertThrowsError(try center.send("第三則", to: bot.id)) { XCTAssertEqual($0 as? BotActionError, .queueFull) }

        center.stop(conversation)
        XCTAssertEqual(runner.stops, [false])
        XCTAssertEqual(center.messages(in: conversation).filter { $0.id == first || $0.id == queued }.map(\.state),
                       [.stopped, .stopped])
        let next = try center.send("停止後新訊息", to: bot.id)
        XCTAssertTrue(center.status(in: conversation).hasQueuedMessage)
        XCTAssertEqual(fixture.runners.count, 1)
        try runner.reply("太晚了", remember: "這筆不能記")
        let nextRunner = try await fixture.runner(1)
        XCTAssertEqual(center.bots.first?.memory, "")
        XCTAssertEqual(center.messages(in: conversation).first?.state, .stopped)
        XCTAssertEqual(center.messages(in: conversation).last?.id, next)
        XCTAssertEqual(center.messages(in: conversation).last?.state, .working)
        try nextRunner.reply("完成")
        let completed = await botEventually { center.messages(in: conversation).last?.state == .completed }
        XCTAssertTrue(completed)
    }

    func testIdleTerminationKeepsChangesSavedByAnotherCenter() async throws {
        let fixture = try BotCenterFixture()
        _ = try fixture.createBot("原本的 Bot")
        let idle = fixture.makeCenter()
        let latest = try fixture.createBot("另一個實例新增")
        idle.prepareForTermination()
        XCTAssertEqual(fixture.makeCenter().bots.last?.id, latest.id)

        let empty = try BotCenterFixture()
        empty.center.prepareForTermination()
        XCTAssertFalse(FileManager.default.fileExists(atPath: empty.repository.fileURL.path))
    }

    func testSimulatedTerminationUsesOneDeadlineForTwoUnfinishedTurnsAndSaves() async throws {
        let fixture = try BotCenterFixture()
        let cleanups = [DispatchGroup(), DispatchGroup()]
        cleanups.forEach { $0.enter() }
        let runners = cleanups.map { BotFakeRunner(terminationCleanup: $0) }
        var unused = runners
        let center = BotCenter(repository: fixture.repository, projectDirectory: { _ in fixture.directory.url },
                               makeRunner: { unused.removeFirst() })
        let bot = try center.create(fixture.configuration())
        let first = BotConversationID()
        let second = BotConversationID()
        try center.send("第一個執行中", to: bot.id, in: first)
        try center.send("第一個等待中", to: bot.id, in: first)
        try center.send("第二個執行中", to: bot.id, in: second)
        let started = await botEventually { runners.allSatisfy { $0.request != nil } }
        XCTAssertTrue(started)
        defer { runners.forEach { $0.finish(.stopped) } }

        // 兩個回合都晚於共同期限才收完，避免錯誤的無限等待卡住測試。
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(4)) { cleanups.forEach { $0.leave() } }
        let start = ContinuousClock.now
        center.prepareForTermination()
        let elapsed = start.duration(to: .now)
        XCTAssertGreaterThan(elapsed, .milliseconds(1_800))
        XCTAssertLessThan(elapsed, .milliseconds(2_600))
        XCTAssertTrue(cleanups.allSatisfy { $0.wait(timeout: .now()) == .timedOut })
        XCTAssertEqual(runners.map(\.stops), [[true], [true]])
        guard case .loaded(let document) = fixture.repository.load() else { return XCTFail("缺少存檔") }
        XCTAssertEqual(document.conversations[first]?.map(\.state), [.stopped, .stopped])
        XCTAssertEqual(document.conversations[second]?.map(\.state), [.stopped])
    }

    func testSimulatedTimeoutWinsAndTerminationStopsQueuedAndPersists() async throws {
        let fixture = try BotCenterFixture()
        let center = fixture.center
        let bot = try fixture.createBot()
        let conversation = bot.directConversationID
        try center.send("逾時", to: bot.id)
        let first = try await fixture.runner(0)
        first.timeOut()
        let timedOut = await botEventually { center.messages(in: conversation).first?.state == .failed }
        XCTAssertTrue(timedOut)
        center.stop(conversation)
        XCTAssertEqual(center.messages(in: conversation).first?.state, .failed)
        try center.send("接續", to: bot.id)
        try first.reply("遲到的回覆", remember: "不能記")
        let second = try await fixture.runner(1)
        try center.send("等待", to: bot.id)
        center.prepareForTermination()
        XCTAssertEqual(second.stops, [true])
        second.finish(.stopped)
        guard case .loaded(let snapshot) = fixture.repository.load() else { return XCTFail("缺少存檔") }
        XCTAssertEqual(snapshot.conversations[conversation]?.map(\.state), [.failed, .stopped, .stopped])
        XCTAssertEqual(snapshot.bots.first?.memory, "")
        XCTAssertEqual(fixture.runners.count, 2)
        XCTAssertThrowsError(try center.send("結束後", to: bot.id))
    }

    func testSimulatedRememberOnlyDirectUserAndReportsMemoryLimit() async throws {
        let fixture = try BotCenterFixture()
        let center = fixture.center
        let bot = try fixture.createBot()
        let conversation = bot.directConversationID
        try center.rewriteMemory(bot.id, memory: "原本")
        try center.send("請記住", to: bot.id)
        try await fixture.runner(0).reply("好", remember: "新資料")
        let remembered = await botEventually { center.bots.first?.memory == "原本\n新資料" }
        XCTAssertTrue(remembered)
        XCTAssertEqual(center.messages(in: conversation).last?.addedToMemory, true)

        try center.send("其他 Bot", to: bot.id, from: .init(id: "fixture-bot", name: "同事", kind: .bot))
        try await fixture.runner(1).reply("好", remember: "略過")
        let completed = await botEventually { center.messages(in: conversation).last?.state == .completed }
        XCTAssertTrue(completed)
        XCTAssertEqual(center.bots.first?.memory, "原本\n新資料")
        XCTAssertEqual(center.messages(in: conversation).last?.addedToMemory, false)

        let full = String(repeating: "字", count: 8_000)
        try center.rewriteMemory(bot.id, memory: full)
        try center.send("請記住更多", to: bot.id)
        let runner = try await fixture.runner(2)
        XCTAssertTrue(runner.request?.prompt.contains(full) == true)
        try runner.reply("好", remember: "放不下")
        let notice = await botEventually { center.messages(in: conversation).last?.note?.contains("8,000") == true }
        XCTAssertTrue(notice)
        XCTAssertEqual(center.bots.first?.memory, full)
        XCTAssertThrowsError(try center.rewriteMemory(bot.id, memory: full + "字"))
        XCTAssertThrowsError(try center.send(String(repeating: "字", count: 20_001), to: bot.id)) {
            XCTAssertEqual($0 as? BotActionError, .longMessage)
        }
        XCTAssertThrowsError(try center.send(" \n", to: bot.id))
        XCTAssertEqual(fixture.runners.count, 3)
    }

    func testSimulatedEditsDeleteRetryAndSeparateConversations() async throws {
        let fixture = try BotCenterFixture()
        let center = fixture.center
        let bot = try fixture.createBot("Quinn")
        for name in ["quinn", " ", "有@符號", "有\n換行", String(repeating: "字", count: 21)] {
            XCTAssertThrowsError(try fixture.createBot(name))
        }
        center.editRestriction = { _ in "工作中" }
        XCTAssertThrowsError(try center.edit(bot.id, configuration: fixture.configuration("新名字")))
        XCTAssertThrowsError(try center.rewriteMemory(bot.id, memory: "變更"))
        center.editRestriction = nil
        XCTAssertEqual(try center.edit(bot.id, configuration: fixture.configuration("新名字")).name, "新名字")

        let direct = bot.directConversationID
        let other = BotConversationID()
        let missing = URL(fileURLWithPath: "absent", relativeTo: fixture.directory.url.appendingPathComponent("missing", isDirectory: true))
        let failed = try center.send("缺目錄", to: bot.id, options: .init(directory: missing))
        XCTAssertEqual(center.messages(in: direct).last?.state, .failed)
        XCTAssertTrue(fixture.runners.isEmpty)
        var orphan = fixture.configuration("沒有專案的 Bot")
        orphan.projectID = ProjectID()
        let orphanBot = try center.create(orphan)
        try center.send("缺專案", to: orphanBot.id)
        XCTAssertEqual(center.messages(in: orphanBot.directConversationID).last?.state, .failed)
        XCTAssertTrue(fixture.runners.isEmpty)
        try center.retry(failed, in: direct)
        try center.send("另一個對話", to: bot.id, in: other,
                        options: .init(directory: fixture.directory.url, permission: .workspaceWrite, prompt: "自訂"))
        let first = try await fixture.runner(0)
        let second = try await fixture.runner(1)
        XCTAssertEqual(center.messages(in: direct).last?.content, "缺目錄")
        XCTAssertEqual(second.request?.prompt, "自訂")
        XCTAssertEqual(second.request?.permission, .workspaceWrite)
        center.deleteRestriction = { _ in "仍被引用" }
        XCTAssertThrowsError(try center.delete(bot.id))
        center.deleteRestriction = nil
        try center.delete(bot.id)
        XCTAssertEqual(first.stops, [false])
        XCTAssertEqual(second.stops, [false])
        first.finish(.stopped)
        second.finish(.stopped)
        XCTAssertTrue(center.messages(in: direct).isEmpty)
        XCTAssertTrue(center.messages(in: other).isEmpty)
        XCTAssertFalse(center.bots.contains { $0.id == bot.id })
    }

    func testSimulatedSharedConversationQueuesAcrossBotsAndPreservesCustomReply() async throws {
        let fixture = try BotCenterFixture()
        let center = fixture.center
        let first = try fixture.createBot("第一位")
        let second = try fixture.createBot("第二位")
        let conversation = BotConversationID()
        let schema = BotTurnSchema(json: #"{"type":"integer"}"#, reply: Int.self)
        try center.send("請回一般文字", to: first.id, in: conversation)
        try center.send("請回數字", to: second.id, in: conversation,
                        options: .init(schema: schema, prompt: "數字提示"))
        let firstRunner = try await fixture.runner(0)
        XCTAssertEqual(fixture.runners.count, 1)
        try firstRunner.reply("第一個答案")
        let secondRunner = try await fixture.runner(1)
        XCTAssertEqual(secondRunner.request?.schema.json, schema.json)
        XCTAssertEqual(secondRunner.request?.prompt, "數字提示")
        secondRunner.finish(.completed(Data("7".utf8)))
        let completed = await botEventually { center.messages(in: conversation).last?.state == .completed }
        XCTAssertTrue(completed)
        try center.delete(first.id)
        XCTAssertEqual(center.messages(in: conversation).count, 1)
        let retained = try XCTUnwrap(center.messages(in: conversation).first)
        XCTAssertEqual(retained.reply, "7")
        XCTAssertEqual(retained.responder?.name, second.name)
    }

}
