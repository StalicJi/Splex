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
