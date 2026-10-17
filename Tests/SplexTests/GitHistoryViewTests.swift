import AppKit
import XCTest
@testable import Splex

/// Git 歷史檢視：每個 Workspace 各自記住開關、不影響終端機、停用終端機指令、顯示 repo 內容與錯誤狀態。
/// 使用假引擎與假的 `GitRepository`，不啟動 Shell 也不執行 git。
@MainActor
final class GitHistoryViewTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/other", "/work/plain"].contains($0) })
    }

    private func makeController(_ manager: WorkspaceManager) throws -> (MainWindowController, NSWindow) {
        let controller = MainWindowController(manager: manager, makeGitRepository: { FakeGitRepository(directory: $0) })
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window))
    }

    func testGitHistoryIsRememberedPerWorkspace() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        manager.selectWorkspace(app)
        let (controller, window) = try makeController(manager)

        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isGitHistoryVisible)
        waitUntil("顯示假 repo 的 commit") { visibleTexts(in: window).contains("Feat: 第二個") }

        manager.selectWorkspace(other)
        XCTAssertFalse(controller.isGitHistoryVisible, "另一個 Workspace 仍顯示終端機")
        XCTAssertFalse(visibleTexts(in: window).contains("GIT 歷史"))

        manager.selectWorkspace(app)
        XCTAssertTrue(controller.isGitHistoryVisible, "切回來時還原 Git 歷史")
        XCTAssertEqual(gitHistoryButton(in: window)?.state, .on, "工具列按鈕呈現按下狀態")

        controller.toggleGitHistory(nil)
        XCTAssertFalse(controller.isGitHistoryVisible)
        XCTAssertEqual(gitHistoryButton(in: window)?.state, .off)
    }

    func testTogglingKeepsTerminalSessionsRunningAndDisablesTerminalCommands() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, _) = try makeController(manager)
        let sessionsBefore = engine.createdSessions.count
        XCTAssertGreaterThan(sessionsBefore, 0)

        controller.toggleGitHistory(nil)

        XCTAssertEqual(engine.createdSessions.count, sessionsBefore, "不會開新的終端機")
        XCTAssertTrue(engine.createdSessions.allSatisfy { !$0.isClosed }, "終端機照常執行")
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(MainWindowController.splitRight(_:)))))
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(MainWindowController.closePane(_:)))))
        let toggleItem = menuItem(#selector(MainWindowController.toggleGitHistory(_:)))
        XCTAssertTrue(controller.validateMenuItem(toggleItem))
        XCTAssertEqual(toggleItem.state, .on)

        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.validateMenuItem(menuItem(#selector(MainWindowController.splitRight(_:)))))
    }

    func testShowsCommitDetailForSelectedCommit() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)

        controller.toggleGitHistory(nil)

        waitUntil("Commit 分頁顯示第一筆的完整訊息") {
            visibleTexts(in: window).contains("1. 第一點")
        }
        // 表格的儲存格在下一輪排版才建立，等清單文字出現再檢查。
        waitUntil("commit 清單顯示") { visibleTexts(in: window).contains("Feat: 第一個") }
        let texts = visibleTexts(in: window)
        let headBadge = descendants(of: GitBadgeView.self, in: window.contentView).first { badge in
            descendants(of: NSTextField.self, in: badge).contains { $0.stringValue == "main" }
        }
        XCTAssertNotNil(headBadge, "HEAD 所在分支的標籤")
        XCTAssertFalse(descendants(of: NSImageView.self, in: headBadge).isEmpty, "目前分支的標籤帶 ✓ 圖示")
        XCTAssertTrue(texts.contains("Feat: 第一個"))
    }

    /// Workspace 目錄不是 repo，但作用中的終端機 cd 進了 repo：跟狀態列的 branch 一樣，看終端機所在的目錄。
    func testReadsRepositoryOfActiveTerminalDirectory() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Home", workingDirectory: "/work/plain", linkToProject: false)
        let (controller, window) = try makeController(manager)
        try XCTUnwrap(engine.createdSessions.last).simulateWorkingDirectoryChange("/work/app")

        controller.toggleGitHistory(nil)

        waitUntil("顯示終端機所在 repo 的 commit") { visibleTexts(in: window).contains("Feat: 第二個") }
        XCTAssertFalse(visibleTexts(in: window).contains("這個目錄不是 Git repository。"))
    }

    func testChangesTabShowsFolderTreeAndFiltersBySearch() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }

        let tabs = try XCTUnwrap(descendants(of: NSSegmentedControl.self, in: window.contentView).first { $0.segmentCount == 3 })
        tabs.selectedSegment = 1
        tabs.sendAction(tabs.action, to: tabs.target)
        let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: window.contentView)
            .first { $0.tableColumns.first?.identifier.rawValue == "file" })
        XCTAssertEqual(outline.numberOfRows, 1, "假 repo 的 commit 只改了 c.txt")
        XCTAssertTrue(visibleTexts(in: window).contains("W"), "摘要列有作者")

        let search = try XCTUnwrap(descendants(of: NSSearchField.self, in: window.contentView).first)
        search.stringValue = "nothing"
        search.sendAction(search.action, to: search.target)
        XCTAssertEqual(outline.numberOfRows, 0, "沒有符合的檔案")
        search.stringValue = ""
        search.sendAction(search.action, to: search.target)
        XCTAssertEqual(outline.numberOfRows, 1, "清除搜尋後恢復")
    }

    func testExpandAllLoadsInlineDiffsInCommitTab() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }

        let expandAll = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView).first { $0.title == "Expand All" })
        expandAll.performClick(nil)

        XCTAssertEqual(expandAll.title, "Collapse All")
        waitUntil("內嵌 diff 載入") {
            descendants(of: NSTableView.self, in: window.contentView).contains { table in
                table.tableColumns.first?.identifier.rawValue == "oldNumber" && table.numberOfRows > 0
                    && !table.isHiddenOrHasHiddenAncestor
            }
        }
        expandAll.performClick(nil)
        XCTAssertEqual(expandAll.title, "Expand All", "再按一次全部收合")
    }

    func testDirectoryOutsideRepositoryShowsEmptyState() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Plain", workingDirectory: "/work/plain", linkToProject: false)
        let (controller, window) = try makeController(manager)

        controller.toggleGitHistory(nil)

        waitUntil("顯示不是 repo 的說明") {
            visibleTexts(in: window).contains("這個目錄不是 Git repository。")
        }
        let backButton = descendants(of: NSButton.self, in: window.contentView)
            .first { $0.title == "回到終端機" && !$0.isHiddenOrHasHiddenAncestor }
        backButton?.performClick(nil)
        XCTAssertFalse(controller.isGitHistoryVisible)
    }

    /// 回歸測試：Git 歷史裡被拉伸的元件若 hugging 優先權高於視窗維持大小的 500，
    /// 主視窗會被縮成 Git 畫面的最小尺寸（曾經縮到 537×240）。
    func testShowingGitHistoryKeepsWindowSize() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        window.setContentSize(NSSize(width: 1100, height: 700))
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let expectedSize = window.frame.size

        controller.toggleGitHistory(nil)
        waitUntil("顯示假 repo 的 commit") { visibleTexts(in: window).contains("Feat: 第二個") }
        let tabs = try XCTUnwrap(descendants(of: NSSegmentedControl.self, in: window.contentView).first)
        for index in [1, 2, 0] {
            tabs.selectedSegment = index
            tabs.sendAction(tabs.action, to: tabs.target)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            XCTAssertEqual(window.frame.size, expectedSize, "切到第 \(index) 個分頁後視窗大小不變")
        }
    }

    // MARK: - 輔助

    private func menuItem(_ action: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: action, keyEquivalent: "")
    }

    private func gitHistoryButton(in window: NSWindow) -> NSButton? {
        window.toolbar?.items.first { $0.itemIdentifier == MainWindowController.gitHistoryToolbarItem }?.view as? NSButton
    }

    private func visibleTexts(in window: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: window.contentView)
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

/// 固定內容的 repo：`/work/plain` 不是 repo，其他目錄有兩個 commit。
private struct FakeGitRepository: GitRepository {
    let directory: String

    private static let commits = [
        GitCommit(sha: String(repeating: "b", count: 40), parents: [String(repeating: "a", count: 40)],
                  authorName: "W", authorEmail: "w@x", authorDate: Date(timeIntervalSince1970: 1_760_000_000),
                  decorations: [GitDecoration(name: "main", kind: .localBranch, isHead: true)],
                  subject: "Feat: 第二個"),
        GitCommit(sha: String(repeating: "a", count: 40), parents: [],
                  authorName: "W", authorEmail: "w@x", authorDate: Date(timeIntervalSince1970: 1_759_000_000),
                  decorations: [], subject: "Feat: 第一個"),
    ]

    private func requireRepository() throws {
        if directory == "/work/plain" { throw GitError.notARepository }
    }

    func refs() async throws -> GitRefs {
        try requireRepository()
        return GitRefs(topLevel: directory, head: .branch("main"),
                       branches: [GitBranch(refName: "refs/heads/main", kind: .local)])
    }

    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] {
        try requireRepository()
        return Array(Self.commits.dropFirst(skip).prefix(limit))
    }

    func commitDetail(sha: String) async throws -> GitCommitDetail {
        let commit = try XCTUnwrap(Self.commits.first { $0.sha == sha })
        return GitCommitDetail(
            commit: commit, message: "\(commit.subject)\n\n1. 第一點",
            changes: [GitFileChange(status: .modified, path: "c.txt", oldPath: nil)])
    }

    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff {
        GitDiff(lines: [GitDiffLine(kind: .addition, text: "+y")], isBinary: false, isTruncated: false)
    }

    func tree(sha: String, directory: String) async throws -> [GitTreeEntry] {
        [GitTreeEntry(kind: .file, path: "c.txt")]
    }

    func fileContent(sha: String, path: String) async throws -> GitFileContent {
        .text("a\ny\n")
    }
}
