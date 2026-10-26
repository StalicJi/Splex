import AppKit
import XCTest
@testable import Splex

/// 審閱畫面的意見：雙擊／右鍵打開編輯 popover、摘要列的「意見 (N)」與「貼到 {agent}」、意見清單的狀態與跳轉。
/// 審閱畫面單獨放進視窗，任務的 git 用 `FakeTaskGit`。
@MainActor
final class ReviewCommentsViewTests: XCTestCase {
    /// 並排／單欄與「逐檔／全部」記在 UserDefaults（測試與 Debug App 共用），每個測試結束後還原。
    private static let defaultsKeys = ["SplexGitDiffMode", "SplexGitChangesScope"]
    private var savedDefaults: [String: Any] = [:]
    private let git = FakeTaskGit()
    private let book = ReviewCommentBook()
    private var tasks: TaskManager!
    private var window: NSWindow?
    private var extraWindows: [NSWindow] = []

    /// 單欄：0 hunk、1 未修改 10/10、2 未修改 11/11 "b"、3 新增 12 "c"、4 未修改 12/13。
    private static let originalDiff = GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+c\n d\n", isTruncated: false)
    /// 新側第 11 行從 "b" 改成 "B"。
    private static let changedDiff = GitOutputParser.diff(
        from: "@@ -10,3 +10,4 @@ f\n a\n-b\n+B\n+c\n d\n", isTruncated: false)

    override func setUp() async throws {
        try await super.setUp()
        for key in Self.defaultsKeys {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
        UserDefaults.standard.set("unified", forKey: "SplexGitDiffMode")
        UserDefaults.standard.set("singleFile", forKey: "SplexGitChangesScope")
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
        extraWindows = []
        for key in Self.defaultsKeys {
            UserDefaults.standard.set(savedDefaults[key], forKey: key)
        }
        try await super.tearDown()
    }

    private func setReview(files: Int) {
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: (0..<files).map { GitFileChange(status: .modified, path: "f\($0).txt", oldPath: nil) },
            insertions: 1, deletions: 0, baseAheadCount: 0)
    }

    /// 載入任務並等第一個檔案（f0.txt）的 diff 顯示出來。
    private func makeReview(files: Int = 1, agent: TaskAgent = .claude) throws -> (TaskReviewViewController, NSWindow, TaskModel) {
        setReview(files: files)
        git.diff = Self.originalDiff
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { $0 == "/work/app.worktrees/fix-login" })
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: .reviewing,
            createdAt: Date())
        task.agentType = agent
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })

        let review = TaskReviewViewController(comments: book)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        self.window = window
        window.contentViewController = review
        window.orderFront(nil)
        review.load(task, from: tasks)
        waitUntil("f0.txt 的 diff 載入") { (try? self.diffView(in: window).row(ofLine: 12, side: .new)) != nil }
        return (review, window, task)
    }

    func testRequestCommentOpensEditorAndSaves() throws {
        let (review, window, task) = try makeReview()
        let diffView = try diffView(in: window)
        let addedRow = try XCTUnwrap(diffView.row(ofLine: 12, side: .new))

        diffView.requestComment(selection: IndexSet(integer: addedRow), clickedSide: nil)
        let editor = try XCTUnwrap(review.editor)
        XCTAssertEqual(editor.title, "f0.txt 第 12 行")
        editor.text = "改這裡"
        editor.save()

        let comments = book.comments(for: task.id)
        XCTAssertEqual(comments.count, 1)
        XCTAssertEqual(comments.first?.body, "改這裡")
        XCTAssertEqual(comments.first?.path, "f0.txt")
        XCTAssertEqual(comments.first?.anchor.lines, 12...12)
        XCTAssertNil(review.editor, "儲存後關閉編輯 popover")
        XCTAssertNoThrow(try button("意見 (1)", in: window))
        XCTAssertTrue(try button("貼到 claude", in: window).isEnabled)
        XCTAssertEqual(marker(in: diffView, row: addedRow), .current, "存檔後行號格畫上標記")
    }

    func testExistingCommentReopensForEditing() throws {
        let (review, window, task) = try makeReview()
        let diffView = try diffView(in: window)
        let addedRow = try XCTUnwrap(diffView.row(ofLine: 12, side: .new))
        diffView.requestComment(selection: IndexSet(integer: addedRow), clickedSide: nil)
        try XCTUnwrap(review.editor).text = "改這裡"
        review.editor?.save()

        diffView.requestComment(selection: IndexSet(integer: addedRow), clickedSide: nil)
        let editor = try XCTUnwrap(review.editor)
        XCTAssertEqual(editor.text, "改這裡", "已經有意見的列打開那則意見")
        editor.text = "改那裡"
        editor.save()

        let comments = book.comments(for: task.id)
        XCTAssertEqual(comments.count, 1, "不會新增第二則")
        XCTAssertEqual(comments.first?.body, "改那裡")
    }

    func testSideBySideOldSideDoesNotReopenNewSideComment() throws {
        let (review, window, task) = try makeReview()
        let rows = GitDiffLayout.sideBySide(GitOutputParser.diff(from: "@@ -40,1 +45,1 @@ f\n-x\n+y\n", isTruncated: false))
        let row = try XCTUnwrap(rows.firstIndex { $0.old?.number == 40 && $0.new?.number == 45 })
        try request(review, rows: rows, row: row, clickedSide: .new, in: window)
        try XCTUnwrap(review.editor).text = "新側"
        review.editor?.save()

        try request(review, rows: rows, row: row, clickedSide: .old, in: window)
        let editor = try XCTUnwrap(review.editor)
        XCTAssertEqual(editor.text, "", "左欄的刪除行是新的一則")
        XCTAssertEqual(editor.title, "f0.txt 原本第 40 行")
        editor.text = "舊側"
        editor.save()
        XCTAssertEqual(book.comments(for: task.id).map(\.anchor.side), [.new, .old])

        try request(review, rows: rows, row: row, clickedSide: .new, in: window)
        XCTAssertEqual(review.editor?.text, "新側", "右欄仍打開新側那則")
    }

    func testSideBySideContextRowReopensFromEitherSide() throws {
        let (review, window, task) = try makeReview()
        let rows = GitDiffLayout.sideBySide(GitOutputParser.diff(from: "@@ -40,2 +45,2 @@ f\n a\n-x\n+y\n", isTruncated: false))
        let row = try XCTUnwrap(rows.firstIndex { $0.kind == .context && $0.old?.number == 40 })
        try request(review, rows: rows, row: row, clickedSide: .new, in: window)
        try XCTUnwrap(review.editor).text = "未修改的行"
        review.editor?.save()

        // 未修改的行點左欄也錨定新側，所以打開同一則，不會在同一行多出第二則。
        try request(review, rows: rows, row: row, clickedSide: .old, in: window)
        XCTAssertEqual(review.editor?.text, "未修改的行")
        XCTAssertEqual(book.comments(for: task.id).count, 1)
    }

    func testMultiRowSelectionAddsNewCommentEvenIfFirstRowHasOne() throws {
        let (review, window, task) = try makeReview()
        let diffView = try diffView(in: window)
        let row11 = try XCTUnwrap(diffView.row(ofLine: 11, side: .new))
        let row12 = try XCTUnwrap(diffView.row(ofLine: 12, side: .new))
        diffView.requestComment(selection: IndexSet(integer: row11), clickedSide: nil)
        try XCTUnwrap(review.editor).text = "單行"
        review.editor?.save()

        diffView.requestComment(selection: IndexSet([row11, row12]), clickedSide: nil)
        let editor = try XCTUnwrap(review.editor)
        XCTAssertEqual(editor.text, "", "多列選取一律新增")
        XCTAssertEqual(editor.title, "f0.txt 第 11–12 行")
        editor.text = "兩行"
        editor.save()
        XCTAssertEqual(book.comments(for: task.id).map(\.body), ["單行", "兩行"])
    }

    // MARK: - 草稿

    func testDraftKeptWhenEditorClosesOutsideAndDroppedOnCancel() throws {
        let (review, window, _) = try makeReview()
        let diffView = try diffView(in: window)
        let selection = IndexSet(integer: try XCTUnwrap(diffView.row(ofLine: 12, side: .new)))
        diffView.requestComment(selection: selection, clickedSide: nil)
        try XCTUnwrap(review.editor).text = "還沒寫完"
        try closePopoverOutside(review)
        XCTAssertNil(review.editor)

        diffView.requestComment(selection: selection, clickedSide: nil)
        let editor = try XCTUnwrap(review.editor)
        XCTAssertEqual(editor.text, "還沒寫完", "同一個位置帶回草稿")
        try button("取消", in: editor.view).performClick(nil)
        XCTAssertNil(review.editor)

        diffView.requestComment(selection: selection, clickedSide: nil)
        XCTAssertEqual(try XCTUnwrap(review.editor).text, "", "按取消丟掉草稿")
    }

    /// popover 不會成為 key window，「取消」按鈕的 Esc 快捷鍵收不到；文字框收到的 Esc 要自己走取消，
    /// 不能讓 NSPopover 當成點外面關閉而留下草稿（2026-10-22 實機驗收發現）。
    func testEscapeInEditorTextDropsDraft() throws {
        let (review, window, _) = try makeReview()
        let diffView = try diffView(in: window)
        let selection = IndexSet(integer: try XCTUnwrap(diffView.row(ofLine: 12, side: .new)))
        diffView.requestComment(selection: selection, clickedSide: nil)
        let editor = try XCTUnwrap(review.editor)
        editor.text = "按 Esc 丟掉"
        let textView = try XCTUnwrap(descendants(of: NSTextView.self, in: editor.view).first)

        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        XCTAssertNil(review.editor, "Esc 關掉編輯框")
        diffView.requestComment(selection: selection, clickedSide: nil)
        XCTAssertEqual(try XCTUnwrap(review.editor).text, "", "Esc 丟掉草稿")
    }

    func testDraftClearedAfterSaveAndWhenLeavingReview() throws {
        let (review, window, task) = try makeReview()
        let diffView = try diffView(in: window)
        let line12 = IndexSet(integer: try XCTUnwrap(diffView.row(ofLine: 12, side: .new)))
        diffView.requestComment(selection: line12, clickedSide: nil)
        try XCTUnwrap(review.editor).text = "寫完了"
        try closePopoverOutside(review)
        diffView.requestComment(selection: line12, clickedSide: nil)
        review.editor?.save()
        let saved = try XCTUnwrap(book.comments(for: task.id).first)
        XCTAssertEqual(saved.body, "寫完了")
        book.remove(saved.id, for: task.id)
        diffView.requestComment(selection: line12, clickedSide: nil)
        XCTAssertEqual(try XCTUnwrap(review.editor).text, "", "儲存後草稿清掉")

        let line11 = IndexSet(integer: try XCTUnwrap(diffView.row(ofLine: 11, side: .new)))
        diffView.requestComment(selection: line11, clickedSide: nil)
        try XCTUnwrap(review.editor).text = "離開審閱"
        try closePopoverOutside(review)
        review.cancelRequests()
        diffView.requestComment(selection: line11, clickedSide: nil)
        XCTAssertEqual(try XCTUnwrap(review.editor).text, "", "離開審閱時草稿清空")
    }

    func testDraftOfExistingCommentKeptByComment() throws {
        let (review, window, task) = try makeReview()
        let diffView = try diffView(in: window)
        let selection = IndexSet(integer: try XCTUnwrap(diffView.row(ofLine: 12, side: .new)))
        diffView.requestComment(selection: selection, clickedSide: nil)
        try XCTUnwrap(review.editor).text = "改這裡"
        review.editor?.save()

        diffView.requestComment(selection: selection, clickedSide: nil)
        try XCTUnwrap(review.editor).text = "改那裡"
        try closePopoverOutside(review)
        XCTAssertEqual(book.comments(for: task.id).map(\.body), ["改這裡"], "草稿不會存進意見")

        diffView.requestComment(selection: selection, clickedSide: nil)
        let editor = try XCTUnwrap(review.editor)
        XCTAssertEqual(editor.text, "改那裡")
        try button("取消", in: editor.view).performClick(nil)
        diffView.requestComment(selection: selection, clickedSide: nil)
        XCTAssertEqual(try XCTUnwrap(review.editor).text, "改這裡", "取消後回到原本的內容")
    }

    func testEmptyBodyCannotBeSaved() throws {
        let (review, window, task) = try makeReview()
        let diffView = try diffView(in: window)
        diffView.requestComment(selection: IndexSet(integer: try XCTUnwrap(diffView.row(ofLine: 12, side: .new))),
                                clickedSide: nil)
        let editor = try XCTUnwrap(review.editor)
        let saveButton = try button("儲存", in: editor.view)
        let popoverWindow = hostWindow(of: editor)
        XCTAssertFalse(saveButton.isEnabled, "一開始沒有內容")
        XCTAssertEqual(saveButton.keyEquivalent, "", "不設 Return 快捷鍵，才不會變成預設按鈕")
        XCTAssertFalse(popoverWindow.defaultButtonCell === saveButton.cell, "「儲存」不是 popover 的預設按鈕")

        editor.text = "  \n"
        XCTAssertFalse(saveButton.isEnabled, "只有空白時不能按")
        editor.save()
        XCTAssertFalse(saveButton.performKeyEquivalent(with: try returnKey(.command, in: popoverWindow)))
        XCTAssertTrue(book.comments(for: task.id).isEmpty)
        XCTAssertNotNil(review.editor, "沒存成功就不關閉")

        editor.text = " x\n"
        XCTAssertTrue(saveButton.isEnabled)
        XCTAssertFalse(saveButton.performKeyEquivalent(with: try returnKey([], in: popoverWindow)), "沒按 ⌘ 的 Return 是換行")
        XCTAssertFalse(saveButton.performKeyEquivalent(with: try returnKey(.command, in: window)), "別的視窗的按鍵不算")
        XCTAssertTrue(saveButton.performKeyEquivalent(with: try returnKey(.command, in: popoverWindow)), "⌘↩ 儲存")
        XCTAssertEqual(book.comments(for: task.id).map(\.body), ["x"], "存的是去掉頭尾空白的內容")
    }

    func testPasteButtonNamesTaskAgent() throws {
        let (_, codexWindow, _) = try makeReview(agent: .codex)
        let codexPaste = try button("貼到 codex", in: codexWindow)
        XCTAssertEqual(codexPaste.toolTip, "把意見貼到任務的 codex（⌘↩）")
        XCTAssertFalse(descendants(of: NSButton.self, in: codexWindow.contentView)
            .contains { $0.title == "貼到 claude" }, "codex 任務不會留著「貼到 claude」")
    }

    func testPasteButtonNamesClaudeTaskAgent() throws {
        let (_, window, _) = try makeReview(agent: .claude)
        XCTAssertEqual(try button("貼到 claude", in: window).toolTip, "把意見貼到任務的 claude（⌘↩）")
    }

    func testButtonsHiddenOrDisabledWithoutComments() throws {
        let (_, window, _) = try makeReview()

        XCTAssertFalse(descendants(of: NSButton.self, in: window.contentView)
            .contains { $0.title.hasPrefix("意見") && !$0.isHiddenOrHasHiddenAncestor }, "沒有意見時隱藏「意見 (0)」")
        let paste = try button("貼到 claude", in: window)
        XCTAssertFalse(paste.isEnabled)
        XCTAssertEqual(paste.keyEquivalent, "", "不設 Return 快捷鍵，才不會變成預設按鈕")
        XCTAssertFalse(window.defaultButtonCell === paste.cell, "「貼到 claude」不是主視窗的預設按鈕")
        XCTAssertFalse(paste.performKeyEquivalent(with: try returnKey(.command, in: window)), "沒有意見時 ⌘↩ 不動作")
    }

    func testPasteButtonSendsPasteFeedbackAction() throws {
        let (review, window, task) = try makeReview()
        var actions: [TaskBarAction] = []
        review.onAction = { actions.append($0) }
        book.save(try comment(path: "f0.txt", line: 12, body: "改這裡"), for: task.id)

        try button("貼到 claude", in: window).performClick(nil)
        XCTAssertEqual(actions, [.pasteFeedback])

        // 盡量讓視窗成為 key（App 在背景時不一定做得到），純 Return 的檢查才涵蓋 key 視窗的情況。
        window.makeKeyAndOrderFront(nil)
        let paste = try button("貼到 claude", in: window)
        XCTAssertTrue(paste.isEnabled)
        XCTAssertFalse(window.defaultButtonCell === paste.cell, "有意見、按鈕啟用時也不是預設按鈕")
        window.makeFirstResponder(review.view)
        window.sendEvent(try returnKey(.command, in: window))
        XCTAssertEqual(actions, [.pasteFeedback, .pasteFeedback], "⌘↩ 也是貼到 claude")
        window.sendEvent(try returnKey([], in: window))
        XCTAssertEqual(actions.count, 2, "沒按 ⌘ 的 Return 不會貼上")
    }

    /// popover 不會成為 key window，清單開著時的 Esc 會落到審閱畫面的 cancelOperation；
    /// 這時只關清單，不離開審閱（2026-10-22 實機驗收發現）。
    func testEscapeWithListOpenClosesListOnly() throws {
        let (review, window, task) = try makeReview()
        var actions: [TaskBarAction] = []
        review.onAction = { actions.append($0) }
        book.save(try comment(path: "f0.txt", line: 12, body: "改這裡"), for: task.id)
        try button("意見 (1)", in: window).performClick(nil)
        XCTAssertNotNil(review.commentList)

        review.view.cancelOperation(nil)

        XCTAssertNil(review.commentList, "Esc 關掉清單")
        XCTAssertEqual(actions, [], "清單開著時 Esc 不離開審閱")
        review.view.cancelOperation(nil)
        XCTAssertEqual(actions, [.resume], "沒有開著的 popover 時 Esc 照舊離開審閱")
    }

    func testStaleCommentShownInList() throws {
        let (review, window, task) = try makeReview()
        book.save(try comment(path: "f0.txt", line: 11, body: "b 要改"), for: task.id)
        XCTAssertEqual(review.commentListEntries().map(\.state), [.current])

        git.diff = Self.changedDiff
        try button("重新整理", in: window).performClick(nil)
        let diffView = try diffView(in: window)
        waitUntil("重新整理後新側第 11 行換成 B") {
            guard let row = diffView.row(ofLine: 11, side: .new) else { return false }
            return self.marker(in: diffView, row: row) == .stale
        }
        XCTAssertEqual(review.commentListEntries().map(\.state), [.moved])

        try button("意見 (1)", in: window).performClick(nil)
        let list = try XCTUnwrap(review.commentList)
        XCTAssertTrue(texts(in: list.view).contains("位置已變動"))
        XCTAssertTrue(texts(in: list.view).contains("f0.txt:11"))
        XCTAssertTrue(texts(in: list.view).contains("b 要改"))
        XCTAssertNoThrow(try button("編輯", in: list.view))
        XCTAssertNoThrow(try button("刪除", in: list.view))

        git.review = TaskReview(mergeBase: String(repeating: "a", count: 40), changes: [], insertions: 0,
                                deletions: 0, baseAheadCount: 0)
        try button("重新整理", in: window).performClick(nil)
        waitUntil("檔案已無修改") { review.commentListEntries().map(\.state) == [.fileGone] }
        XCTAssertEqual(book.comments(for: task.id).count, 1, "意見仍然保留")

        try button("意見 (1)", in: window).performClick(nil)
        XCTAssertTrue(texts(in: try XCTUnwrap(review.commentList).view).contains("檔案已無修改"))
    }

    func testOpenListUpdatesAfterRefreshedDiffLoads() throws {
        let (review, window, task) = try makeReview()
        book.save(try comment(path: "f0.txt", line: 11, body: "b 要改"), for: task.id)
        try button("意見 (1)", in: window).performClick(nil)
        let list = try XCTUnwrap(review.commentList)
        XCTAssertEqual(list.entries.map(\.state), [.current])

        git.diff = Self.changedDiff
        try button("重新整理", in: window).performClick(nil)

        waitUntil("diff 載入後清單改成位置已變動") { list.entries.map(\.state) == [.moved] }
        XCTAssertTrue(review.commentList === list, "清單仍開著")
    }

    func testAllScopeJudgesLoadedFilesForMovedComments() throws {
        let (review, window, task) = try makeReview(files: 2)
        let scopeControl = try XCTUnwrap(descendants(of: NSSegmentedControl.self, in: window.contentView)
            .first { $0.segmentCount == 2 && $0.label(forSegment: 1) == "全部" })
        scopeControl.selectedSegment = 1
        scopeControl.sendAction(scopeControl.action, to: scopeControl.target)
        book.save(try comment(path: "f1.txt", line: 11, body: "b 要改"), for: task.id)
        try button("意見 (1)", in: window).performClick(nil)
        let list = try XCTUnwrap(review.commentList)

        git.diff = Self.changedDiff
        try button("重新整理", in: window).performClick(nil)
        var f1DiffView: GitDiffView?
        waitUntil("「全部」清單裡 f1.txt 的新側第 11 行換成 B") {
            f1DiffView = self.descendants(of: GitDiffView.self, in: window.contentView)
                .first { !$0.isHiddenOrHasHiddenAncestor && $0.commentChange?.path == "f1.txt" }
            guard let f1DiffView, let row = f1DiffView.row(ofLine: 11, side: .new) else { return false }
            return self.marker(in: f1DiffView, row: row) == .stale
        }

        XCTAssertEqual(review.commentListEntries().map(\.state), [.moved], "和格子的 .stale 一致")
        waitUntil("開著的清單也更新") { list.entries.map(\.state) == [.moved] }
    }

    func testListEntryRevealsLine() throws {
        let (review, window, task) = try makeReview(files: 2)
        book.save(try comment(path: "f1.txt", line: 12, body: "看這裡"), for: task.id)
        let diffView = try diffView(in: window)
        XCTAssertEqual(diffView.commentChange?.path, "f0.txt")

        try button("意見 (1)", in: window).performClick(nil)
        let list = try XCTUnwrap(review.commentList)
        let entry = try XCTUnwrap(list.entries.first)
        list.onReveal(entry.comment)

        XCTAssertEqual(diffView.commentChange?.path, "f1.txt", "逐檔切到 f1.txt")
        waitUntil("f1.txt 的 diff 載入並選取第 12 行") {
            guard let row = diffView.row(ofLine: 12, side: .new) else { return false }
            return diffView.tableView.selectedRowIndexes == IndexSet(integer: row)
        }
        XCTAssertTrue(git.calls.contains("reviewDiff f1.txt"))
    }

    // MARK: - 輔助

    /// 依原本的 diff 在新側某一行建立意見。
    private func comment(path: String, line: Int, body: String) throws -> ReviewComment {
        let rows = GitDiffLayout.unified(Self.originalDiff)
        let row = try XCTUnwrap(rows.firstIndex { $0.new?.number == line })
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: IndexSet(integer: row), clickedSide: nil))
        return ReviewComment(change: GitFileChange(status: .modified, path: path, oldPath: nil), anchor: anchor, body: body)
    }

    /// 不經過 diff 檢視器，直接對審閱畫面要求意見（並排的列由測試自己排）。
    private func request(
        _ review: TaskReviewViewController, rows: [GitDiffRow], row: Int, clickedSide: ReviewCommentAnchor.Side?,
        in window: NSWindow
    ) throws {
        review.requestComment(
            rows: rows, selection: IndexSet(integer: row), clickedSide: clickedSide,
            change: GitFileChange(status: .modified, path: "f0.txt", oldPath: nil),
            anchorView: try XCTUnwrap(window.contentView), anchorRect: .zero)
    }

    /// 模擬點 popover 外面關閉（`.transient`）：不經過「取消」或「儲存」。
    private func closePopoverOutside(_ review: TaskReviewViewController) throws {
        let popover = try XCTUnwrap(review.popover)
        popover.close()
        // App 在背景時 popover 不一定真的顯示，close 也就不會通知 delegate；補送一次，已處理過的會被忽略。
        review.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
    }

    /// popover 所在的視窗；App 在背景時 popover 不一定真的顯示，就另外放進一個視窗。
    private func hostWindow(of editor: ReviewCommentEditor) -> NSWindow {
        if let window = editor.view.window { return window }
        let host = NSWindow(contentRect: editor.view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        host.contentView = editor.view
        extraWindows.append(host)
        return host
    }

    private func returnKey(_ modifiers: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    private func diffView(in window: NSWindow) throws -> GitDiffView {
        try XCTUnwrap(descendants(of: GitDiffView.self, in: window.contentView).first { !$0.isHiddenOrHasHiddenAncestor })
    }

    private func marker(in view: GitDiffView, row: Int) -> GitDiffCommentMarker? {
        let table = view.tableView
        guard let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "newNumber" }) else {
            return nil
        }
        return (table.view(atColumn: column, row: row, makeIfNecessary: true) as? GitDiffCellView)?.commentMarker
    }

    private func texts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: Any) throws -> NSButton {
        let view = (root as? NSWindow)?.contentView ?? root as? NSView
        return try XCTUnwrap(descendants(of: NSButton.self, in: view)
            .first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }, "找不到按鈕「\(title)」")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}
