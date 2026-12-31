import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotDiscussionSheetTests: XCTestCase {
    func testFormRefreshPreservesNameAndChoicesAndRechecksEligibilityOnSave() async throws {
        let f = try await BotWorkFixture()
        let store = BotDiscussionStore(fileURL: f.directory.url.appendingPathComponent("bot-discussions.json"))
        let discussion = BotDiscussionCoordinator(center: f.center, store: store, project: f.workspaces.project)
        let plainProject = f.workspaces.saveCheckSettings(.init(), forRepository: f.directory.url.path)
        let plain = try f.makeBot("無 Git 助理", project: plainProject)
        let eligible = try (1...7).map { try f.makeBot("可選成員\($0)", agent: $0 == 1 ? .claude : .codex) }
        _ = try discussion.create(name: "已有的討論", members: [eligible[5].id, eligible[6].id], hostID: eligible[5].id)
        let spare = try f.makeBot("可移除的候選者")
        let another = try f.makeBot("改名的候選者")
        let sheet = BotDiscussionSheet(center: f.center, discussion: discussion, project: f.workspaces.project)
        let content = sheet.window?.contentView
        XCTAssertFalse(sheet.host.isEnabled)
        XCTAssertEqual(sheet.host.titleOfSelectedItem, "先勾選成員")
        for bot in f.center.bots {
            let box = try botButton(bot.name, in: content)
            XCTAssertEqual(box.accessibilityLabel(), "加入 \(bot.name)")
            XCTAssertNotNil(box.target)
            XCTAssertNotNil(box.action)
        }
        XCTAssertTrue(try botButton(plain.name, in: content).isEnabled)
        XCTAssertFalse(try botButton(eligible[5].name, in: content).isEnabled)
        let assigned = try XCTUnwrap(f.coordinator.members(of: f.group).lead)
        XCTAssertFalse(try botButton(assigned.name, in: content).isEnabled)
        XCTAssertTrue(botViews(NSTextField.self, in: content).contains { $0.stringValue.contains("已有的討論") })

        try botButton(plain.name, in: content).performClick(nil)
        XCTAssertFalse(sheet.save.isEnabled)
        XCTAssertTrue(sheet.error.stringValue.contains("至少"))
        try botButton(eligible[0].name, in: content).performClick(nil)
        XCTAssertFalse(sheet.save.isEnabled)
        XCTAssertTrue(sheet.error.stringValue.contains("名字"))
        sheet.name.stringValue = "保留的名稱"
        for bot in Array(eligible[1...4]) + [spare] { try botButton(bot.name, in: content).performClick(nil) }
        XCTAssertFalse(sheet.save.isEnabled)
        XCTAssertTrue(sheet.error.stringValue.contains("最多"))
        sheet.host.selectItem(withTitle: spare.name)
        try botButton(spare.name, in: content).performClick(nil)
        XCTAssertEqual(sheet.host.titleOfSelectedItem, plain.name)
        XCTAssertTrue(sheet.save.isEnabled)
        try f.center.delete(spare.id)
        var config = another.configuration
        config.name = "新的候選名字"
        try f.center.edit(another.id, configuration: config)
        sheet.refreshCandidates()
        XCTAssertEqual(sheet.name.stringValue, "保留的名稱")
        XCTAssertEqual(sheet.host.numberOfItems, 6)
        XCTAssertEqual(try botButton(plain.name, in: content).state, .on)
        _ = try botButton(config.name, in: content)
        _ = try discussion.create(name: "剛建立的小組", members: [plain.id, another.id], hostID: plain.id)
        sheet.saveSheet()
        XCTAssertNil(sheet.savedGroup)
        XCTAssertTrue(sheet.error.stringValue.contains("剛建立的小組"))
        XCTAssertEqual(discussion.groups.count, 2)
    }

    func testDisclosureTracksSelectedProviders() throws {
        let f = try BotDiscussionFixture()
        let claude = try f.bot("甲", agent: .claude)
        let codex = try f.bot("乙", agent: .codex)
        let sheet = BotDiscussionSheet(center: f.center, discussion: f.discussion, project: f.manager.project)
        let local = sheet.localDisclosure.stringValue
        XCTAssertFalse(sheet.disclosure.isHidden)
        XCTAssertFalse(sheet.localDisclosure.isHidden)
        let a = try botButton(claude.name, in: sheet.window?.contentView)
        let b = try botButton(codex.name, in: sheet.window?.contentView)
        a.performClick(nil)
        XCTAssertTrue(sheet.disclosure.stringValue.contains("Anthropic"))
        XCTAssertFalse(sheet.disclosure.stringValue.contains("OpenAI"))
        b.performClick(nil)
        XCTAssertTrue(sheet.disclosure.stringValue.contains("Anthropic、OpenAI"))
        a.performClick(nil)
        XCTAssertFalse(sheet.disclosure.stringValue.contains("Anthropic"))
        XCTAssertTrue(sheet.disclosure.stringValue.contains("OpenAI"))
        XCTAssertEqual(sheet.localDisclosure.stringValue, local)
    }
}
