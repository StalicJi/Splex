import AppKit
import XCTest
@testable import Splex

/// 建任務 sheet 的實際操作：預設值、即時預覽、送出與錯誤顯示。使用假 git 與假終端機引擎。
@MainActor
final class NewTaskSheetTests: XCTestCase {
    private var controller: MainWindowController?
    private let git = FakeTaskGit()
    private var tasks: TaskManager!
    private var directories: Set<String> = ["/work/app"]
    private var workspaces: WorkspaceManager!

    override func setUp() async throws {
        git.mainWorktreeRoots["/work/app"] = "/work/app"
        git.branches = ["dev", "main"]
        git.existingBranches = ["dev", "main"]
        git.currentBranch = "main"
    }

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        try await super.tearDown()
    }

    private func presentSheet(checks: [ProjectCheck] = []) throws -> NSWindow {
        let exists: (String) -> Bool = { [unowned self] in directories.contains($0) || git.worktrees.contains($0) }
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: exists, locateConversation: { _ in nil })
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        if !checks.isEmpty {
            workspaces.saveCheckSettings(ProjectCheckSettings(checks: checks), forRepository: "/work/app")
        }
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(), save: { _ in },
                            directoryExists: exists)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        controller.newTask(nil)
        let sheet = try XCTUnwrap(window.attachedSheet, "以 sheet 顯示")
        waitUntil("帶入 repository 預設值") { self.texts(in: sheet).contains("/work/app") }
        return sheet
    }

    func testSheetPrefillsRepositoryAndBaseBranch() throws {
        let sheet = try presentSheet()

        let popup = try XCTUnwrap(descendants(of: NSPopUpButton.self, in: sheet.contentView).first)
        XCTAssertEqual(popup.itemTitles, ["dev", "main"])
        XCTAssertEqual(popup.titleOfSelectedItem, "main", "預設是主工作目錄目前的 branch")
        XCTAssertGreaterThan(sheet.frame.width, 400)
    }

    func testAgentDefaultsToClaudeAndFocusStaysOnName() throws {
        let sheet = try presentSheet()

        XCTAssertEqual(try agentPopup(in: sheet).itemTitles, ["claude", "codex"])
        XCTAssertEqual(try agentPopup(in: sheet).titleOfSelectedItem, "claude")
        XCTAssertTrue(texts(in: sheet).contains(Self.hint(agent: "claude")))
        let nameField = try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView)
            .first { $0.placeholderString == "任務名稱" })
        let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView, "名稱欄取得焦點時 first responder 是 field editor")
        XCTAssertTrue(editor.delegate === nameField)
    }

    func testChoosingCodexUpdatesHintAndDraft() throws {
        let sheet = try presentSheet()
        try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        try typePrompt("   ", in: sheet)
        waitUntil("預覽問題寫 claude") { self.texts(in: sheet).contains { $0.contains("它會成為 claude 的第一個 prompt。") } }

        let popup = try agentPopup(in: sheet)
        popup.selectItem(withTitle: "codex")
        _ = popup.target?.perform(popup.action, with: popup)

        XCTAssertTrue(texts(in: sheet).contains(Self.hint(agent: "codex")))
        waitUntil("重新預覽後問題改寫 codex") {
            self.texts(in: sheet).contains("請輸入任務描述，它會成為 codex 的第一個 prompt。")
        }

        try typePrompt("把登入修好", in: sheet)
        let createButton = try button("建立", in: sheet)
        waitUntil("可以送出") { createButton.isEnabled }
        createButton.performClick(nil)
        waitUntil("建立完成") { self.controller?.window?.attachedSheet == nil }
        XCTAssertEqual(tasks.tasks.first?.agentType, .codex)
    }

    private static func hint(agent: String) -> String {
        "描述、驗收條件與檢查清單會一起送給 \(agent)。驗收條件選填，一行一條。"
    }

    func testHintMentionsAgent() throws {
        let sheet = try presentSheet()
        XCTAssertTrue(texts(in: sheet).contains(Self.hint(agent: "claude")))
        XCTAssertFalse(texts(in: sheet).contains { $0.hasPrefix("描述會成為") }, "原描述提示併進這一行")

        let popup = try agentPopup(in: sheet)
        popup.selectItem(withTitle: "codex")
        _ = popup.target?.perform(popup.action, with: popup)
        XCTAssertTrue(texts(in: sheet).contains(Self.hint(agent: "codex")))
    }

    func testCriteriaPassedToDraft() throws {
        let sheet = try presentSheet()
        try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        try typePrompt("把登入修好", in: sheet)
        let criteriaView = try XCTUnwrap(descendants(of: NSTextView.self, in: sheet.contentView).first { $0.identifier?.rawValue == "acceptanceCriteria" })
        criteriaView.string = "  登入成功  \n\n   \n不會閃退\n"
        criteriaView.didChangeText()
        let createButton = try button("建立", in: sheet)
        waitUntil("可以送出") { createButton.isEnabled }
        createButton.performClick(nil)
        waitUntil("建立完成") { self.controller?.window?.attachedSheet == nil }

        XCTAssertEqual(tasks.tasks.first?.acceptanceCriteria, ["登入成功", "不會閃退"])
    }

    func testChecksLineListsNames() throws {
        let sheet = try presentSheet(checks: [
            ProjectCheck(id: CheckID(), name: "建置", command: "make"),
            ProjectCheck(id: CheckID(), name: "測試", command: "make test"),
            ProjectCheck(id: CheckID(), name: "lint", command: "make lint"),
        ])
        XCTAssertTrue(texts(in: sheet).contains("建置 → 測試 → lint"))
        XCTAssertTrue(texts(in: sheet).contains("檢查："))
        _ = try button("編輯檢查…", in: sheet)
    }

    func testChecksLineWhenNotConfigured() throws {
        let sheet = try presentSheet()
        XCTAssertTrue(texts(in: sheet).contains("未設定"))
        _ = try button("編輯檢查…", in: sheet)
    }

    private func agentPopup(in sheet: NSWindow) throws -> NSPopUpButton {
        try XCTUnwrap(descendants(of: NSPopUpButton.self, in: sheet.contentView).first { $0.itemTitles.contains("codex") })
    }

    /// 文字框沒有文字基線，以基線對齊時標籤會浮在文字框上方；這一列要改成上緣對齊。
    func testPromptLabelAlignsWithTopOfPromptBox() throws {
        let sheet = try presentSheet()
        let content = try XCTUnwrap(sheet.contentView)
        content.layoutSubtreeIfNeeded()

        let label = try XCTUnwrap(descendants(of: NSTextField.self, in: content).first { $0.stringValue == "任務描述：" })
        let box = try XCTUnwrap(descendants(of: NSScrollView.self, in: content).first)
        let labelTop = label.convert(label.alignmentRect(forFrame: label.bounds), to: content).maxY
        let boxTop = box.convert(box.bounds, to: content).maxY
        XCTAssertEqual(labelTop, boxTop, accuracy: 1, "標籤上緣對齊文字框上緣")
    }

    func testSheetShowsPreviewAndBlocksSubmitOnProblem() throws {
        let sheet = try presentSheet()
        let createButton = try button("建立", in: sheet)

        try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        waitUntil("預覽 branch 與 worktree 路徑") {
            self.texts(in: sheet).contains { $0.contains("task/fix-login") && $0.contains("/work/app.worktrees/fix-login") }
        }
        XCTAssertFalse(createButton.isEnabled, "描述還是空的")
        XCTAssertTrue(texts(in: sheet).contains { $0.contains("請輸入任務描述") })

        try typePrompt("把登入修好", in: sheet)
        waitUntil("問題消失、可以送出") { createButton.isEnabled }

        git.existingBranches.insert("task/fix-login")
        try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        waitUntil("branch 已存在時不能送出") { !createButton.isEnabled }
        XCTAssertTrue(texts(in: sheet).contains { $0.contains("task/fix-login 已經存在") })
    }

    func testReturnInsertsNewlineAndCommandReturnSubmits() throws {
        let sheet = try presentSheet()
        try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        let promptView = try typePrompt("第一行", in: sheet)
        waitUntil("可以送出") { (try? self.button("建立", in: sheet).isEnabled) == true }

        sheet.makeFirstResponder(promptView)
        XCTAssertFalse(sheet.performKeyEquivalent(with: try key("\r", modifiers: [], in: sheet)), "Return 是換行")
        XCTAssertTrue(sheet.performKeyEquivalent(with: try key("\r", modifiers: .command, in: sheet)), "⌘Return 送出")

        waitUntil("建立完成後關閉 sheet") { self.controller?.window?.attachedSheet == nil }
        XCTAssertEqual(tasks.tasks.map(\.name), ["Fix Login"])
        XCTAssertEqual(tasks.tasks.first?.prompt, "第一行")
    }

    func testCreateFailureKeepsSheetOpenWithGitError() throws {
        let sheet = try presentSheet()
        git.fail("addWorktree", with: GitError.commandFailed(stderr: "fatal: x"))
        let nameField = try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        try typePrompt("把登入修好", in: sheet)
        let createButton = try button("建立", in: sheet)
        waitUntil("可以送出") { createButton.isEnabled }

        createButton.performClick(nil)

        waitUntil("顯示 git 的錯誤原文") { self.texts(in: sheet).contains("fatal: x") }
        XCTAssertTrue(controller?.window?.attachedSheet === sheet, "失敗時不關閉")
        XCTAssertEqual(nameField.stringValue, "Fix Login", "保留輸入內容")
        XCTAssertTrue(createButton.isEnabled, "可以再試一次")
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    func testWorktreeSetupButtonOpensTheSelectedProject() throws {
        let sheet = try presentSheet()
        try button("Worktree 初始化…", in: sheet).performClick(nil)
        let setup = try XCTUnwrap(sheet.attachedSheet)
        defer { sheet.endSheet(setup) }
        XCTAssertTrue(texts(in: setup).contains("app 的 Worktree 初始化"))
    }

    func testSetupFailureKeepsDraftOpenWithStepAndReason() throws {
        let sheet = try presentSheet()
        workspaces.saveWorktreeSetup(WorktreeSetup(links: ["../outside"]), forRepository: "/work/app")
        let name = try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        try typePrompt("把登入修好", in: sheet)
        let createButton = try button("建立", in: sheet)
        waitUntil("可以送出") { createButton.isEnabled }
        createButton.performClick(nil)

        waitUntil("顯示初始化失敗原因") {
            self.texts(in: sheet).contains { $0.contains("連結「../outside」失敗") && $0.contains("相對路徑") }
        }
        XCTAssertTrue(controller?.window?.attachedSheet === sheet)
        XCTAssertEqual(name.stringValue, "Fix Login")
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    /// git 卡住時可以取消：中止建立、移除這次建出的 worktree 與 branch，並關閉 sheet。
    func testCancelWhileCreatingStopsAndRollsBack() throws {
        let sheet = try presentSheet()
        git.addWorktreeHangs = true
        try type("Fix Login", intoFieldWithPlaceholder: "任務名稱", in: sheet)
        try typePrompt("把登入修好", in: sheet)
        let createButton = try button("建立", in: sheet)
        waitUntil("可以送出") { createButton.isEnabled }
        createButton.performClick(nil)
        waitUntil("開始建立 worktree") { self.git.callNames().contains("addWorktree") }

        let cancel = try button("取消", in: sheet)
        XCTAssertTrue(cancel.isEnabled, "建立中也能取消")
        cancel.performClick(nil)

        waitUntil("取消後關閉 sheet") { self.controller?.window?.attachedSheet == nil }
        XCTAssertEqual(Array(git.callNames().suffix(2)), ["removeWorktree", "deleteBranch"])
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    // MARK: - 輔助

    @discardableResult
    private func type(_ text: String, intoFieldWithPlaceholder placeholder: String, in sheet: NSWindow) throws -> NSTextField {
        let field = try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView)
            .first { $0.placeholderString == placeholder })
        field.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        return field
    }

    @discardableResult
    private func typePrompt(_ text: String, in sheet: NSWindow) throws -> NSTextView {
        // 取得焦點的文字欄位會把 field editor（也是 NSTextView）放進 View 階層，要排除。
        let textView = try XCTUnwrap(descendants(of: NSTextView.self, in: sheet.contentView).first { !$0.isFieldEditor })
        textView.string = text
        textView.didChangeText()
        return textView
    }

    private func key(_ characters: String, modifiers: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 36))
    }

    private func texts(in sheet: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: sheet.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first { $0.title == title })
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}
