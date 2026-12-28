import XCTest
@testable import Splex

@MainActor
final class BotRepositoryTests: XCTestCase {
    func testReloadRetainsHistoryAndInterruptsPendingRounds() async throws {
        let fixture = try BotCenterFixture()
        var first = try fixture.createBot()
        let second = try fixture.createBot("第二位")
        first.memory = "記憶"
        let saved = [fixture.message(first), fixture.message(first, state: .working), fixture.message(first, state: .queued)]
        let other = [fixture.message(second, state: .failed)]
        try fixture.repository.save(BotDocument(bots: [first, second],
            conversations: [first.directConversationID: saved, second.directConversationID: other]))
        let center = fixture.makeCenter()
        XCTAssertEqual(center.bots, [first, second])
        XCTAssertEqual(center.messages(in: first.directConversationID).map(\.id), saved.map(\.id))
        XCTAssertEqual(center.messages(in: first.directConversationID).map(\.state), [.completed, .interrupted, .interrupted])
        XCTAssertEqual(center.messages(in: second.directConversationID), other)
        XCTAssertTrue(fixture.runners.isEmpty)
        guard case .loaded(let document) = fixture.repository.load() else { return XCTFail("缺少復原存檔") }
        XCTAssertEqual(document.conversations[first.directConversationID]?.last?.state, .interrupted)
    }

    func testCorruptDocumentBacksUpAndReportsReason() async throws {
        let fixture = try BotCenterFixture()
        let raw = Data("{損毀".utf8)
        try raw.write(to: fixture.repository.fileURL)
        let center = fixture.makeCenter()
        XCTAssertTrue(center.bots.isEmpty)
        XCTAssertNotNil(center.persistenceError)
        let files = try FileManager.default.contentsOfDirectory(at: fixture.directory.url, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("bots.unreadable-") })
        XCTAssertEqual(try Data(contentsOf: backup), raw)
    }

    func testOneMalformedMessageDoesNotDiscardOtherMessagesOrBots() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let valid = fixture.message(bot, content: "保留")
        let original = BotDocument(bots: [bot], conversations: [bot.directConversationID: [valid, valid]])
        let encoded = try BotRepository.encode(original)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var conversations = try XCTUnwrap(json["conversations"] as? [String: [[String: Any]]])
        conversations[bot.directConversationID.description]?[1].removeValue(forKey: "content")
        json["conversations"] = conversations
        try fixture.repository.write(JSONSerialization.data(withJSONObject: json))
        let center = fixture.makeCenter()
        XCTAssertEqual(center.bots, [bot])
        XCTAssertEqual(center.messages(in: bot.directConversationID), [valid])
    }

    func testWriteFailureIsVisibleThroughCenterAndChangeNotification() async throws {
        let fixture = try BotCenterFixture()
        let parent = fixture.directory.url.appendingPathComponent("檔案")
        try Data().write(to: parent)
        let center = BotCenter(repository: .init(fileURL: parent.appendingPathComponent("bots.json")),
                               projectDirectory: { _ in nil })
        var notifications = 0
        center.onChange = { notifications += 1 }
        try center.create(fixture.configuration())
        XCTAssertNotNil(center.persistenceError)
        XCTAssertEqual(notifications, 1)
    }
}
