import XCTest
@testable import Splex

@MainActor
final class BotRepositoryTests: XCTestCase {
    func testAutomaticAvatarsAreSavedInOrderAndReuseAFreeStyle() async throws {
        let fixture = try BotCenterFixture()
        for index in 0..<9 { _ = try fixture.createBot("助理 \(index)") }

        func savedAvatars() throws -> [String] {
            let raw = try Data(contentsOf: fixture.repository.fileURL)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            XCTAssertEqual(json["schemaVersion"] as? Int, 1)
            let bots = try XCTUnwrap(json["bots"] as? [[String: Any]])
            return bots.compactMap { ($0["configuration"] as? [String: Any])?["avatar"] as? String }
        }
        let order = ["square", "visor", "antennae", "headphones", "cyclops", "rover", "screen", "tiltedAntenna"]
        XCTAssertEqual(try savedAvatars(), order + ["square"])
        try fixture.center.delete(fixture.center.bots[5].id)
        _ = try fixture.createBot("新助理")
        XCTAssertEqual(try savedAvatars(), order.filter { $0 != "rover" } + ["square", "rover"])
    }

    func testLegacyAvatarsStayStableAndRepairGroupCollisionInMemory() async throws {
        let f = try BotCenterFixture()
        let lead = try legacyBot("負責人", id: "01020304-0506-4708-890A-0B0C0D0E0F18", in: f)
        let peer = try legacyBot("開發者", id: "00000000-0000-4000-8000-000000000008", in: f)
        let group = BotGroup(id: BotGroupID(), name: "原有小組", leadID: lead.id, developerID: peer.id, projectID: f.projectID)
        try f.repository.save(BotDocument(bots: [lead, peer], groups: [group]))
        let raw = try Data(contentsOf: f.repository.fileURL)
        for _ in 0..<3 {
            let center = f.makeCenter()
            XCTAssertEqual(center.bots.map(\.avatar), [.square, .visor])
            XCTAssertNil(center.bots[0].configuration.avatar)
            XCTAssertEqual(center.bots[1].configuration.avatar, .visor)
            XCTAssertEqual(try Data(contentsOf: f.repository.fileURL), raw)
        }
        try f.center.removeGroup(group)
        XCTAssertEqual(f.makeCenter().bots.map(\.avatar), [.square, .visor])
        var configuration = f.configuration("新搭檔")
        configuration.avatar = .visor
        let newcomer = try f.center.create(configuration)
        try f.center.insertGroup(.init(id: BotGroupID(), name: "重組", leadID: peer.id, developerID: newcomer.id,
                                      projectID: f.projectID))
        XCTAssertEqual(f.makeCenter().bots.map(\.avatar), [.square, .visor, .antennae])
    }

    func testAvatarFieldRoundTripsThroughFrozenV1Document() async throws {
        let f = try BotCenterFixture()
        let lead = try legacyBot("負責人", id: "00000000-0000-4000-8000-000000000004", in: f)
        let developer = try legacyBot("開發者", id: "00000000-0000-4000-8000-000000000003", in: f)
        let group = BotGroup(id: BotGroupID(), name: "原有小組", leadID: lead.id, developerID: developer.id,
                             projectID: f.projectID)
        let work = BotWork(id: BotWorkID(), groupID: group.id, brief: BotWorkTestSupport.brief,
                           createdAt: Date(timeIntervalSince1970: 200))
        let baseline = BotDocument(bots: [lead, developer],
                                   conversations: [group.conversationID: [f.message(lead)]], groups: [group], works: [work])
        try f.repository.save(baseline)
        var configuration = lead.configuration
        configuration.avatar = .testing
        try f.center.edit(lead.id, configuration: configuration)
        f.center.toggleGroup(group.id)
        let raw = try Data(contentsOf: f.repository.fileURL)
        XCTAssertTrue(String(decoding: raw, as: UTF8.self).contains(#""avatar" : "testing""#))
        XCTAssertTrue(String(decoding: raw, as: UTF8.self).contains(#""schemaVersion" : 1"#))
        XCTAssertEqual(try BotRepository.decode(raw).collapsedGroupIDs, [group.id])
        let json = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
        XCTAssertEqual(json?["collapsedGroupIDs"] as? [String], [group.id.description])
        let old = BotV1.BotRepository(fileURL: f.repository.fileURL)
        guard case .loaded(let oldDocument) = old.load() else { return XCTFail("舊版無法讀取") }
        XCTAssertEqual(oldDocument.partialRows, 0)
        try old.save(oldDocument)
        let rewritten = try Data(contentsOf: f.repository.fileURL)
        XCTAssertFalse(String(decoding: rewritten, as: UTF8.self).contains(#""avatar""#))
        XCTAssertFalse(String(decoding: rewritten, as: UTF8.self).contains(#""collapsedGroupIDs""#))
        XCTAssertEqual(try BotRepository.decode(rewritten), baseline)
        XCTAssertEqual(f.makeCenter().bots.map(\.avatar), [.cyclops, .headphones])
        XCTAssertFalse(f.makeCenter().isGroupCollapsed(group.id))
    }

    func testUnrecognizedAvatarsDoNotRequestRecovery() async throws {
        for invalid: Any in ["未來的圖樣", 93, NSNull()] {
            let f = try BotCenterFixture()
            let bot = try legacyBot("舊助理", id: "00000000-0000-4000-8000-000000000006", in: f)
            let message = f.message(bot)
            let raw = try BotRepository.encode(.init(bots: [bot], conversations: [bot.directConversationID: [message]]))
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            var bots = try XCTUnwrap(json["bots"] as? [[String: Any]])
            var config = try XCTUnwrap(bots[0]["configuration"] as? [String: Any])
            config["avatar"] = invalid
            bots[0]["configuration"] = config
            json["bots"] = bots
            try f.repository.write(JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(f.center.bots.first?.avatar, .screen)
            XCTAssertNil(f.center.bots.first?.configuration.avatar)
            XCTAssertNil(f.center.persistenceError)
            _ = try f.createBot("第二位")
            let reloaded = f.makeCenter()
            XCTAssertNil(reloaded.persistenceError)
            XCTAssertEqual(reloaded.bots.first, bot)
            XCTAssertEqual(reloaded.messages(in: bot.directConversationID), [message])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.directory.url.path), ["bots.json"])
        }
    }

    func testCollapsedGroupIDsIgnoreMalformedValuesWithoutRecovery() throws {
        let f = try BotCenterFixture()
        let lead = try f.createBot("負責人")
        let developer = try f.createBot("開發者")
        let group = BotGroup(id: .init(), name: "小組", leadID: lead.id, developerID: developer.id, projectID: f.projectID)
        let message = f.message(lead)
        let work = BotWork(id: .init(), groupID: group.id, brief: BotWorkTestSupport.brief,
                           createdAt: Date(timeIntervalSince1970: 200))
        let baseline = BotDocument(bots: [lead, developer], conversations: [group.conversationID: [message]],
                                   groups: [group], works: [work])
        let raw = try BotRepository.encode(baseline)
        let valid: [Any] = [group.id.description, 123, BotGroupID().description]
        let variants: [(Any?, [String]?)] = [(nil, nil), ("型別錯誤", nil), ([BotGroupID().description], nil),
                                             (valid, [group.id.description])]
        for (value, expected) in variants {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            json["collapsedGroupIDs"] = value
            try f.repository.write(JSONSerialization.data(withJSONObject: json))
            let center = f.makeCenter()
            func assertReload(_ center: BotCenter) {
                XCTAssertEqual(center.bots, baseline.bots)
                XCTAssertEqual(center.groups, baseline.groups)
                XCTAssertEqual(center.works, baseline.works)
                XCTAssertEqual(center.messages(in: group.conversationID), [message])
                XCTAssertNil(center.persistenceError)
                XCTAssertTrue(center.loadedWithoutRecovery)
            }
            assertReload(center)
            try center.rewriteMemory(lead.id, memory: lead.memory)
            assertReload(f.makeCenter())
            let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: f.repository.fileURL)) as? [String: Any]
            XCTAssertEqual(saved?["collapsedGroupIDs"] as? [String], expected)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.directory.url.path), ["bots.json"])
        }
    }

    private func legacyBot(_ name: String, id: String, in fixture: BotCenterFixture) throws -> Bot {
        Bot(id: BotID(try XCTUnwrap(UUID(uuidString: id))), configuration: fixture.configuration(name), memory: "原有記憶")
    }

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

extension BotRepositoryTests {
    func testDevelopmentTimestampIsOptionalAcrossFrozenV1RoundTrip() throws {
        let f = try BotCenterFixture()
        var lead = try legacyBot("負責人", id: "00000000-0000-4000-8000-000000000004", in: f)
        let developer = try legacyBot("開發者", id: "00000000-0000-4000-8000-000000000003", in: f)
        let solo = try legacyBot("單獨 Bot", id: "00000000-0000-4000-8000-000000000002", in: f)
        let group = BotGroup(id: .init(), name: "模擬小組", leadID: lead.id, developerID: developer.id, projectID: f.projectID)
        let message = f.message(lead)
        let date = Date(timeIntervalSince1970: 200)
        let round = BotWorkRound(startedAt: date, developerReply: "已開發", developedAt: date)
        let work = BotWork(id: .init(), groupID: group.id, brief: BotWorkTestSupport.brief,
                           createdAt: date, state: .awaitingDecision, rounds: [round])
        lead.configuration.avatar = .testing
        let order: [BotSelection] = [.bot(solo.id), .group(group.id)]
        let original = BotDocument(bots: [lead, developer, solo], conversations: [group.conversationID: [message]],
                                   groups: [group], works: [work], collapsedGroupIDs: [group.id], sidebarOrder: order.map(\.uuid))
        let raw = try BotRepository.encode(original)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        var works = try XCTUnwrap(json["works"] as? [[String: Any]])
        var rounds = try XCTUnwrap(works[0]["rounds"] as? [[String: Any]])
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        XCTAssertEqual(rounds[0]["developedAt"] as? String, "1970-01-01T00:03:20Z")
        XCTAssertEqual(json["collapsedGroupIDs"] as? [String], [group.id.description])
        XCTAssertEqual(json["sidebarOrder"] as? [String], order.map { $0.uuid.uuidString })
        XCTAssertTrue(String(decoding: raw, as: UTF8.self).contains(#""avatar" : "testing""#))
        var expectedWork = work
        expectedWork.rounds[0].developedAt = nil
        for invalid: Any in [200, ["值": 200], "無效日期"] {
            var malformed = json
            rounds[0]["developedAt"] = invalid
            works[0]["rounds"] = rounds
            malformed["works"] = works
            try f.repository.write(JSONSerialization.data(withJSONObject: malformed))
            let center = f.makeCenter()
            try center.rewriteMemory(lead.id, memory: lead.memory)
            for loaded in [center, f.makeCenter()] {
                XCTAssertTrue(loaded.loadedWithoutRecovery)
                XCTAssertNil(loaded.persistenceError)
                XCTAssertEqual(loaded.bots, original.bots)
                XCTAssertEqual(loaded.works, [expectedWork])
                XCTAssertEqual(loaded.messages(in: group.conversationID), [message])
                XCTAssertTrue(loaded.isGroupCollapsed(group.id))
                XCTAssertEqual(loaded.sidebarSelections, order)
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.directory.url.path), ["bots.json"])
        }
        try f.repository.write(raw)
        let frozen = BotV1.BotRepository(fileURL: f.repository.fileURL)
        guard case .loaded(let stored) = frozen.load() else { return XCTFail("舊版讀取失敗") }
        XCTAssertEqual(stored.partialRows, 0)
        try frozen.save(stored)
        let rewritten = try Data(contentsOf: f.repository.fileURL)
        for field in ["avatar", "collapsedGroupIDs", "sidebarOrder", "developedAt"] {
            XCTAssertFalse(String(decoding: rewritten, as: UTF8.self).contains("\"\(field)\""))
        }
        var baseline = original
        baseline.bots[0].configuration.avatar = nil
        baseline.works = [expectedWork]
        baseline.collapsedGroupIDs = nil
        baseline.sidebarOrder = nil
        XCTAssertEqual(try BotRepository.decode(rewritten), baseline)
    }
}

extension BotRepositoryTests {
    func testIssueURLsDecodeLossilyAndDisappearAfterFrozenV1RoundTrip() throws {
        let f = try BotCenterFixture()
        let lead = try f.createBot("負責人")
        let developer = try f.createBot("開發者")
        let group = BotGroup(id: .init(), name: "小組", leadID: lead.id, developerID: developer.id, projectID: f.projectID)
        let attached = "https://github.com/octo/demo/issues/12"
        var issue = f.message(lead, content: "單據資料")
        issue.issueURLs = [attached]
        let plain = f.message(developer, content: "一般訊息")
        let document = BotDocument(bots: [lead, developer], conversations: [group.conversationID: [issue, plain]], groups: [group])
        let baseline = try BotRepository.encode(document)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: baseline) as? [String: Any])
        let key = group.conversationID.description
        var conversations = try XCTUnwrap(root["conversations"] as? [String: [[String: Any]]])
        XCTAssertEqual(root["schemaVersion"] as? Int, 1)
        XCTAssertEqual(conversations[key]?[0]["issueURLs"] as? [String], [attached])
        XCTAssertNil(conversations[key]?[1]["issueURLs"])
        let mixed: [Any] = [attached, 7, "", "javascript:x", "https:missing-host"]
        let variants: [(Any, [String]?)] = [(attached, nil), (7, nil), (NSNull(), nil), (mixed, [attached])]
        for (value, expected) in variants {
            var malformed = root
            conversations[key]?[0]["issueURLs"] = value
            malformed["conversations"] = conversations
            try f.repository.write(JSONSerialization.data(withJSONObject: malformed))
            let center = f.makeCenter()
            XCTAssertTrue(center.loadedWithoutRecovery)
            XCTAssertNil(center.persistenceError)
            var expectedIssue = issue
            expectedIssue.issueURLs = expected
            XCTAssertEqual(center.messages(in: group.conversationID), [expectedIssue, plain])
            try center.rewriteMemory(lead.id, memory: lead.memory)
            XCTAssertEqual(f.makeCenter().messages(in: group.conversationID), [expectedIssue, plain])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.directory.url.path), ["bots.json"])
        }
        try f.repository.write(baseline)
        let old = BotV1.BotRepository(fileURL: f.repository.fileURL)
        guard case .loaded(let frozen) = old.load() else { return XCTFail("舊版無法讀取") }
        XCTAssertEqual(frozen.partialRows, 0)
        XCTAssertEqual(frozen.conversations[group.conversationID]?.count, 2)
        try old.save(frozen)
        let rewritten = try Data(contentsOf: f.repository.fileURL)
        XCTAssertFalse(String(decoding: rewritten, as: UTF8.self).contains(#""issueURLs""#))
        var expected = document
        for index in expected.bots.indices { expected.bots[index].configuration.avatar = nil }
        issue.issueURLs = nil
        expected.conversations[group.conversationID] = [issue, plain]
        XCTAssertEqual(try BotRepository.decode(rewritten), expected)
    }
}
