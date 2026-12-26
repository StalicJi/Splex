import AppKit
import XCTest
@testable import Splex

/// 不用滑鼠審閱：進入審閱時焦點在檔案清單、Tab 在搜尋欄／檔案清單／diff 之間循環、
/// diff 上按 Return 留言、Esc 離開審閱。使用主視窗、假 git 與假終端機引擎；按鍵用 `window.sendEvent` 送，
/// 只有 Tab、Esc 與 popover 裡的 ⌘↩ 例外（測試行程不在前景，原因寫在各自的地方）。
@MainActor
final class ReviewKeyboardPathTests: XCTestCase {
    /// 並排／單欄與「逐檔／全部」記在 UserDefaults（測試與 Debug App 共用），每個測試結束後還原。
    private static let defaultsKeys = ["SplexGitDiffMode", "SplexGitChangesScope"]
    /// 並排：0 hunk、1 修改 b→B（舊版與新版都是第 10 行）、2 未修改 c。
    private static let diff = GitOutputParser.diff(from: "@@ -10,2 +10,2 @@ f\n-b\n+B\n c\n", isTruncated: false)

    private var savedDefaults: [String: Any] = [:]
    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private let book = ReviewCommentBook()
    private var controller: MainWindowController?
    private var tasks: TaskManager!

    override func setUp() async throws {
        try await super.setUp()
        for key in Self.defaultsKeys {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
        UserDefaults.standard.set("sideBySide", forKey: "SplexGitDiffMode")
        UserDefaults.standard.set("singleFile", forKey: "SplexGitChangesScope")
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: ["f0.txt", "f1.txt"].map { GitFileChange(status: .modified, path: $0, oldPath: nil) },
            insertions: 2, deletions: 2, baseAheadCount: 0)
        git.diff = Self.diff
    }

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        for key in Self.defaultsKeys {
            UserDefaults.standard.set(savedDefaults[key], forKey: key)
        }
        try await super.tearDown()
    }

    /// 建立「App」與任務「Fix Login」兩個 Workspace，選取任務那個；視窗還沒顯示。
    /// `lastCheck`：任務上一次的檢查結果；有的話同時替 repository 設定一項檢查，簡報面板才會列出步驟。
    private func makeController(
        taskState: TaskState, lastCheck: TaskCheckRun? = nil
    ) throws -> (MainWindowController, NSWindow, TaskModel) {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", "/work/app.worktrees/fix-login"].contains($0) },
            locateConversation: { _ in nil })
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: taskState, createdAt: Date())
        task.lastCheck = lastCheck
        if lastCheck != nil { workspaces.saveTestCheck(forRepository: "/work/app") }
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, reviewComments: book,
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window), task)
    }

    /// 選取進行中的任務「Fix Login」，視窗顯示後用任務選單的動作進入審閱，等第一個檔案（f0.txt）的 diff 載入。
    private func enterReview(lastCheck: TaskCheckRun? = nil, waitsForFileDiff: Bool = true) throws -> (NSWindow, TaskModel, TaskReviewViewController) {
        let (controller, window, task) = try makeController(taskState: .working, lastCheck: lastCheck)
        window.orderFront(nil)

        controller.toggleReview(nil)

        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        let review = try XCTUnwrap(reviewController(in: try XCTUnwrap(window.contentViewController)))
        if waitsForFileDiff {
            waitUntil("f0.txt 的 diff 載入") {
                (try? self.diffView(in: window))?.commentChange?.path == "f0.txt"
                    && (try? self.diffView(in: window))?.rows.isEmpty == false
            }
        }
        return (window, task, review)
    }

    func testEnteringReviewFocusesFileList() throws {
        let (window, _, _) = try enterReview()

        XCTAssertTrue(window.firstResponder === (try fileList(in: window)), "進入審閱時焦點在檔案清單")
    }

    func testTabCyclesSearchFileListAndDiff() throws {
        let (window, _, _) = try enterReview()
        let searchField = try searchField(in: window)
        let fileList = try fileList(in: window)
        let diffTable = try diffView(in: window).tableView
        XCTAssertTrue(window.makeFirstResponder(searchField))
        XCTAssertTrue(isFocused(searchField, in: window))

        // 搜尋欄的欄位編輯器自己處理 Tab／⇧Tab，`window.sendEvent` 在測試環境也有效。
        window.sendEvent(try key(.tab, in: window))
        XCTAssertTrue(window.firstResponder === fileList, "搜尋欄 → 檔案清單")
        pressTab(in: window)
        XCTAssertTrue(window.firstResponder === diffTable, "檔案清單 → diff")
        // 簡報面板裡能取得焦點的控制項接在 diff 後面（Full Keyboard Access 開啟時才含按鈕），走完回到搜尋欄。
        let panelViews = tabThroughBriefPanel(in: window)
        XCTAssertTrue(isFocused(searchField, in: window), "diff → （簡報面板）→ 回到搜尋欄")

        window.sendEvent(try key(.tab, modifiers: .shift, in: window))
        XCTAssertTrue(window.firstResponder === (panelViews.last ?? diffTable), "⇧Tab 反向：搜尋欄 → 面板最後一個或 diff")
        for _ in panelViews { pressTab(shift: true, in: window) }
        XCTAssertTrue(window.firstResponder === diffTable, "⇧Tab 反向：面板 → diff")
        pressTab(shift: true, in: window)
        XCTAssertTrue(window.firstResponder === fileList, "⇧Tab 反向：diff → 檔案清單")
    }

    /// 簡報面板顯示時，Tab 從 diff 進到面板第一個能取得焦點的控制項，依視覺順序走完再回到搜尋欄；⇧Tab 反向。
    /// 本機 Full Keyboard Access 關閉時按鈕不能取得焦點，至少失敗步驟的輸出尾段（可選取的文字）在路徑上。
    func testTabEntersBriefPanelAndReturnsToSearch() throws {
        let (window, _, _) = try enterReview(lastCheck: .failedTestRun())
        let panel = try visibleBriefPanel(in: window)
        let searchField = try searchField(in: window)
        let diffTable = try diffView(in: window).tableView
        let expected = focusableControls(in: panel)
        XCTAssertTrue(expected.contains { $0 is NSTextView }, "失敗步驟的輸出尾段能取得焦點")

        XCTAssertTrue(window.makeFirstResponder(diffTable))
        let visited = tabThroughBriefPanel(in: window)
        XCTAssertEqual(visited.first, expected.first, "diff → 面板第一個控制項")
        XCTAssertEqual(visited, expected, "依視覺順序走完面板裡能取得焦點的控制項")
        XCTAssertTrue(isFocused(searchField, in: window), "面板最後一個 → 回到搜尋欄")

        window.sendEvent(try key(.tab, modifiers: .shift, in: window))
        XCTAssertTrue(window.firstResponder === expected.last, "⇧Tab：搜尋欄 → 面板最後一個")
        XCTAssertTrue(window.makeFirstResponder(try XCTUnwrap(expected.first)))
        pressTab(shift: true, in: window)
        XCTAssertTrue(window.firstResponder === diffTable, "⇧Tab：面板第一個 → diff")
    }

    /// 面板重建（換了一次檢查、輸出不同）後，Tab 走到的是新的控制項，不是重建前的舊 View。
    func testTabFollowsRebuiltBriefPanel() throws {
        let (window, task, review) = try enterReview(lastCheck: .failedTestRun(tail: "FAIL 1"))
        let panel = try visibleBriefPanel(in: window)
        let run = TaskCheckRun.failedTestRun(tail: "FAIL 2")
        controller?.checkStatusProvider = { _ in
            TaskCheckStatus(
                phase: .failed(step: 0), isStale: false, modifiedPaths: [], steps: run.steps,
                startedAt: run.startedAt.addingTimeInterval(60), finishedAt: run.finishedAt?.addingTimeInterval(60))
        }
        review.refreshBrief()
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)

        XCTAssertTrue(window.makeFirstResponder(try diffView(in: window).tableView))
        let visited = tabThroughBriefPanel(in: window)
        let outputs = visited.compactMap { $0 as? NSTextView }
        XCTAssertEqual(outputs.map(\.string), ["FAIL 2"], "Tab 走到重建後的輸出尾段：\(visited)")
        XCTAssertTrue(outputs.allSatisfy { $0.isDescendant(of: panel) && $0.window != nil })
        XCTAssertEqual(visited, focusableControls(in: panel))
    }

    /// 焦點在面板的控制項時收起簡報：焦點交還變更區（檔案清單或 diff），不會留在隱藏的控制項或掉到視窗本身。
    func testCollapsingBriefMovesFocusOutOfPanel() throws {
        let (window, _, review) = try enterReview(lastCheck: .failedTestRun())
        let panel = try visibleBriefPanel(in: window)
        let output = try XCTUnwrap(focusableControls(in: panel).first { $0 is NSTextView }, "輸出尾段能取得焦點")
        XCTAssertTrue(window.makeFirstResponder(output))

        review.isBriefVisible = false

        let responder = window.firstResponder
        let fileList = try fileList(in: window)
        let diffTable = try diffView(in: window).tableView
        XCTAssertTrue(
            responder === fileList || responder === diffTable,
            "收起後焦點在檔案清單或 diff：\(String(describing: responder))")
    }

    /// 簡報收起時面板的控制項都隱藏，Tab 不會走進去：diff → 搜尋欄，⇧Tab 搜尋欄 → diff。
    func testTabSkipsCollapsedBriefPanel() throws {
        let (window, _, review) = try enterReview(lastCheck: .failedTestRun())
        let panel = try visibleBriefPanel(in: window)
        review.isBriefVisible = false
        XCTAssertTrue(panel.isHiddenOrHasHiddenAncestor)
        let searchField = try searchField(in: window)
        let diffTable = try diffView(in: window).tableView

        XCTAssertTrue(window.makeFirstResponder(diffTable))
        pressTab(in: window)
        XCTAssertTrue(isFocused(searchField, in: window), "收起時 diff → 搜尋欄")
        window.sendEvent(try key(.tab, modifiers: .shift, in: window))
        XCTAssertTrue(window.firstResponder === diffTable, "收起時 ⇧Tab 搜尋欄 → diff")
    }

    /// 「全部」範圍沒有搜尋欄與檔案清單：Tab 依序停在各檔案區段的 diff，接著走簡報面板，面板最後一個回到第一個區段；⇧Tab 反向。
    func testTabInAllScopeCyclesSectionDiffsAndBriefPanel() throws {
        let (window, sections) = try enterAllScopeReview(lastCheck: .failedTestRun())
        let panel = try visibleBriefPanel(in: window)
        let expected = focusableControls(in: panel)
        XCTAssertFalse(expected.isEmpty)
        XCTAssertTrue(window.makeFirstResponder(sections[0]))

        pressTab(in: window)
        XCTAssertTrue(window.firstResponder === sections[1], "第一個區段 → 第二個區段")
        let visited = tabThroughBriefPanel(in: window)
        XCTAssertEqual(visited, expected, "最後一個區段 → 面板的控制項依序走完")
        XCTAssertTrue(window.firstResponder === sections[0], "面板最後一個 → 回到第一個區段")

        pressTab(shift: true, in: window)
        XCTAssertTrue(window.firstResponder === expected.last, "⇧Tab：第一個區段 → 面板最後一個")
        for _ in 1..<expected.count { pressTab(shift: true, in: window) }
        XCTAssertTrue(window.firstResponder === expected.first, "⇧Tab：走回面板第一個")
        pressTab(shift: true, in: window)
        XCTAssertTrue(window.firstResponder === sections[1], "⇧Tab：面板第一個 → 最後一個區段")
        pressTab(shift: true, in: window)
        XCTAssertTrue(window.firstResponder === sections[0], "⇧Tab：第二個區段 → 第一個區段")
    }

    /// 「全部」範圍、簡報收起：只在各區段的 diff 之間循環。
    func testTabInAllScopeCyclesSectionDiffsWhenBriefCollapsed() throws {
        let (window, sections) = try enterAllScopeReview(lastCheck: .failedTestRun(), briefVisible: false)
        XCTAssertTrue(window.makeFirstResponder(sections[0]))

        pressTab(in: window)
        XCTAssertTrue(window.firstResponder === sections[1])
        pressTab(in: window)
        XCTAssertTrue(window.firstResponder === sections[0], "最後一個區段 → 第一個區段")
        pressTab(shift: true, in: window)
        XCTAssertTrue(window.firstResponder === sections[1], "⇧Tab：第一個區段 → 最後一個區段")
    }

    /// 審閱畫面隱藏時，它的 Tab 循環不能截斷主視窗的 Tab 鏈：離開審閱後 Sidebar 照樣 Tab／⇧Tab 得出去，
    /// 而且不會落到隱藏的審閱畫面裡。
    func testTabLeavesSidebarAfterLeavingReview() throws {
        // 假終端機預設不接受焦點，視窗裡就只剩 Sidebar 能成為 key；換成能取得焦點的 surface，Tab 才有地方去。
        engine.makeFocusView = { FocusableView() }
        let (window, task, _) = try enterReview()
        controller?.toggleReview(nil)
        XCTAssertEqual(tasks.task(task.id)?.state, .working)

        try assertTabLeavesSidebar(in: window)
    }

    /// 上次結束時停在審閱中：視窗第一次顯示（AppKit 第一次排 Tab 順序）時審閱畫面正顯示著，之後才離開審閱
    /// （實際 App 是啟動時 `reconcileOnLaunch` 把任務改回進行中）。Sidebar 照樣 Tab／⇧Tab 得出去。
    func testTabLeavesSidebarWhenReviewWasShownAtFirstDisplay() throws {
        engine.makeFocusView = { FocusableView() }
        let (controller, window, task) = try makeController(taskState: .reviewing)
        window.orderFront(nil)
        XCTAssertFalse(try reviewRoot(in: window).isHiddenOrHasHiddenAncestor, "第一次顯示時審閱畫面在畫面上")
        // App 啟動時 `showWindow` 讓視窗成為 key，AppKit 這時第一次排 Tab 順序；測試行程的視窗成不了 key，
        // `orderFront` 不一定會排，這裡明確做 AppKit 的那一步。
        window.recalculateKeyViewLoop()

        controller.toggleReview(nil)
        XCTAssertEqual(tasks.task(task.id)?.state, .working)

        try assertTabLeavesSidebar(in: window)
    }

    private func assertTabLeavesSidebar(in window: NSWindow, line: UInt = #line) throws {
        let sidebar = try sidebarTable(in: window)
        XCTAssertNotNil(sidebar.nextValidKeyView, "Tab 有下一個", line: line)
        XCTAssertNotNil(sidebar.previousValidKeyView, "⇧Tab 有上一個", line: line)
        for shift in [false, true] {
            XCTAssertTrue(window.makeFirstResponder(sidebar), line: line)
            pressTab(shift: shift, in: window)
            let landed = window.firstResponder as? NSView
            XCTAssertFalse(landed === sidebar, shift ? "⇧Tab 離開 Sidebar" : "Tab 離開 Sidebar", line: line)
            XCTAssertEqual(landed?.isHiddenOrHasHiddenAncestor, false, "落在看得到的 View", line: line)
        }
    }

    func testEscapeFromDiffTableLeavesReview() throws {
        let (window, task, _) = try enterReview()
        let rows = GitDiffLayout.sideBySide(Self.diff)
        let row = try XCTUnwrap(rows.firstIndex { $0.new?.text == "B" })
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: IndexSet(integer: row), clickedSide: nil))
        book.save(ReviewComment(change: GitFileChange(status: .modified, path: "f0.txt", oldPath: nil),
                                anchor: anchor, body: "這裡要處理錯誤"), for: task.id)
        let diffTable = try diffView(in: window).tableView
        XCTAssertTrue(window.makeFirstResponder(diffTable))

        // Esc 要由 key window 轉成 cancelOperation；測試行程不在前景，`window.sendEvent` 送的 Esc 不會轉換
        // （實測狀態仍是審閱中）。比照 R14，從 diff 表格（first responder）沿 responder chain 送出 cancelOperation，
        // 也就是 AppKit 轉換按鍵之後做的那一步。真正按 Esc 列入實機驗收。
        diffTable.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        XCTAssertEqual(tasks.task(task.id)?.state, .working, "Esc 從 diff 沿 responder chain 離開審閱")
        XCTAssertNil(window.attachedSheet, "離開審閱不詢問")
        XCTAssertEqual(book.comments(for: task.id).count, 1, "意見保留")
    }

    /// spec 12.3 C8：進入審閱後全程用鍵盤，↓ 換到第二個檔案、Tab 到 diff、↓ 選一行、Return 留言、輸入、⌘↩ 儲存。
    /// 除了 Tab（見 `pressTab`）與 ⌘↩ 都用 `window.sendEvent`。
    func testCommentWithoutMouseFromEnteringReview() throws {
        let (window, task, review) = try enterReview()
        let diffView = try diffView(in: window)

        window.sendEvent(try key(.down, in: window))
        waitUntil("f1.txt 的 diff 載入") { diffView.commentChange?.path == "f1.txt" && !diffView.rows.isEmpty }
        pressTab(in: window)
        XCTAssertTrue(window.firstResponder === diffView.tableView, "Tab 到 diff")
        window.sendEvent(try key(.down, in: window))
        XCTAssertEqual(diffView.tableView.selectedRowIndexes, IndexSet(integer: 1), "↓ 跳過 hunk 標頭，選到修改行")
        window.sendEvent(try key(.return, in: window))

        let editor = try XCTUnwrap(review.editor, "Return 打開意見編輯框")
        XCTAssertEqual(editor.title, "f1.txt 第 10 行", "鍵盤沒有點在哪一欄，修改行錨定在新版那一側（舊版是「原本第 10 行」）")
        let editorWindow = try XCTUnwrap(editor.view.window, "編輯 popover 顯示出來")
        for character in "改這裡" {
            editorWindow.sendEvent(try key(.character(character), in: editorWindow))
        }
        XCTAssertEqual(editor.text, "改這裡")
        // ⌘↩ 要由 NSApplication 先交給 key window 的 performKeyEquivalent；測試行程沒有 key window，
        // 實測 `editorWindow.sendEvent` 與 `NSApp.sendEvent` 都不會儲存。改由 popover 視窗做 AppKit 的那一步
        // （視窗層級，仍經過「儲存」按鈕自己的 ⌘↩ 判斷）。真正按 ⌘↩ 列入實機驗收。
        XCTAssertTrue(editorWindow.performKeyEquivalent(with: try key(.return, modifiers: .command, in: editorWindow)))

        let comments = book.comments(for: task.id)
        XCTAssertEqual(comments.count, 1, "⌘↩ 存成 1 則意見")
        XCTAssertEqual(comments.first?.path, "f1.txt")
        XCTAssertEqual(comments.first?.anchor.side, .new)
        XCTAssertEqual(comments.first?.body, "改這裡")
        XCTAssertNil(review.editor, "儲存後關閉編輯框")
    }

    // MARK: - 輔助

    private enum Key {
        case tab, `return`, down
        case character(Character)

        var keyCode: UInt16 {
            switch self {
            case .tab: 48
            case .return: 36
            case .down: 125
            case .character: 0
            }
        }

        var characters: String {
            switch self {
            case .tab: "\t"
            case .return: "\r"
            case .down: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
            case .character(let character): String(character)
            }
        }
    }

    /// 切到「全部」範圍進入審閱，等兩個檔案區段的 diff 都載入；回傳視窗與依畫面由上到下排的區段 diff 表格。
    private func enterAllScopeReview(
        lastCheck: TaskCheckRun?, briefVisible: Bool = true
    ) throws -> (NSWindow, [NSTableView]) {
        UserDefaults.standard.set("all", forKey: "SplexGitChangesScope")
        let (window, _, review) = try enterReview(lastCheck: lastCheck, waitsForFileDiff: false)
        review.isBriefVisible = briefVisible
        let root = try reviewRoot(in: window)
        let tables: () -> [NSTableView] = {
            self.descendants(of: GitDiffView.self, in: root)
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.rows.isEmpty }
                .map(\.tableView)
                .sorted { self.isVisuallyBefore($0, $1) }
        }
        waitUntil("兩個區段的 diff 載入") { tables().count == 2 }
        return (window, tables())
    }

    /// 和實際按鍵一樣：⇧Tab 的字元是 backtab（U+0019），方向鍵帶 numericPad 與 function 旗標。
    private func key(_ key: Key, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        var characters = key.characters
        if case .tab = key, modifiers.contains(.shift) { characters = "\u{19}" }
        var flags = modifiers
        if case .down = key { flags.formUnion([.numericPad, .function]) }
        return try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: key.keyCode))
    }

    /// Tab／⇧Tab。測試行程不在前景、視窗不是 key window 時，檔案清單與 diff 表格收到的 Tab 不會移動焦點
    /// （實測 `window.sendEvent`、`window.keyDown(with:)`、`doCommand(by: insertTab:)` 都停在原處）；
    /// 改呼叫 AppKit 處理 Tab 時做的那一步，走的仍是 `GitChangesPane` 串好的 key view loop。真正按 Tab 列入實機驗收。
    private func pressTab(shift: Bool = false, in window: NSWindow) {
        if shift {
            window.selectPreviousKeyView(nil)
        } else {
            window.selectNextKeyView(nil)
        }
    }

    /// 從目前焦點（diff）連按 Tab，回傳依序落在簡報面板裡的 View；離開面板就停（最多 30 次）。
    private func tabThroughBriefPanel(in window: NSWindow) -> [NSView] {
        let panel = try? visibleBriefPanel(in: window)
        var visited: [NSView] = []
        for _ in 0..<30 {
            pressTab(in: window)
            guard let panel, let view = window.firstResponder as? NSView, view.isDescendant(of: panel) else { break }
            visited.append(view)
        }
        return visited
    }

    /// 面板裡此刻能取得焦點的按鈕與輸出文字，依視覺順序（上到下、同一列左到右）。
    private func focusableControls(in panel: NSView) -> [NSView] {
        let buttons: [NSView] = descendants(of: NSButton.self, in: panel)
        let texts: [NSView] = descendants(of: NSTextView.self, in: panel)
        let focusable = (buttons + texts).filter { !$0.isHiddenOrHasHiddenAncestor && $0.canBecomeKeyView }
        return focusable.sorted { isVisuallyBefore($0, $1) }
    }

    private func isVisuallyBefore(_ lhs: NSView, _ rhs: NSView) -> Bool {
        let left = lhs.convert(lhs.bounds, to: nil)
        let right = rhs.convert(rhs.bounds, to: nil)
        if abs(left.maxY - right.maxY) > 1 { return left.maxY > right.maxY }
        return left.minX < right.minX
    }

    private func visibleBriefPanel(in window: NSWindow) throws -> TaskBriefPanel {
        try XCTUnwrap(descendants(of: TaskBriefPanel.self, in: window.contentView).first { !$0.isHiddenOrHasHiddenAncestor },
                      "簡報面板顯示中")
    }

    /// 搜尋欄編輯中時 first responder 是視窗的欄位編輯器，它的 delegate 是搜尋欄。
    private func isFocused(_ field: NSTextField, in window: NSWindow) -> Bool {
        window.firstResponder === field || (window.firstResponder as? NSText)?.delegate === field
    }

    private func reviewRoot(in window: NSWindow) throws -> NSView {
        try XCTUnwrap(descendants(of: NSView.self, in: window.contentView)
            .first { $0.identifier?.rawValue == "TaskReview" && !$0.isHiddenOrHasHiddenAncestor })
    }

    private func diffView(in window: NSWindow) throws -> GitDiffView {
        try XCTUnwrap(descendants(of: GitDiffView.self, in: try reviewRoot(in: window))
            .first { !$0.isHiddenOrHasHiddenAncestor })
    }

    private func fileList(in window: NSWindow) throws -> NSOutlineView {
        try XCTUnwrap(descendants(of: NSOutlineView.self, in: try reviewRoot(in: window))
            .first { !$0.isHiddenOrHasHiddenAncestor })
    }

    private func searchField(in window: NSWindow) throws -> NSSearchField {
        try XCTUnwrap(descendants(of: NSSearchField.self, in: try reviewRoot(in: window))
            .first { !$0.isHiddenOrHasHiddenAncestor })
    }

    private func sidebarTable(in window: NSWindow) throws -> NSTableView {
        try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
    }

    private func reviewController(in root: NSViewController) -> TaskReviewViewController? {
        if let review = root as? TaskReviewViewController { return review }
        return root.children.lazy.compactMap { self.reviewController(in: $0) }.first
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
