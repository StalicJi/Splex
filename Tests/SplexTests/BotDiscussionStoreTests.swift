import XCTest
@testable import Splex

@MainActor
final class BotDiscussionStoreTests: XCTestCase {
    func testFutureVersionStaysByteIdenticalAndCorruptDocumentsAreBackedUp() throws {
        for contents in ["{", #"{"schemaVersion":42,"discussions":"未來格式"}"#, "重複", "沒有主持人", "沒有成員"] {
            let f = try BotDiscussionFixture()
            let group = try f.create([f.bot("甲"), f.bot("乙")])
            let file = f.store.file.fileURL
            let bots = try Data(contentsOf: f.botStore.fileURL)
            switch contents {
            case "重複": try f.store.save(.init(discussions: [group, group]))
            case "沒有主持人", "沒有成員":
                let invalid = BotDiscussion(id: group.id, name: group.name, hostID: BotID(),
                                            members: contents == "沒有成員" ? [] : group.members)
                try f.store.save(.init(discussions: [invalid]))
            default: try Data(contents.utf8).write(to: file, options: .atomic)
            }
            let original = try Data(contentsOf: file)
            let reopened = f.makeDiscussion(center: f.oldCenter())
            XCTAssertTrue(reopened.groups.isEmpty)
            XCTAssertEqual(try Data(contentsOf: f.botStore.fileURL), bots)
            if contents.contains("42") {
                XCTAssertEqual(reopened.loadNotice, BotDiscussionStore.newerVersion)
                XCTAssertNotNil(reopened.creationProblem)
                XCTAssertThrowsError(try reopened.create(name: "不能存", members: group.members.map(\.botID), hostID: group.hostID))
                XCTAssertThrowsError(try f.store.save(.init()))
                XCTAssertEqual(try Data(contentsOf: file), original)
            } else {
                XCTAssertTrue(reopened.loadNotice?.contains("備份") == true)
                let backups = try FileManager.default.contentsOfDirectory(at: f.directory.url, includingPropertiesForKeys: nil)
                let backup = try XCTUnwrap(backups.first { $0.lastPathComponent.hasPrefix("bot-discussions.unreadable-") })
                XCTAssertEqual(try Data(contentsOf: backup), original)
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
        }
    }

    func testPendingHandoffAndBotSenderSurviveCollapseAndAreReplacedByANewRound() async throws {
        let f = try BotDiscussionFixture()
        var group = try f.create([f.bot("甲"), f.bot("乙")])
        let host = group.members[0], peer = group.members[1]
        let pending = BotDiscussion.Round.Pending(fromID: host.botID, fromName: host.name, toID: peer.botID, content: "下輪")
        let round = BotDiscussion.Round(id: UUID(), used: 12, limit: 12, pending: pending)
        group.round = round
        let message = BotMessage(id: BotMessageID(), botID: peer.botID, sender: .init(id: host.botID.description,
                                 name: host.name, kind: .bot), content: "先前的交接", time: Date(timeIntervalSince1970: 6000),
                                 state: .completed, reply: "對話內容")
        group.messages = [.init(roundID: round.id, message: message)]
        try f.store.save(.init(discussions: [group]))
        let discussion = f.makeDiscussion(center: f.oldCenter())
        XCTAssertEqual(discussion.state(group.id), .pending)
        XCTAssertNotNil(discussion.restriction(.retry(message.id), in: group.id))
        XCTAssertNotNil(discussion.restriction(.stop, in: group.id))
        XCTAssertNotNil(discussion.restriction(.saveAgain, in: group.id))
        XCTAssertNil(discussion.restriction(.delete, in: group.id))
        try discussion.perform(.toggle, in: group.id)
        XCTAssertEqual(f.disk.discussions[0].round, round)
        XCTAssertEqual(f.disk.discussions[0].messages, group.messages)
        XCTAssertTrue(f.disk.discussions[0].collapsed)
        try discussion.send("新訊息", in: group.id)
        XCTAssertNotEqual(f.disk.discussions[0].round?.id, round.id)
        XCTAssertEqual(f.disk.discussions[0].round?.limit, 6)
        XCTAssertEqual(f.disk.discussions[0].round?.used, 1)
        XCTAssertNil(f.disk.discussions[0].round?.pending)
        _ = try await f.request(0)
        try f.runners[0].handoff("新回答")
        try await f.wait { discussion.state(group.id) == .idle }
    }

    func testOldCenterChangesPauseMembersAndRestoreLocksWhenReverted() async throws {
        let f = try await BotWorkFixture()
        let original = try XCTUnwrap(f.center)
        let host = try f.makeBot("原主持人", agent: .claude)
        let second = try f.makeBot("原第二位", agent: .codex)
        let third = try f.makeBot("原第三位", agent: .codex)
        let fourth = try f.makeBot("原第四位", agent: .codex)
        let store = BotDiscussionStore(fileURL: f.directory.url.appendingPathComponent("bot-discussions.json"))
        let coordinator = BotDiscussionCoordinator(center: original, store: store, project: f.workspaces.project)
        let group = try coordinator.create(name: "隔離的討論", members: [host.id, second.id, third.id, fourth.id], hostID: host.id)
        XCTAssertThrowsError(try original.delete(host.id))
        var config = host.configuration
        config.agent = .codex
        XCTAssertThrowsError(try original.edit(host.id, configuration: config))
        let unavailable = await f.coordinator.ineligibility(of: second.id, as: .developer)
        XCTAssertTrue(unavailable?.contains("隔離的討論") == true)

        f.reload()
        try f.center.edit(host.id, configuration: config)
        let project = f.workspaces.saveCheckSettings(.init(), forRepository: f.directory.url.path)
        config = fourth.configuration
        config.projectID = project
        try f.center.edit(fourth.id, configuration: config)
        let other = try f.makeBot("額外負責人")
        let work = try await f.coordinator.createGroup(name: "舊版的工作小組", leadID: other.id, developerID: third.id)
        let outside = try f.makeBot("後來刪除的成員")
        let observer = try f.makeBot("旁觀者")
        let deletedGroup = try BotDiscussionCoordinator(center: f.center, store: store, project: f.workspaces.project)
            .create(name: "降版期間刪除", members: [outside.id, observer.id],
                    hostID: outside.id)
        f.reload()
        try f.center.delete(outside.id)
        let discussion = BotDiscussionCoordinator(center: f.center, store: store, project: f.workspaces.project)
        XCTAssertEqual(discussion.group(deletedGroup.id)?.name, "降版期間刪除")
        XCTAssertEqual(discussion.members(deletedGroup).first?.name, outside.name)
        XCTAssertTrue(discussion.members(deletedGroup).first?.problem?.contains("已刪除") == true)
        let rows = discussion.members(group)
        XCTAssertTrue(rows[0].problem?.contains("AI 已變更") == true)
        XCTAssertTrue(rows[2].problem?.contains(work.name) == true)
        XCTAssertTrue(rows[3].problem?.contains("專案已變更") == true)
        XCTAssertThrowsError(try discussion.recipient("唯讀", in: group.id))
        XCTAssertThrowsError(try f.center.delete(third.id))
        try f.center.edit(host.id, configuration: host.configuration)
        try f.center.edit(fourth.id, configuration: fourth.configuration)
        XCTAssertEqual(try discussion.recipient("主持人已恢復", in: group.id).id, host.id)
        try f.coordinator.deleteGroup(work.id)
        XCTAssertTrue(discussion.members(group).allSatisfy(\.isAvailable))
        XCTAssertThrowsError(try f.center.delete(third.id))
        XCTAssertFalse(try String(contentsOf: f.botStore.fileURL, encoding: .utf8).contains("隔離的討論"))
    }

    func testRetargetedSymlinkAndMissingFolderBlockSendAndRetryUntilRestored() async throws {
        let f = try BotDiscussionFixture()
        let a = f.directory.url.appendingPathComponent("甲路徑")
        let b = f.directory.url.appendingPathComponent("乙路徑")
        let link = f.directory.url.appendingPathComponent("連結")
        let moved = f.directory.url.appendingPathComponent("移走的目錄")
        let files = FileManager.default
        for folder in [a, b] { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
        try files.createSymbolicLink(at: link, withDestinationURL: a)
        let host = try f.bot("主持人", folder: link)
        let second = try f.bot("第二位")
        let group = try f.create([host, second, f.bot("第三位")])
        let id = try f.discussion.send("主持人先回答", in: group.id)
        _ = try await f.request(0)
        f.runners[0].finish(.failed("模擬失敗"))
        try await f.wait { f.discussion.state(group.id) == .retryable }
        try files.removeItem(at: link)
        try files.createSymbolicLink(at: link, withDestinationURL: b)
        func blocked() throws {
            XCTAssertEqual(try f.discussion.recipient("下一位接手", in: group.id).id, second.id)
            XCTAssertThrowsError(try f.discussion.send("@主持人 請回答", in: group.id))
            XCTAssertThrowsError(try f.discussion.perform(.retry(id), in: group.id)) {
                XCTAssertTrue($0.localizedDescription.contains("放回原處"))
                XCTAssertTrue($0.localizedDescription.contains("刪除小組重建"))
            }
            XCTAssertEqual(f.runners.count, 1)
        }
        try blocked()
        try files.removeItem(at: link)
        try files.createSymbolicLink(at: link, withDestinationURL: a)
        try files.moveItem(at: a, to: moved)
        try blocked()
        try files.moveItem(at: moved, to: a)
        try f.discussion.perform(.retry(id), in: group.id)
        _ = try await f.request(1)
        try f.runners[1].handoff("恢復")
        try await f.wait { f.discussion.state(group.id) == .idle }
    }
}
