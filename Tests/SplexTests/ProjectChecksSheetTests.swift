import AppKit
import XCTest
@testable import Splex

/// 檢查編輯 sheet 的實際操作：列的增刪排序、驗證失敗留在 sheet、儲存時才建立 Project。
@MainActor
final class ProjectChecksSheetTests: XCTestCase {
    private var window: NSWindow!
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var saveCount = 0

    override func setUp() async throws {
        let directories: Set<String> = ["/work/app", "/work/app.worktrees/fix-login"]
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { directories.contains($0) })
        tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: true)
        saveCount = 0
        window.orderFront(nil)
    }

    override func tearDown() async throws {
        window.attachedSheet.map(window.endSheet)
        window.orderOut(nil)
        window = nil
        try await super.tearDown()
    }

    private func presentSheet(root: String = "/work/app") throws -> NSWindow {
        ProjectChecksSheet.present(
            repositoryRoot: root, on: window, workspaces: workspaces, tasks: tasks, onSave: { self.saveCount += 1 })
        return try XCTUnwrap(window.attachedSheet, "以 sheet 顯示")
    }

    private func table(in sheet: NSWindow) throws -> NSTableView {
        try XCTUnwrap(descendants(of: NSTableView.self, in: sheet.contentView).first)
    }

    private func cell(_ table: NSTableView, column: Int, row: Int) throws -> NSTextField {
        try XCTUnwrap(table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTextField)
    }

    private func edit(_ text: String, column: Int, row: Int, in table: NSTableView) throws {
        let field = try cell(table, column: column, row: row)
        field.stringValue = text
        _ = field.target?.perform(field.action, with: field)
    }

    private func addRow(name: String, command: String, in sheet: NSWindow) throws {
        let table = try table(in: sheet)
        try button("＋", in: sheet).performClick(nil)
        let row = table.numberOfRows - 1
        try edit(name, column: 0, row: row, in: table)
        try edit(command, column: 1, row: row, in: table)
    }

    private func names(_ table: NSTableView) throws -> [String] {
        try (0..<table.numberOfRows).map { try cell(table, column: 0, row: $0).stringValue }
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first { $0.title == title }, title)
    }

    private func texts(in sheet: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: sheet.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    func testAddRemoveAndReorderRows() throws {
        let sheet = try presentSheet()
        XCTAssertTrue(texts(in: sheet).contains("app 的檢查"))
        XCTAssertTrue(texts(in: sheet).contains("依序執行，遇到失敗就停。任務 worktree 沒有被忽略的依賴時，把安裝或連結寫成第一項。"))
        let table = try table(in: sheet)
        XCTAssertEqual(table.numberOfRows, 0)

        try addRow(name: "建置", command: "make", in: sheet)
        try addRow(name: "測試", command: "make test", in: sheet)
        try addRow(name: "lint", command: "make lint", in: sheet)
        XCTAssertEqual(try names(table), ["建置", "測試", "lint"])
        XCTAssertEqual(try cell(table, column: 1, row: 1).stringValue, "make test")
        XCTAssertEqual(try cell(table, column: 1, row: 1).font, Typography.data, "指令欄用等寬字")

        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try button("－", in: sheet).performClick(nil)
        XCTAssertEqual(try names(table), ["建置", "lint"])
    }

    func testContextMenuMovesRow() throws {
        let sheet = try presentSheet()
        let table = try table(in: sheet)
        for name in ["A", "B", "C"] { try addRow(name: name, command: "echo \(name)", in: sheet) }
        let menu = try XCTUnwrap(table.menu)
        XCTAssertEqual(menu.items.map(\.title), ["上移", "下移"])

        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        _ = menu.items[0].target?.perform(menu.items[0].action, with: menu.items[0])
        XCTAssertEqual(try names(table), ["A", "C", "B"])
        XCTAssertEqual(table.selectedRow, 1, "選取跟著移動的列")

        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        _ = menu.items[0].target?.perform(menu.items[0].action, with: menu.items[0])
        XCTAssertEqual(try names(table), ["A", "C", "B"], "第一列不能再上移")
        _ = menu.items[1].target?.perform(menu.items[1].action, with: menu.items[1])
        XCTAssertEqual(try names(table), ["C", "A", "B"])
    }

    /// 真實的方向鍵事件一定帶 `.function`（數字鍵盤的還帶 `.numericPad`），⌥↑／⌥↓ 仍要能排序。
    func testOptionArrowKeysMoveRowWithRealArrowEvents() throws {
        let sheet = try presentSheet()
        let table = try table(in: sheet)
        for name in ["A", "B", "C"] { try addRow(name: name, command: "echo \(name)", in: sheet) }

        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        table.keyDown(with: try arrowEvent(.upArrow, modifiers: [.option, .function], in: sheet))
        XCTAssertEqual(try names(table), ["A", "C", "B"], "⌥↑ 把選取的列上移")
        XCTAssertEqual(table.selectedRow, 1, "選取跟著移動的列")

        table.keyDown(with: try arrowEvent(.downArrow, modifiers: [.option, .function, .numericPad], in: sheet))
        XCTAssertEqual(try names(table), ["A", "B", "C"], "帶 .numericPad 的 ⌥↓ 也要下移")
        XCTAssertEqual(table.selectedRow, 2)

        table.keyDown(with: try arrowEvent(.upArrow, modifiers: [.option, .capsLock, .function], in: sheet))
        XCTAssertEqual(try names(table), ["A", "C", "B"], "開著 Caps Lock 的 ⌥↑ 也要上移")
        XCTAssertEqual(table.selectedRow, 1)
        table.keyDown(with: try arrowEvent(.downArrow, modifiers: [.option, .function], in: sheet))
        XCTAssertEqual(try names(table), ["A", "B", "C"])
        XCTAssertEqual(table.selectedRow, 2)

        table.keyDown(with: try arrowEvent(.upArrow, modifiers: [.function], in: sheet))
        XCTAssertEqual(try names(table), ["A", "B", "C"], "沒有 ⌥ 的方向鍵只移動選取，不排序")
        XCTAssertEqual(table.selectedRow, 1)

        table.keyDown(with: try arrowEvent(.upArrow, modifiers: [.option, .shift, .function], in: sheet))
        XCTAssertEqual(try names(table), ["A", "B", "C"], "⌥⇧↑ 不是排序快捷鍵")
    }

    private func arrowEvent(_ key: NSEvent.SpecialKey, modifiers: NSEvent.ModifierFlags, in sheet: NSWindow) throws -> NSEvent {
        let characters = String(Character(UnicodeScalar(key.rawValue)!))
        return try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: sheet.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: key == .upArrow ? 126 : 125))
    }

    func testCancelDoesNotCreateProject() throws {
        let sheet = try presentSheet()
        try addRow(name: "建置", command: "make", in: sheet)
        try button("取消", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet)
        XCTAssertTrue(workspaces.projects.isEmpty, "取消不能留下空的 Project")
        XCTAssertEqual(saveCount, 0)
    }

    func testSaveCreatesProjectAndLinksTaskWorkspaces() throws {
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let taskWorkspace = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: taskWorkspace, state: .working, createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(tasks: [task]), save: { _ in })
        XCTAssertNil(workspaces.workspace(taskWorkspace)?.projectID)

        let sheet = try presentSheet()
        try addRow(name: "  ", command: " make ", in: sheet)
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet)
        let project = try XCTUnwrap(workspaces.project(forRepository: "/work/app"))
        XCTAssertEqual(project.checkSettings?.checks.map(\.name), ["檢查 1"])
        XCTAssertEqual(project.checkSettings?.checks.map(\.command), ["make"])
        XCTAssertEqual(workspaces.workspace(taskWorkspace)?.projectID, project.id, "已開著的任務 Workspace 補關聯")
        XCTAssertEqual(saveCount, 1)
    }

    func testEmptyCommandBlocksSaveAndSelectsRow() throws {
        let sheet = try presentSheet()
        try addRow(name: "建置", command: "make", in: sheet)
        try addRow(name: "測試", command: "   ", in: sheet)
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNotNil(window.attachedSheet, "驗證失敗時留在 sheet")
        XCTAssertEqual(try table(in: sheet).selectedRow, 1)
        XCTAssertTrue(texts(in: sheet).contains { $0.contains("第 2 列") })
        XCTAssertNil(workspaces.project(forRepository: "/work/app"))
    }

    func testTimeoutOutOfRangeBlocksSave() throws {
        let sheet = try presentSheet()
        try addRow(name: "建置", command: "make", in: sheet)
        let timeout = try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView).first { $0.isEditable && $0.toolTip == "超過算失敗" })
        XCTAssertEqual(timeout.stringValue, "15")

        for invalid in ["0", "121", "abc", ""] {
            timeout.stringValue = invalid
            try button("儲存", in: sheet).performClick(nil)
            XCTAssertNotNil(window.attachedSheet, "逾時 \(invalid) 不能存")
            XCTAssertTrue(texts(in: sheet).contains { $0.contains("1～120") })
        }
        XCTAssertNil(workspaces.project(forRepository: "/work/app"))

        timeout.stringValue = "30"
        try button("儲存", in: sheet).performClick(nil)
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(workspaces.project(forRepository: "/work/app")?.checkSettings?.timeoutMinutes, 30)
    }

    // MARK: - 初始化指令

    private func setupCommandView(in sheet: NSWindow) throws -> NSTextView {
        try XCTUnwrap(descendants(of: NSTextView.self, in: sheet.contentView).first { $0.accessibilityLabel() == "初始化指令" })
    }

    private func setupTimeoutField(in sheet: NSWindow) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView).first { $0.accessibilityLabel() == "初始化逾時" })
    }

    func testShowsExistingSetupCommand() throws {
        workspaces.saveWorktreeSetup(WorktreeSetup(command: "npm ci", timeoutMinutes: 12), forRepository: "/work/app")
        let sheet = try presentSheet()

        XCTAssertEqual(try setupCommandView(in: sheet).string, "npm ci")
        XCTAssertEqual(try setupTimeoutField(in: sheet).stringValue, "12")
        XCTAssertTrue(texts(in: sheet).contains { $0.contains("$SPLEX_TASK_PORT") && $0.contains("+9") })
    }

    func testEmptySetupShowsDefaultTimeout() throws {
        let sheet = try presentSheet()
        XCTAssertEqual(try setupCommandView(in: sheet).string, "")
        XCTAssertEqual(try setupTimeoutField(in: sheet).stringValue, "5")
    }

    func testSavingBlankSetupClearsIt() throws {
        workspaces.saveWorktreeSetup(WorktreeSetup(command: "npm ci"), forRepository: "/work/app")
        let sheet = try presentSheet()
        try setupCommandView(in: sheet).string = "  \n "
        try setupTimeoutField(in: sheet).stringValue = "999"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet, "空白指令不驗證逾時，直接清除")
        XCTAssertNil(workspaces.project(forRepository: "/work/app")?.worktreeSetup)
    }

    func testSavingSetupStoresCommandAndTimeout() throws {
        let sheet = try presentSheet()
        try addRow(name: "建置", command: "make", in: sheet)
        try setupCommandView(in: sheet).string = "  npm ci\nln -s ../.env .env \n"
        try setupTimeoutField(in: sheet).stringValue = "8"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet)
        let project = try XCTUnwrap(workspaces.project(forRepository: "/work/app"))
        XCTAssertEqual(project.worktreeSetup, WorktreeSetup(command: "npm ci\nln -s ../.env .env", timeoutMinutes: 8))
        XCTAssertEqual(project.checkSettings?.checks.map(\.command), ["make"], "檢查一起存")
        XCTAssertEqual(saveCount, 1)
    }

    func testInvalidSetupTimeoutShowsErrorAndDoesNotSave() throws {
        let sheet = try presentSheet()
        try addRow(name: "建置", command: "make", in: sheet)
        try setupCommandView(in: sheet).string = "npm ci"
        let timeout = try setupTimeoutField(in: sheet)

        for invalid in ["0", "31", "abc", ""] {
            timeout.stringValue = invalid
            try button("儲存", in: sheet).performClick(nil)
            XCTAssertNotNil(window.attachedSheet, "初始化逾時 \(invalid) 不能存")
            XCTAssertTrue(texts(in: sheet).contains { $0.contains("初始化逾時") && $0.contains("1～30") })
        }
        XCTAssertNil(workspaces.project(forRepository: "/work/app"), "檢查與初始化都不能存")
        XCTAssertEqual(saveCount, 0)
    }

    /// 多行的初始化指令欄裡按 Tab／Shift-Tab 要像單行欄位一樣換欄位，不插入 tab 字元，鍵盤使用者才離得開。
    func testTabInSetupCommandMovesToNextField() throws {
        let sheet = try presentSheet()
        let textView = try setupCommandView(in: sheet)
        textView.string = "npm ci"
        XCTAssertTrue(sheet.makeFirstResponder(textView))

        textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(textView.string, "npm ci")
        XCTAssertFalse(sheet.firstResponder === textView, "Tab 後焦點離開初始化指令欄")

        XCTAssertTrue(sheet.makeFirstResponder(textView))
        textView.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(textView.string, "npm ci")
        XCTAssertFalse(sheet.firstResponder === textView, "Shift-Tab 後焦點離開初始化指令欄")
    }

    func testSetupCommandViewWrapsAndScrolls() throws {
        let sheet = try presentSheet()
        sheet.contentView?.layoutSubtreeIfNeeded()
        let textView = try setupCommandView(in: sheet)
        let scrollView = try XCTUnwrap(textView.enclosingScrollView)
        XCTAssertTrue(textView.isVerticallyResizable)
        XCTAssertEqual(textView.textContainer?.widthTracksTextView, true, "長指令要自動換行")

        textView.string = (1...10).map { "echo line \($0)" }.joined(separator: "\n")
        let container = try XCTUnwrap(textView.textContainer)
        textView.layoutManager?.ensureLayout(for: container)
        XCTAssertGreaterThan(textView.frame.height, scrollView.contentSize.height, "超過 3 行要能捲動")
    }

    func testAccessibilityLabelsAndFonts() throws {
        let sheet = try presentSheet()
        let add = try button("＋", in: sheet)
        let remove = try button("－", in: sheet)
        XCTAssertEqual(add.accessibilityLabel(), "新增檢查")
        XCTAssertEqual(add.toolTip, "新增檢查")
        XCTAssertEqual(remove.accessibilityLabel(), "刪除檢查")
        XCTAssertEqual(remove.toolTip, "刪除檢查")
        XCTAssertEqual(try table(in: sheet).accessibilityLabel(), "檢查清單")
        XCTAssertEqual(try button("儲存", in: sheet).font, Typography.text)
        XCTAssertEqual(try button("取消", in: sheet).font, Typography.text)
    }

    func testDestinationIndexForDrop() {
        XCTAssertEqual(ProjectChecksSheet.destinationIndex(source: 0, dropRow: 3), 2, "往下拖")
        XCTAssertEqual(ProjectChecksSheet.destinationIndex(source: 3, dropRow: 1), 1, "往上拖")
        XCTAssertEqual(ProjectChecksSheet.destinationIndex(source: 1, dropRow: 4), 3, "拖到最末（dropRow == count）")
    }
}
