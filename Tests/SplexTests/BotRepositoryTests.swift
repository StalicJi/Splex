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

    func testMalformedBotFieldsKeepKnownIdentityConfigurationAndMemory() async throws {
        let fixture = try BotCenterFixture()
        var first = try fixture.createBot("甲")
        first.memory = "保留的記憶"
        let second = try fixture.createBot("乙")
        let encoded = try BotRepository.encode(BotDocument(bots: [first, second]))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var bots = try XCTUnwrap(json["bots"] as? [[String: Any]])
        var configuration = try XCTUnwrap(bots[0]["configuration"] as? [String: Any])
        configuration["agent"] = "未支援的 AI"
        bots[0]["configuration"] = configuration
        bots[1].removeValue(forKey: "memory")
        json["bots"] = bots
        try fixture.repository.write(JSONSerialization.data(withJSONObject: json))

        let center = fixture.makeCenter()
        XCTAssertEqual(center.bots.map(\.id), [first.id, second.id])
        let recovered = try XCTUnwrap(center.bots.first)
        XCTAssertEqual(recovered.name, first.name)
        XCTAssertEqual(recovered.responsibility, first.responsibility)
        XCTAssertEqual(recovered.projectID, first.projectID)
        XCTAssertEqual(recovered.memory, first.memory)
        XCTAssertEqual(recovered.agent, .claude)
        XCTAssertEqual(center.bots.last?.memory, "")
    }

    func testDiscardedRowsBackUpOriginalBeforeSaveAndExposeRecoveryNotice() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let encoded = try BotRepository.encode(BotDocument(bots: [bot]))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var bots = try XCTUnwrap(json["bots"] as? [[String: Any]])
        bots.append(["memory": "無法對應至識別碼的記憶"])
        json["bots"] = bots
        let raw = try JSONSerialization.data(withJSONObject: json)
        try fixture.repository.write(raw)

        let center = fixture.makeCenter()
        XCTAssertEqual(center.bots, [bot])
        XCTAssertNotNil(center.persistenceError)
        try center.create(fixture.configuration("之後新增"))
        let files = try FileManager.default.contentsOfDirectory(at: fixture.directory.url, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("bots.partial-") })
        XCTAssertEqual(try Data(contentsOf: backup), raw)
        XCTAssertTrue(center.persistenceError?.contains(backup.lastPathComponent) == true)
        XCTAssertNotEqual(try Data(contentsOf: fixture.repository.fileURL), raw)
    }

    func testFailedRecoveryBackupProtectsOriginalFromLaterWrites() async throws {
        let fixture = try BotCenterFixture()
        let raw = Data(#"{"schemaVersion":1,"bots":[{"memory":"缺少識別碼"}],"conversations":{}}"#.utf8)
        try fixture.repository.write(raw)
        let folder = fixture.directory.url.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }

        let center = fixture.makeCenter()
        try center.create(fixture.configuration())
        XCTAssertTrue(center.persistenceError?.contains("備份失敗") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        try center.create(fixture.configuration("第二位"))
        XCTAssertEqual(try Data(contentsOf: fixture.repository.fileURL), raw)
    }

    func testMalformedConversationPreservesOtherConversationsAndBacksUpOriginal() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let valid = fixture.message(bot)
        let document = BotDocument(bots: [bot], conversations: [bot.directConversationID: [valid]])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: BotRepository.encode(document)) as? [String: Any])
        var conversations = try XCTUnwrap(json["conversations"] as? [String: Any])
        conversations[BotConversationID().description] = ["invalid": "shape"]
        conversations["invalid-id"] = []
        json["conversations"] = conversations
        let raw = try JSONSerialization.data(withJSONObject: json)
        try fixture.repository.write(raw)

        let center = fixture.makeCenter()
        XCTAssertEqual(center.bots, [bot])
        XCTAssertEqual(center.messages(in: bot.directConversationID), [valid])
        XCTAssertTrue(center.persistenceError?.contains("2 筆") == true)
        try center.create(fixture.configuration("第二位"))
        try assertPartialBackup(raw, for: center, in: fixture)
    }

    func testRecoveredAgentAndMemoryTypesEachRequestPartialBackup() async throws {
        for invalidField in ["agent", "memory"] {
            let fixture = try BotCenterFixture()
            let bot = try fixture.createBot()
            let original = try BotRepository.encode(BotDocument(bots: [bot]))
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            var bots = try XCTUnwrap(json["bots"] as? [[String: Any]])
            if invalidField == "agent" {
                var configuration = try XCTUnwrap(bots[0]["configuration"] as? [String: Any])
                configuration["agent"] = "未知"
                bots[0]["configuration"] = configuration
            } else {
                bots[0]["memory"] = ["無法轉成文字"]
            }
            json["bots"] = bots
            let raw = try JSONSerialization.data(withJSONObject: json)
            try fixture.repository.write(raw)

            let center = fixture.makeCenter()
            XCTAssertEqual(center.bots.first?.id, bot.id)
            XCTAssertTrue(center.persistenceError?.contains("1 筆") == true, invalidField)
            try center.create(fixture.configuration("第二位"))
            try assertPartialBackup(raw, for: center, in: fixture)
        }
    }

    private func assertPartialBackup(_ raw: Data, for center: BotCenter, in fixture: BotCenterFixture) throws {
        let files = try FileManager.default.contentsOfDirectory(at: fixture.directory.url, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("bots.partial-") })
        XCTAssertEqual(try Data(contentsOf: backup), raw)
        XCTAssertTrue(center.persistenceError?.contains(backup.lastPathComponent) == true)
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
