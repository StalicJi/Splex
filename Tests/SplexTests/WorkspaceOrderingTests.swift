import XCTest
@testable import Splex

final class WorkspaceOrderingTests: XCTestCase {
    private let projectA = ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a/l1-ems")

    private func workspace(_ name: String, dir: String? = nil, project: ProjectModel? = nil) -> WorkspaceModel {
        WorkspaceModel(
            id: WorkspaceID(), name: name, projectID: project?.id,
            workingDirectory: dir ?? project?.rootDirectory ?? "/tmp/\(name)",
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }

    private func member(_ name: String) -> WorkspaceModel { workspace(name, project: projectA) }

    private func names(_ workspaces: [WorkspaceModel]) -> [String] { workspaces.map(\.name) }

    func testSingleWorkspaceFormsGroup() {
        let single = [member("g1"), workspace("x")]
        XCTAssertEqual(WorkspaceOrdering.groups(workspaces: single, projects: [projectA]), [projectA.id: [single[0].id]])

        let pair = [member("g1"), workspace("x"), member("g2")]
        XCTAssertEqual(
            WorkspaceOrdering.groups(workspaces: pair, projects: [projectA]),
            [projectA.id: [pair[0].id, pair[2].id]])
    }

    func testWorkspaceWithoutProjectOrUnknownProjectIsNotGrouped() {
        let orphanProject = ProjectModel(id: ProjectID(), name: "gone", rootDirectory: "/a/gone")
        let workspaces = [
            workspace("n1"), workspace("n2"),
            workspace("u1", project: orphanProject), workspace("u2", project: orphanProject),
        ]
        XCTAssertTrue(WorkspaceOrdering.groups(workspaces: workspaces, projects: [projectA]).isEmpty)
    }

    func testProjectScopeContainsTaskWorktree() {
        let task = workspace("t", dir: "/a/l1-ems.worktrees/x", project: projectA)
        XCTAssertTrue(WorkspaceOrdering.contains(task.workingDirectory, in: projectA))
        XCTAssertTrue(WorkspaceOrdering.isTaskWorktree(task, of: projectA))
        XCTAssertFalse(WorkspaceOrdering.isTaskWorktree(member("g"), of: projectA))
    }

    func testProjectScopeExcludesWorktreeFolderItselfAndOtherRepositories() {
        XCTAssertFalse(WorkspaceOrdering.contains("/a/l1-ems.worktrees", in: projectA))
        XCTAssertFalse(WorkspaceOrdering.contains("/a/l1-ems2.worktrees/x", in: projectA))
        XCTAssertFalse(WorkspaceOrdering.contains("/b/l1-ems.worktrees/x", in: projectA))
        let unlinked = workspace("w", dir: "/a/l1-ems.worktrees/x")
        XCTAssertFalse(
            WorkspaceOrdering.groups(workspaces: [unlinked, member("g1"), member("g2")], projects: [projectA])
                .values.flatMap { $0 }.contains(unlinked.id))
    }

    func testTaskJoinsGroupInDocumentOrder() {
        let g1 = member("g1")
        let task = workspace("t", dir: "/a/l1-ems.worktrees/x", project: projectA)
        let result = WorkspaceOrdering.normalized([g1, workspace("x"), task], projects: [projectA])
        XCTAssertEqual(names(result), ["g1", "t", "x"])
        XCTAssertEqual(WorkspaceOrdering.groups(workspaces: result, projects: [projectA]), [projectA.id: [g1.id, task.id]])
    }

    /// 任務不佔 ⌘ 編號（使用者 2026-11-16 決定），開任務、結束任務都不會推動其他 Workspace 的編號。
    func testShortcutOrderSkipsTaskWorktrees() {
        let (s, g1, g2) = (workspace("s"), member("g1"), member("g2"))
        let task = workspace("t", dir: "/a/l1-ems.worktrees/x", project: projectA)
        let after = workspace("after")
        let order = WorkspaceOrdering.shortcutOrder(workspaces: [s, g1, g2, task, after], projects: [projectA])
        XCTAssertEqual(order, [s.id, g1.id, g2.id, after.id])
    }

    /// 沒有 Project 的任務（repo 沒有對應的 Project）認不出是任務，照舊佔編號。
    func testWorktreeWithoutProjectKeepsShortcut() {
        let orphan = workspace("t", dir: "/a/l1-ems.worktrees/x")
        XCTAssertEqual(WorkspaceOrdering.shortcutOrder(workspaces: [orphan], projects: [projectA]), [orphan.id])
    }

    func testProjectScopeContainsSubdirectory() {
        let sub = workspace("s", dir: "/a/l1-ems/sub", project: projectA)
        XCTAssertTrue(WorkspaceOrdering.contains(sub.workingDirectory, in: projectA))
    }

    func testWorkspaceGroupsUnderLinkedProjectEvenInsideOtherRoot() {
        let other = ProjectModel(id: ProjectID(), name: "other", rootDirectory: "/a/other")
        let linked = workspace("s", dir: "/a/l1-ems", project: other)
        XCTAssertEqual(
            WorkspaceOrdering.groups(workspaces: [linked], projects: [projectA, other]),
            [other.id: [linked.id]])
    }

    func testProjectScopeUsesPathComponentsAndResolvesSymlinks() throws {
        XCTAssertFalse(WorkspaceOrdering.contains("/a/l1-ems2", in: projectA))
        XCTAssertTrue(WorkspaceOrdering.contains("/a/l1-ems/", in: projectA))

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceOrderingTests-\(UUID().uuidString)")
        let real = temp.appendingPathComponent("real")
        let link = temp.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: temp) }

        let project = ProjectModel(id: ProjectID(), name: "real", rootDirectory: real.path)
        XCTAssertTrue(WorkspaceOrdering.contains(link.path, in: project))
    }

    func testGroupIncludesOnlyLinkedWorkspacesInDocumentOrderRegardlessOfDirectory() {
        let other = ProjectModel(id: ProjectID(), name: "B", rootDirectory: "/a/b")
        let inside = member("A1")
        let outside = workspace("A外", dir: "/outside", project: projectA)
        let unlinked = workspace("X", dir: projectA.rootDirectory)
        let otherRoot = workspace("A在B", dir: other.rootDirectory, project: projectA)
        let subdirectory = workspace("A2", dir: "/a/l1-ems/sub", project: projectA)

        XCTAssertEqual(
            WorkspaceOrdering.groups(
                workspaces: [inside, outside, unlinked, otherRoot, subdirectory], projects: [projectA, other]),
            [projectA.id: [inside.id, outside.id, otherRoot.id, subdirectory.id]])
    }

    func testNormalizedPullsMembersToFirstMemberKeepingOthersInOrder() {
        let (g1, g2, g3) = (member("g1"), member("g2"), member("g3"))
        let (x, y) = (workspace("x"), workspace("y"))
        let result = WorkspaceOrdering.normalized([g1, x, g2, y, g3], projects: [projectA])
        XCTAssertEqual(names(result), ["g1", "g2", "g3", "x", "y"])
    }

    func testSymlinkedWorktreeParentCountsForProjectScopeAndShortcuts() throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = temp.appendingPathComponent("repo")
        let storage = temp.appendingPathComponent("storage")
        let worktrees = temp.appendingPathComponent("repo.worktrees")
        let branch = storage.appendingPathComponent("branch")
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temp) }
        try files.createDirectory(at: branch, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: worktrees, withDestinationURL: storage)
        let project = ProjectModel(id: ProjectID(), name: "repo", rootDirectory: repo.path)
        let task = workspace("t", dir: worktrees.appendingPathComponent("branch").path, project: project)

        XCTAssertTrue(WorkspaceOrdering.contains(task.workingDirectory, in: project))
        XCTAssertEqual(WorkspaceOrdering.shortcutOrder(workspaces: [task], projects: [project]), [])

        try files.removeItem(at: branch)
        XCTAssertTrue(WorkspaceOrdering.contains(task.workingDirectory, in: project), "仍能辨識已刪除的 worktree")
    }

    func testNormalizedLeavesAlreadyAdjacentDocumentUnchanged() {
        let document = [workspace("a"), member("g1"), member("g2"), workspace("b"), member("g3")]
        let otherProject = ProjectModel(id: ProjectID(), name: "o", rootDirectory: "/a/o")
        let lonely = [document[0], workspace("c", project: otherProject), document[3]]
        XCTAssertEqual(WorkspaceOrdering.normalized(lonely, projects: [projectA, otherProject]), lonely)

        let adjacent = [workspace("a"), member("g1"), member("g2"), workspace("b")]
        XCTAssertEqual(WorkspaceOrdering.normalized(adjacent, projects: [projectA]), adjacent)
    }

    func testJoiningMovesExistingWorkspaceToEndOfGroup() {
        let x = workspace("x", dir: "/a/l1-ems/x", project: projectA)
        let (y, g1, g2) = (workspace("y"), member("g1"), member("g2"))
        let result = WorkspaceOrdering.joining(x.id, in: [x, y, g1, g2], projects: [projectA])
        XCTAssertEqual(names(result), ["y", "g1", "g2", "x"])
    }

    func testJoiningWithoutOtherMembersLeavesOrderUnchanged() {
        let (x, y) = (member("x"), workspace("y"))
        XCTAssertEqual(WorkspaceOrdering.joining(x.id, in: [x, y], projects: [projectA]), [x, y])
    }

    func testMovingBlockUpDownAndToEnd() {
        let (a, g1, g2, b) = (workspace("a"), member("g1"), member("g2"), workspace("b"))
        let document = [a, g1, g2, b]
        XCTAssertEqual(names(WorkspaceOrdering.moving(block: [g1.id, g2.id], before: nil, in: document)), ["a", "b", "g1", "g2"])
        XCTAssertEqual(names(WorkspaceOrdering.moving(block: [g1.id, g2.id], before: a.id, in: document)), ["g1", "g2", "a", "b"])
        XCTAssertEqual(names(WorkspaceOrdering.moving(block: [g1.id, g2.id], before: b.id, in: document)), ["a", "g1", "g2", "b"])
    }
}
