import XCTest
@testable import Splex

@MainActor
final class BotGroupTests: XCTestCase {
    func testMembershipEligibilityAndEditing() async throws {
        let f = try await BotWorkFixture()
        let lead = try XCTUnwrap(f.coordinator.members(of: f.group).lead)
        let developer = try XCTUnwrap(f.coordinator.members(of: f.group).developer)
        let assigned = await f.coordinator.ineligibility(of: lead.id, as: .lead)
        XCTAssertNotNil(assigned)
        XCTAssertThrowsError(try f.center.delete(developer.id))
        var configuration = developer.configuration
        configuration.agent = .claude
        XCTAssertThrowsError(try f.center.edit(developer.id, configuration: configuration))
        configuration = developer.configuration
        configuration.projectID = ProjectID()
        XCTAssertThrowsError(try f.center.edit(developer.id, configuration: configuration))
        configuration = developer.configuration
        configuration.name = "更名後"
        XCTAssertNoThrow(try f.center.edit(developer.id, configuration: configuration))
        XCTAssertNoThrow(try f.center.rewriteMemory(developer.id, memory: "新記憶"))

        let outsider = try f.makeBot("候選人", agent: .claude)
        let wrongAgent = await f.coordinator.ineligibility(of: outsider.id, as: .developer)
        let sameBot = await f.coordinator.ineligibility(of: outsider.id, as: .lead, with: outsider.id)
        XCTAssertEqual(wrongAgent, "開發者必須是 Codex。")
        XCTAssertEqual(sameBot, "請選擇兩個不同的 Bot。")
        let nongitProject = f.workspaces.saveCheckSettings(.init(), forRepository: f.directory.url.path)
        let nongit = try f.makeBot("其他專案", project: nongitProject)
        let wrongProject = await f.coordinator.ineligibility(of: outsider.id, as: .lead, with: nongit.id)
        let invalidRepository = await f.coordinator.ineligibility(of: nongit.id, as: .developer)
        XCTAssertNotNil(wrongProject)
        XCTAssertNotNil(invalidRepository)
        try f.coordinator.deleteGroup(f.group.id)
        XCTAssertNoThrow(try f.center.delete(developer.id))
    }

    func testGroupingIdenticalAvatarsKeepsLeadAndRejectsLaterConflict() async throws {
        let f = try await BotWorkFixture()
        let configuration = BotConfiguration(name: "新負責人", responsibility: "", agent: .codex,
                                             projectID: f.projectID, avatar: .review)
        let lead = try f.center.create(configuration)
        var peerConfig = configuration
        peerConfig.name = "新開發者"
        let peer = try f.center.create(peerConfig)
        let group = try await f.coordinator.createGroup(name: "同頭像小組", leadID: lead.id, developerID: peer.id)
        XCTAssertEqual(f.coordinator.members(of: group).lead?.avatar, .review)
        XCTAssertEqual(f.coordinator.members(of: group).developer?.configuration.avatar, .antennae)
        XCTAssertThrowsError(try f.center.edit(peer.id, configuration: peerConfig)) {
            XCTAssertTrue($0.localizedDescription.contains("新負責人正在使用"))
        }
        peerConfig.avatar = nil
        XCTAssertEqual(try f.center.edit(peer.id, configuration: peerConfig).configuration.avatar, .antennae)
        f.reload()
        XCTAssertEqual(f.coordinator.members(of: group).developer?.configuration.avatar, .antennae)
    }

    func testSquareCollisionSkipsOccupiedVisorBeforePickingFirstUnusedRobot() async throws {
        let f = try await BotWorkFixture()
        XCTAssertEqual(f.center.bots.map(\.avatar), [.square, .visor])
        var config = BotConfiguration(name: "方頭負責人", responsibility: "", agent: .codex,
                                      projectID: f.projectID, avatar: .square)
        let lead = try f.center.create(config)
        config.name = "方頭開發者"
        let developer = try f.center.create(config)

        let group = try await f.coordinator.createGroup(name: "方頭小組", leadID: lead.id, developerID: developer.id)
        let members = f.coordinator.members(of: group)
        XCTAssertEqual(members.lead?.avatar, .square)
        XCTAssertEqual(members.developer?.configuration.avatar, .antennae)
    }

    func testCollisionUsesNextDistinctRobotWhenAllRobotsAreTaken() async throws {
        let f = try await BotWorkFixture()
        for style in BotAvatarStyle.robots.dropFirst(2) {
            try f.center.create(.init(name: style.spokenName, responsibility: "", agent: .codex,
                                      projectID: f.projectID, avatar: style))
        }
        var configuration = BotConfiguration(name: "新負責人", responsibility: "", agent: .codex,
                                             projectID: f.projectID, avatar: .tiltedAntenna)
        let lead = try f.center.create(configuration)
        configuration.name = "新開發者"
        let peer = try f.center.create(configuration)
        let group = try await f.coordinator.createGroup(name: "全部有人使用", leadID: lead.id, developerID: peer.id)
        XCTAssertEqual(f.coordinator.members(of: group).developer?.avatar, .square)
    }

    func testRejectsSubdirectoryAndLinkedWorktreeProjects() async throws {
        let f = try await BotWorkFixture()
        let child = f.repository.appendingPathComponent("child")
        let linked = f.directory.url.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try await f.run("worktree", "add", "-qb", "linked", linked.path)
        for (index, path) in [child, linked].enumerated() {
            let project = f.workspaces.saveCheckSettings(.init(), forRepository: path.path)
            let lead = try f.makeBot("候選負責人 \(index)", project: project)
            let developer = try f.makeBot("候選開發者 \(index)", project: project)
            let reason = await f.coordinator.ineligibility(of: lead.id, as: .lead, with: developer.id)
            XCTAssertTrue(reason?.contains("主工作樹的根目錄") == true)
            do {
                _ = try await f.coordinator.createGroup(name: "不合格專案", leadID: lead.id, developerID: developer.id)
                XCTFail("不應接受 \(path.lastPathComponent)")
            } catch {
                XCTAssertEqual(error.localizedDescription, reason)
            }
        }
    }

    func testCanCancelFailedDispatchAndThenDeleteGroup() async throws {
        let f = try await BotWorkFixture()
        try await f.run("checkout", "--detach", "-q")
        let id = try f.plan()
        try await f.waitForState(.needsAttention, id)
        XCTAssertNil(f.coordinator.work(id)?.taskID)
        XCTAssertThrowsError(try f.coordinator.deleteGroup(f.group.id))
        XCTAssertTrue(f.coordinator.actions(for: id).contains(.deletePlan))
        XCTAssertNoThrow(try f.coordinator.deletePlan(id))
        XCTAssertNil(f.coordinator.work(id))
        XCTAssertNoThrow(try f.coordinator.deleteGroup(f.group.id))
        XCTAssertTrue(f.coordinator.groups.isEmpty)
        XCTAssertTrue(f.tasks.tasks.isEmpty)
        XCTAssertTrue(f.runners.isEmpty)
    }

    func testRoutingAndReadonlyRepliesUseRoleSpecificSchema() async throws {
        let f = try await BotWorkFixture(leadName: "主程", developerName: "主程二")
        XCTAssertEqual(f.coordinator.recipient(of: "要 @主程二 幫忙", in: f.group.id)?.id, f.group.leadID)
        XCTAssertEqual(f.coordinator.recipient(of: "@主程 訊息", in: f.group.id)?.id, f.group.leadID)
        XCTAssertEqual(f.coordinator.recipient(of: "@主程二 訊息", in: f.group.id)?.id, f.group.developerID)
        let id = try f.coordinator.send("@主程二 記住單位毫秒", in: f.group.id)
        let developer = try await f.runner(0)
        XCTAssertEqual(developer.request?.permission, .readOnly)
        XCTAssertEqual(developer.request?.agent, .codex)
        XCTAssertFalse(developer.request?.schema.json.contains("plans") ?? true)
        XCTAssertThrowsError(try f.coordinator.deleteGroup(f.group.id))
        try developer.reply("收到", remember: "單位毫秒")
        try await f.wait { f.center.messages(in: f.group.conversationID).first { $0.id == id }?.state == .completed }
        XCTAssertEqual(f.coordinator.members(of: f.group).developer?.memory, "單位毫秒")

        try f.coordinator.send("請規劃 @主程二 的工作", in: f.group.id)
        let lead = try await f.runner(1)
        XCTAssertEqual(lead.request?.permission, .readOnly)
        XCTAssertEqual(lead.request?.agent, .claude)
        XCTAssertTrue(lead.request?.schema.json.contains("plans") == true)
        try lead.finish(reply: BotLeadReply(reply: "已規劃", remember: "", work: nil, plans: [BotWorkTestSupport.brief]))
        try await f.wait { f.center.works.count == 1 }
        XCTAssertTrue(f.tasks.tasks.isEmpty)
        XCTAssertThrowsError(try f.coordinator.deleteGroup(f.group.id))
        XCTAssertEqual(f.coordinator.works(in: f.group.id, section: .planned).map(\.brief), [BotWorkTestSupport.brief])
        try f.coordinator.deletePlan(try XCTUnwrap(f.center.works.first?.id))
        try f.coordinator.deleteGroup(f.group.id)
    }

    func testOversizeBriefFailsLeadTurnWithoutDispatchingPlans() async throws {
        let f = try await BotWorkFixture()
        let id = try f.coordinator.send("派工", in: f.group.id)
        let lead = try await f.runner(0)
        let brief = BotWorkBrief(title: "工作", items: [String(repeating: "字", count: 8_000)])
        try lead.finish(reply: BotLeadReply(reply: "好", remember: "", work: brief, plans: [BotWorkTestSupport.brief]))
        try await f.wait { f.center.messages(in: f.group.conversationID).first { $0.id == id }?.state == .failed }
        XCTAssertTrue(f.center.works.isEmpty)
        XCTAssertTrue(f.tasks.tasks.isEmpty)
    }
}
