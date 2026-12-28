import AppKit
import XCTest
@testable import Splex

/// 「編輯」選單的還原、重做、剪下：文字欄能用，而且不會動到終端機以外看不出來的東西。
@MainActor
final class EditMenuUndoTests: XCTestCase {
    private var window: NSWindow!
    private var controller: MainWindowController?

    override func setUp() async throws {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        window = nil
    }

    private func item(_ key: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSMenuItem {
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "編輯" }?.submenu)
        return try XCTUnwrap(
            menu.items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers }, "找不到 \(key)")
    }

    /// 選單項目沿 responder chain 送出 action；測試主程式在背景沒有 key window，直接從焦點開始送。
    private func choose(_ item: NSMenuItem, from responder: NSResponder) throws {
        _ = responder.tryToPerform(try XCTUnwrap(item.action), with: item)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }

    private func addTextView() -> NSTextView {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        textView.allowsUndo = true
        window.contentView?.addSubview(textView)
        window.makeFirstResponder(textView)
        return textView
    }

    private func type(_ text: String, in textView: NSTextView) {
        textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.breakUndoCoalescing()
    }

    // MARK: - 文字欄

    func testUndoAndRedoItemsWorkInTextViews() throws {
        let textView = addTextView()
        type("誤刪前", in: textView)

        try choose(item("z", .command), from: textView)
        XCTAssertEqual(textView.string, "")

        try choose(item("z", [.command, .shift]), from: textView)
        XCTAssertEqual(textView.string, "誤刪前")
    }

    func testCommandUpMovesReviewCommentCaretToDocumentStart() throws {
        let editor = ReviewCommentEditor(title: "審閱意見", body: "第一行\n第二行\n最後一行") { _ in }
        window.contentViewController = editor
        let textView = try XCTUnwrap(descendants(of: NSTextView.self, in: editor.view).first)
        XCTAssertTrue(window.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))

        let event = try CommandVerticalArrow.up.event(in: window)
        XCTAssertFalse(MainMenu.make().performKeyEquivalent(with: event), "主選單不觸發提示列跳轉")
        XCTAssertFalse(window.performKeyEquivalent(with: event))
        window.sendEvent(event)

        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))
    }

    /// 不真的執行，避免覆蓋使用者的剪貼簿。
    func testCutItemTargetsText() throws {
        XCTAssertEqual(try item("x", .command).action, #selector(NSText.cut(_:)))
    }

    // MARK: - 終端機

    private func key(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags, ignoringModifiers: String? = nil
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters, isARepeat: false,
            keyCode: characters.lowercased() == "z" ? 6 : 7))
    }

    private func addFocusedTerminal() -> GhosttySurfaceView {
        let surface = GhosttySurfaceView(frame: NSRect(x: 0, y: 100, width: 400, height: 200))
        window.contentView?.addSubview(surface)
        window.makeFirstResponder(surface)
        return surface
    }

    /// 停用的選單項目會吃掉快捷鍵，終端機要先攔下，TUI 才收得到。
    func testTerminalTakesUndoRedoAndCutKeysBeforeTheMenu() throws {
        let surface = addFocusedTerminal()

        XCTAssertTrue(surface.performKeyEquivalent(with: try key("z", .command)))
        XCTAssertTrue(surface.performKeyEquivalent(with: try key("Z", [.command, .shift])))
        XCTAssertTrue(surface.performKeyEquivalent(with: try key("x", .command)))
        XCTAssertFalse(surface.performKeyEquivalent(with: try key("z", [.command, .option])), "其他組合不攔")
        XCTAssertFalse(surface.performKeyEquivalent(with: try key("z", .control)))
    }

    /// 注音鍵盤的 Z、X 鍵不帶修飾鍵時是「ㄈ」「ㄌ」，按著 Command 才是拉丁字母；選單比對的是後者。
    func testTerminalTakesTheKeysOnZhuyinLayout() throws {
        let surface = addFocusedTerminal()

        XCTAssertTrue(surface.performKeyEquivalent(with: try key("z", .command, ignoringModifiers: "ㄈ")))
        XCTAssertTrue(surface.performKeyEquivalent(with: try key("x", .command, ignoringModifiers: "ㄌ")))
    }

    func testUnfocusedTerminalDoesNotTakeTheKeys() throws {
        let surface = addFocusedTerminal()
        _ = addTextView()

        XCTAssertFalse(surface.performKeyEquivalent(with: try key("z", .command)))
    }

    /// NSWindow 的 undo: 會去改同一個視窗裡別的文字欄，焦點在終端機時不能讓它收到。
    func testChoosingUndoInTerminalLeavesOtherTextAlone() throws {
        let textView = addTextView()
        type("草稿", in: textView)
        let surface = addFocusedTerminal()
        let undo = try item("z", .command)
        let redo = try item("z", [.command, .shift])

        try choose(undo, from: surface)

        XCTAssertEqual(textView.string, "草稿")
        XCTAssertFalse(surface.validateUserInterfaceItem(undo))
        XCTAssertFalse(surface.validateUserInterfaceItem(redo))
    }

    // MARK: - 程式改過內容的文字欄

    /// 送出後程式清空文字，舊的還原紀錄位置已經不對，照著還原會當掉。
    func testComposerForgetsUndoWhenTextIsReplaced() throws {
        let composer = IssueComposerView(kind: .newComment, source: .gitLab)
        window.contentView = composer
        window.makeFirstResponder(composer.textView)
        type("寫好的留言", in: composer.textView)
        XCTAssertEqual(composer.textView.undoManager?.canUndo, true, "前提：打字可以還原")

        composer.text = ""

        XCTAssertEqual(composer.textView.undoManager?.canUndo, false)
        try choose(item("z", .command), from: composer.textView)
        XCTAssertEqual(composer.text, "")
    }

    /// 寫回同一份草稿不算換內容，還原紀錄要留著。
    func testComposerKeepsUndoWhenTextIsUnchanged() throws {
        let composer = IssueComposerView(kind: .newComment, source: .gitLab)
        window.contentView = composer
        window.makeFirstResponder(composer.textView)
        type("草稿", in: composer.textView)

        composer.text = "草稿"
        try choose(item("z", .command), from: composer.textView)

        XCTAssertEqual(composer.text, "")
    }

    /// 留言框的還原只屬於它自己：焦點在清單時按 ⌘Z 不會改到寫到一半的留言。
    func testComposerUndoIsNotReachableFromOtherViews() throws {
        let composer = IssueComposerView(kind: .newComment, source: .gitLab)
        composer.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window.contentView?.addSubview(composer)
        window.makeFirstResponder(composer.textView)
        type("寫到一半", in: composer.textView)
        let list = NSTableView(frame: .zero)
        window.contentView?.addSubview(list)
        window.makeFirstResponder(list)

        try choose(item("z", .command), from: list)

        XCTAssertEqual(composer.text, "寫到一半")
    }

    func testSettingsEditorForgetsUndoWhenProjectIsFilledIn() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        controller.editWorkspaceSettings(nil)
        let content = try XCTUnwrap(controller.window?.attachedSheet?.contentView)
        let checkbox = try XCTUnwrap(descendants(of: NSButton.self, in: content).first { $0.title.contains("Project") })
        let nameField = try XCTUnwrap(
            descendants(of: NSTextField.self, in: content).last { $0.isEditable && $0.stringValue == "a" })
        let editor = try XCTUnwrap(descendants(of: NSTextView.self, in: content).last { !$0.isFieldEditor })
        controller.window?.attachedSheet?.makeFirstResponder(editor)
        type("KEY=很長的值", in: editor)
        XCTAssertEqual(editor.undoManager?.canUndo, true, "前提：打字可以還原")

        // 名稱清空後重新勾選，會帶入建議的 Project 並換掉環境變數。
        nameField.stringValue = ""
        checkbox.performClick(nil)
        checkbox.performClick(nil)

        XCTAssertEqual(editor.string, "", "前提：內容被換掉")
        XCTAssertEqual(editor.undoManager?.canUndo, false)
    }

    func testSettingsEditorForgetsUndoWhenRelinkTargetChanges() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: true, select: false)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        controller.editWorkspaceSettings(nil)
        let sheet = try XCTUnwrap(controller.window?.attachedSheet)
        let directory = try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView).first { $0.stringValue == "/work/a" })
        let editor = try XCTUnwrap(descendants(of: NSTextView.self, in: sheet.contentView).last { !$0.isFieldEditor })
        sheet.makeFirstResponder(editor)
        type("A_ONLY=先前的內容", in: editor)
        XCTAssertEqual(editor.undoManager?.canUndo, true)

        let delegate = try XCTUnwrap(directory.delegate as? WorkspaceSettingsSheet)
        let input = URL(fileURLWithPath: "/work/b")
        delegate.applyDirectorySelection(input)
        let checkbox = try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first { $0.title.hasPrefix("改關聯到") })
        XCTAssertEqual(checkbox.state, .on)
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(editor.undoManager?.canUndo, false)
        try choose(item("z", .command), from: editor)
        XCTAssertEqual(editor.string, "")

        checkbox.performClick(nil)
        XCTAssertEqual(editor.string, "A_ONLY=先前的內容")

        let name = try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView).first {
            $0.isEditable && $0.stringValue == "a"
        })
        name.selectText(nil)
        let originalNameEditor = try XCTUnwrap(name.currentEditor() as? NSTextView)
        type("A 草稿", in: originalNameEditor)
        XCTAssertEqual(originalNameEditor.string, "A 草稿")
        XCTAssertEqual(originalNameEditor.undoManager?.canUndo, true)

        checkbox.performClick(nil)
        name.selectText(nil)
        let targetNameEditor = try XCTUnwrap(name.currentEditor() as? NSTextView)
        try choose(item("z", .command), from: targetNameEditor)
        XCTAssertEqual(targetNameEditor.string, "b")
        checkbox.performClick(nil)
        XCTAssertEqual(name.stringValue, "A 草稿")
    }
}
