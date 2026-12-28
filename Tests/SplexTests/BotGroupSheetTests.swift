import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotGroupSheetTests: XCTestCase {
    func testMemberEligibilityDisclosureAndEditingUseTheGroupProject() async throws {
        let check = ProjectCheck(id: CheckID(), name: "模擬編譯", command: #"printf '%s\n' 模擬"#)
        let f = try await BotWorkFixture(settings: .init(checks: [check]))
        let lead = try f.makeBot("可選負責人", agent: .claude)
        _ = try f.makeBot("可選主程")
        let otherRoot = f.directory.url.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        let other = f.workspaces.saveCheckSettings(.init(checks: [check], runsAutomatically: false),
                                                  forRepository: otherRoot.path)
        _ = try await GitCommandRunner().run(["init", "-q", "-b", "main"], in: otherRoot.path, isReadOnly: false)
        _ = try f.makeBot("另一個專案主程", project: other)
        _ = try f.makeBot("另一個專案負責人", agent: .claude, project: other)
        let selected = try f.workspaces.createWorkspace(name: "另一專案", workingDirectory: otherRoot.path,
                                                        linkToProject: true)
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.groupBotAction(try groupAction(.createGroup))
        let sheet = try XCTUnwrap(window.attachedSheet?.windowController as? BotGroupSheet)
        defer { sheet.cancelSheet() }
        try await f.wait { sheet.lead.itemArray.contains { $0.title == lead.name && $0.isEnabled } }

        func chooseLead(_ name: String) {
            sheet.lead.selectItem(withTitle: name)
            if let action = sheet.lead.action { _ = NSApp.sendAction(action, to: sheet.lead.target, from: sheet.lead) }
        }
        func contains(_ string: String) -> Bool {
            botViews(NSTextField.self, in: sheet.window?.contentView).contains { $0.stringValue.contains(string) }
        }

        chooseLead(lead.name)
        for reason in ["開發者必須是 Codex", "Bot 已是小組成員", "兩位成員必須在同一個專案"] {
            XCTAssertTrue(sheet.developer.itemArray.contains { !$0.isEnabled && $0.title.contains(reason) }, reason)
        }
        XCTAssertTrue(contains(check.command))
        XCTAssertTrue(contains("每次開發完會用你的權限執行"))
        sheet.name.stringValue = "模擬新小組"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        try captureGroupUI(try XCTUnwrap(sheet.window?.contentView), as: "simulated-group-creation")
        try botButton("編輯檢查…", in: sheet.window?.contentView).performClick(nil)
        let editor = try XCTUnwrap(sheet.window?.attachedSheet)
        XCTAssertTrue(botViews(NSTextField.self, in: editor.contentView).contains { $0.stringValue == "repo 的檢查" })
        try botButton("取消", in: editor.contentView).performClick(nil)
        XCTAssertEqual(f.workspaces.selectedWorkspace?.id, selected)

        chooseLead("另一個專案負責人")
        XCTAssertTrue(contains("不會自動跑檢查"))
        f.workspaces.saveCheckSettings(.init(), forRepository: otherRoot.path)
        chooseLead("另一個專案負責人")
        XCTAssertTrue(contains("負責人只能看差異審查"))

        sheet.saveSheet()
        try await f.wait { controller.botChat?.groupID == sheet.savedGroup?.id && sheet.savedGroup != nil }
        XCTAssertEqual(sheet.savedGroup?.projectID, other)
    }

    func testNoEligiblePairDisablesCreationAndExplainsWhy() async throws {
        let f = try await BotWorkFixture()
        let controller = try groupWindow(f)
        let window = try XCTUnwrap(controller.window)
        controller.groupBotAction(try groupAction(.createGroup))
        let sheet = try XCTUnwrap(window.attachedSheet?.windowController as? BotGroupSheet)
        try await f.wait { sheet.lead.numberOfItems == 2 }
        sheet.name.stringValue = "模擬小組"
        sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertFalse(sheet.save.isEnabled)
        XCTAssertTrue(botViews(NSTextField.self, in: sheet.window?.contentView).contains {
            !$0.isHidden && $0.stringValue.contains("請準備同專案的兩位 Bot")
        })
    }
}
