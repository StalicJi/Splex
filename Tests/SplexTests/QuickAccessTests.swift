import XCTest
@testable import Splex

/// 從 Project／Worktree 開啟（⇧⌘O／⌥⌘O；類別名稱沿用舊的 Quick Access）：解析 git worktree 清單，以及開啟 Workspace 的規則。
@MainActor
final class QuickAccessTests: XCTestCase {
    private var engine = FakeTerminalEngine()

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/app-ui", "/work/other"].contains($0) },
            locateConversation: { _ in nil })
    }

    // MARK: - git worktree list --porcelain

    func testParsesBranchDetachedAndBareWorktrees() {
        let output = """
            worktree /work/app
            HEAD 8115aeb7c7b0d28717fa116ed69a01471fbc538d
            branch refs/heads/main

            worktree /work/app-ui
            HEAD 1234567890abcdef1234567890abcdef12345678
            branch refs/heads/feat/ui

            worktree /work/app-detached
            HEAD abcdef1234567890abcdef1234567890abcdef12
            detached

            worktree /work/app.git
            bare

            """
        XCTAssertEqual(GitWorktree.parse(porcelain: output), [
            GitWorktree(path: "/work/app", branch: "main"),
            GitWorktree(path: "/work/app-ui", branch: "feat/ui"),
            GitWorktree(path: "/work/app-detached", branch: nil),
        ], "bare repository 沒有工作目錄，不列出")
    }

    func testDisplayNameUsesBranchOrShortCommitFallback() {
        XCTAssertEqual(GitWorktree(path: "/work/app-ui", branch: "feat/ui").displayName, "feat/ui")
        XCTAssertEqual(GitWorktree(path: "/work/app-detached", branch: nil).displayName, "app-detached（detached）")
    }

    func testParsingEmptyOutputReturnsNoWorktrees() {
        XCTAssertEqual(GitWorktree.parse(porcelain: ""), [])
    }

    // MARK: - 開啟 Workspace

    func testOpeningDirectorySelectsExistingWorkspace() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let sessionCount = engine.createdSessions.count

        let opened = try manager.openWorkspace(atDirectory: "/work/app/", name: "main")

        XCTAssertEqual(opened, app)
        XCTAssertEqual(manager.selectedWorkspace?.id, app)
        XCTAssertEqual(engine.createdSessions.count, sessionCount, "已有 Workspace 時不新增終端機")
    }

    func testOpeningNewDirectoryCreatesWorkspaceNamedAfterWorktree() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)

        let opened = try manager.openWorkspace(atDirectory: "/work/app-ui", name: "feat/ui")

        XCTAssertEqual(manager.selectedWorkspace?.id, opened)
        XCTAssertEqual(manager.workspace(opened)?.name, "feat/ui")
        XCTAssertEqual(manager.workspace(opened)?.workingDirectory, "/work/app-ui")
        XCTAssertEqual(manager.runningSessionCount(in: opened), 1)
    }

    func testOpeningMissingDirectoryThrows() {
        let manager = makeManager()
        XCTAssertThrowsError(try manager.openWorkspace(atDirectory: "/missing", name: "x"))
    }

    func testOpeningProjectSelectsLinkedWorkspaceOrCreatesOne() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: true)
        let projectID = try XCTUnwrap(manager.workspace(app)?.projectID)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)

        XCTAssertEqual(try manager.openProject(projectID), app)
        XCTAssertEqual(manager.selectedWorkspace?.id, app)

        manager.deleteWorkspace(app)
        let created = try manager.openProject(projectID)
        XCTAssertEqual(manager.workspace(created)?.projectID, projectID, "沒有關聯的 Workspace 時新建並關聯")
        XCTAssertEqual(manager.workspace(created)?.workingDirectory, "/work/app")
        XCTAssertEqual(manager.workspace(created)?.name, "app")
    }

    func testProjectsAreListedByName() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "O", workingDirectory: "/work/other", linkToProject: true)
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/app", linkToProject: true)
        XCTAssertEqual(manager.projects.map(\.name), ["app", "other"])
    }
}
