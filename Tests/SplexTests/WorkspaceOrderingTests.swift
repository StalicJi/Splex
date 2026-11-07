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

    func testGroupNeedsTwoMembers() {
        let single = [member("g1"), workspace("x")]
        XCTAssertTrue(WorkspaceOrdering.groups(workspaces: single, projects: [projectA]).isEmpty)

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

    func testTaskWorktreeIsNotMember() {
        let task = workspace("t", dir: "/a/l1-ems.worktrees/x", project: projectA)
        XCTAssertFalse(WorkspaceOrdering.isMember(task, of: projectA))
    }

    func testSubdirectoryIsMember() {
        let sub = workspace("s", dir: "/a/l1-ems/sub", project: projectA)
        XCTAssertTrue(WorkspaceOrdering.isMember(sub, of: projectA))
    }

    func testDifferentProjectIDIsNotMemberEvenInsideRoot() {
        let other = ProjectModel(id: ProjectID(), name: "other", rootDirectory: "/a/other")
        XCTAssertFalse(WorkspaceOrdering.isMember(workspace("s", dir: "/a/l1-ems", project: other), of: projectA))
    }

    func testMembershipUsesPathComponentsNotStringPrefix() throws {
        XCTAssertFalse(WorkspaceOrdering.isMember(workspace("p", dir: "/a/l1-ems2", project: projectA), of: projectA))
        XCTAssertTrue(WorkspaceOrdering.isMember(workspace("p", dir: "/a/l1-ems/", project: projectA), of: projectA))

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceOrderingTests-\(UUID().uuidString)")
        let real = temp.appendingPathComponent("real")
        let link = temp.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: temp) }

        let project = ProjectModel(id: ProjectID(), name: "real", rootDirectory: real.path)
        XCTAssertTrue(WorkspaceOrdering.isMember(workspace("l", dir: link.path, project: project), of: project))
    }

    func testNormalizedPullsMembersToFirstMemberKeepingOthersInOrder() {
        let (g1, g2, g3) = (member("g1"), member("g2"), member("g3"))
        let (x, y) = (workspace("x"), workspace("y"))
        let result = WorkspaceOrdering.normalized([g1, x, g2, y, g3], projects: [projectA])
        XCTAssertEqual(names(result), ["g1", "g2", "g3", "x", "y"])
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
