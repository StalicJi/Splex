import AppKit
import XCTest
@testable import Splex

/// 設定 sheet 的實際操作：格式錯誤留在 sheet 內顯示，儲存後關閉並套用設定。
/// 使用假引擎，不啟動 Shell；透過 View 階層找到表單元件來操作。
@MainActor
final class WorkspaceSettingsSheetTests: XCTestCase {
    private var controller: MainWindowController?

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        try await super.tearDown()
    }

    func testInvalidEnvironmentKeepsSheetOpenAndValidInputIsSaved() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)

        controller.editWorkspaceSettings(nil)
        let sheet = try XCTUnwrap(window.attachedSheet, "應以 sheet 顯示設定")
        XCTAssertGreaterThan(sheet.frame.width, 400, "sheet 大小應依內容計算")
        XCTAssertGreaterThan(sheet.frame.height, 300)
        let grid = try XCTUnwrap(descendants(of: NSGridView.self, in: sheet.contentView).first)
        let gridFrame = grid.convert(grid.bounds, to: sheet.contentView)
        XCTAssertEqual(try XCTUnwrap(sheet.contentView).bounds.width - gridFrame.maxX, 20, accuracy: 0.5,
                       "表單右側要留 20pt，不能貼齊 sheet 邊緣")

        controller.editWorkspaceSettings(nil)
        XCTAssertTrue(window.attachedSheet === sheet, "已開啟時不會重複開啟")

        // 取得焦點的文字欄位會把 field editor（也是 NSTextView）放進 View 階層，要排除。
        let environmentEditor = try XCTUnwrap(
            descendants(of: NSTextView.self, in: sheet.contentView).first { !$0.isFieldEditor })
        environmentEditor.string = "API_URL=https://example.com\nBROKEN"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertTrue(window.attachedSheet === sheet, "格式錯誤時不關閉")
        XCTAssertTrue(labels(in: sheet).contains { !$0.isHidden && $0.stringValue.contains("第 2 行") },
                      "顯示含行號的錯誤訊息")
        XCTAssertEqual(manager.workspace(id)?.settings.environment, [:], "格式錯誤時不套用任何設定")

        environmentEditor.string = "API_URL=https://example.com"
        sheet.makeFirstResponder(environmentEditor)
        environmentEditor.setSelectedRange(NSRange(location: (environmentEditor.string as NSString).length, length: 0))
        // 走完整的事件派送，不直接呼叫 performKeyEquivalent：sheet 是 key window 時「儲存」的 \r 快捷鍵有效，
        // 直接呼叫會被它接走；真實按鍵會先交給取得焦點的文字區。App 在背景時 AppKit 會停用這個快捷鍵，
        // 所以直接呼叫只有在背景時才會通過。
        sheet.sendEvent(try returnKeyEvent(in: sheet))
        XCTAssertEqual(environmentEditor.string, "API_URL=https://example.com\n", "在環境變數區按 Return 是換行")
        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertEqual(manager.workspace(id)?.settings.environment, [:], "Return 不會儲存")
        environmentEditor.string = "API_URL=https://example.com"

        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet, "儲存成功後關閉")
        XCTAssertEqual(manager.workspace(id)?.settings.environment, ["API_URL": "https://example.com"])
    }

    // MARK: - 輔助

    private func returnKeyEvent(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first { $0.title == title })
    }

    private func labels(in sheet: NSWindow) -> [NSTextField] {
        descendants(of: NSTextField.self, in: sheet.contentView).filter { !$0.isEditable }
    }
}
