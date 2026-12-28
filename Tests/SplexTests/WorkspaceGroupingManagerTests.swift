import XCTest
@testable import Splex

/// 驗證 Manager 在建立、關聯、改目錄、刪除、載入時，都讓同一個 Project 的成員在文件裡相鄰，並記住收合狀態。
@MainActor
final class WorkspaceGroupingManagerTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let project = ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a/l1-ems")

    private func makeManager(
        workspaces: [WorkspaceModel] = [], collapsed: Set<ProjectID>? = nil
    ) -> WorkspaceManager {
        var document = WorkspaceDocument()
        document.projects = [project]
        document.workspaces = workspaces
        document.collapsedProjectIDs = collapsed
        return WorkspaceManager(
            document: document,
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
    }

    private func model(_ name: String, inProject: Bool = true, directory: String? = nil) -> WorkspaceModel {
        WorkspaceModel(
            id: WorkspaceID(), name: name, projectID: inProject ? project.id : nil,
            workingDirectory: directory ?? (inProject ? project.rootDirectory : "/tmp/\(name)"),
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }

    private func names(_ manager: WorkspaceManager) -> [String] { manager.workspaces.map(\.name) }

    @discardableResult
    private func addMember(_ manager: WorkspaceManager, _ name: String) throws -> WorkspaceID {
        try manager.createWorkspace(
            name: name, workingDirectory: project.rootDirectory, linkToProject: false, select: false,
            projectID: project.id)
    }

    func testOldDocumentWithoutCollapsedFieldDecodes() throws {
        let data = try JSONEncoder().encode(WorkspaceDocument())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "collapsedProjectIDs")
        let old = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(WorkspaceDocument.self, from: old)

        XCTAssertNil(decoded.collapsedProjectIDs)
        XCTAssertFalse(makeManager().isGroupCollapsed(project.id))
    }

    func testNewMemberGoesToEndOfGroupAndShiftsLaterNumbers() throws {
        let manager = makeManager(workspaces: [model("g1"), model("g2"), model("x", inProject: false)])

        try addMember(manager, "g3")

        XCTAssertEqual(names(manager), ["g1", "g2", "g3", "x"])
    }

    /// 任務收進群組最後，但不佔 ⌘ 編號，所以群組後面的 `x` 仍是 ⌘3。
    func testTaskWorkspaceJoinsEndOfGroupWithoutShiftingNumbers() throws {
        let manager = makeManager(workspaces: [model("g1"), model("g2"), model("x", inProject: false)])

        let id = try manager.createWorkspace(
            name: "t", workingDirectory: "/a/l1-ems.worktrees/t", linkToProject: false, select: false,
            projectID: project.id)

        XCTAssertEqual(names(manager), ["g1", "g2", "t", "x"])
        XCTAssertEqual(manager.groupID(of: id), project.id)
        manager.selectWorkspace(atIndex: 2)
        XCTAssertEqual(manager.selectedWorkspace?.name, "x")
        XCTAssertTrue(manager.hasWorkspace(atIndex: 2))
        XCTAssertFalse(manager.hasWorkspace(atIndex: 3))
    }

    func testLinkingExistingWorkspaceJoinsGroup() {
        let x = model("x", directory: "/a/l1-ems")
        let manager = makeManager(workspaces: [
            WorkspaceModel(
                id: x.id, name: "x", projectID: nil, workingDirectory: "/a/l1-ems",
                createdAt: x.createdAt, updatedAt: x.updatedAt),
            model("y", inProject: false), model("g1"), model("g2"),
        ])

        manager.linkWorkspace(x.id, toProject: project.id)

        XCTAssertEqual(names(manager), ["y", "g1", "g2", "x"])
        XCTAssertEqual(manager.groupID(of: x.id), project.id)
    }

    func testUnlinkingMiddleMemberKeepsGroupAdjacent() throws {
        let g1 = model("g1"), g2 = model("g2"), g3 = model("g3")
        let manager = makeManager(workspaces: [g1, g2, g3, model("x", inProject: false)])
        var draft = try XCTUnwrap(manager.settingsDraft(for: g2.id))
        draft.project = nil

        try manager.applySettings(draft, to: g2.id)

        let order = names(manager)
        let g1Index = try XCTUnwrap(order.firstIndex(of: "g1"))
        let g3Index = try XCTUnwrap(order.firstIndex(of: "g3"))
        XCTAssertEqual(abs(g1Index - g3Index), 1)
        XCTAssertNil(manager.groupID(of: g2.id))
    }

    func testChangingDirectoryOutOfProjectLeavesGroup() throws {
        let g1 = model("g1"), g2 = model("g2"), g3 = model("g3")
        let manager = makeManager(workspaces: [g1, g2, g3])
        var draft = try XCTUnwrap(manager.settingsDraft(for: g2.id))
        draft.workingDirectory = "/elsewhere"

        try manager.applySettings(draft, to: g2.id)

        XCTAssertNil(manager.groupID(of: g2.id))
        XCTAssertEqual(manager.groupID(of: g1.id), project.id)
        XCTAssertEqual(manager.groupID(of: g3.id), project.id)
        let order = names(manager)
        XCTAssertEqual(abs(try XCTUnwrap(order.firstIndex(of: "g1")) - XCTUnwrap(order.firstIndex(of: "g3"))), 1)
    }

    func testEditingMemberSettingsKeepsOrder() throws {
        let g1 = model("g1"), g2 = model("g2"), g3 = model("g3")
        let manager = makeManager(workspaces: [g1, g2, g3])
        var draft = try XCTUnwrap(manager.settingsDraft(for: g1.id))
        draft.name = "renamed"

        try manager.applySettings(draft, to: g1.id)
        XCTAssertEqual(names(manager), ["renamed", "g2", "g3"])

        draft.workingDirectory = "/a/l1-ems/sub"
        try manager.applySettings(draft, to: g1.id)
        XCTAssertEqual(names(manager), ["renamed", "g2", "g3"])
    }

    func testChangingDirectoryIntoProjectJoinsGroup() throws {
        let outside = model("o", inProject: true, directory: "/elsewhere")
        let manager = makeManager(workspaces: [outside, model("x", inProject: false), model("g1"), model("g2")])
        var draft = try XCTUnwrap(manager.settingsDraft(for: outside.id))
        draft.workingDirectory = "/a/l1-ems/sub"

        try manager.applySettings(draft, to: outside.id)

        XCTAssertEqual(names(manager), ["x", "g1", "g2", "o"])
    }

    func testRelinkingToAnotherCollapsedGroupJoinsAtItsEnd() throws {
        let other = ProjectModel(id: ProjectID(), name: "B", rootDirectory: "/a/b")
        var b1 = model("B1", directory: other.rootDirectory)
        b1.projectID = other.id
        var b2 = model("B2", directory: other.rootDirectory)
        b2.projectID = other.id
        let moving = model("W")
        var document = WorkspaceDocument()
        document.projects = [project, other]
        document.workspaces = [model("A1"), moving, model("X", inProject: false), b1, b2]
        document.collapsedProjectIDs = [project.id, other.id]
        let manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })

        var draft = try XCTUnwrap(manager.settingsDraft(for: moving.id))
        draft.workingDirectory = other.rootDirectory
        draft.relinkTarget = .existing(other.id)
        draft.project = ProjectSettingsDraft(name: "B", environment: [:])
        try manager.applySettings(draft, to: moving.id)

        XCTAssertEqual(names(manager), ["A1", "X", "B1", "B2", "W"])
        XCTAssertNil(manager.groupID(of: document.workspaces[0].id))
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertTrue(manager.isGroupCollapsed(other.id))
    }

    func testLoadNormalizesAndKeepsAdjacentOrder() {
        let scattered = makeManager(workspaces: [model("g1"), model("x", inProject: false), model("g2")])
        XCTAssertEqual(names(scattered), ["g1", "g2", "x"])

        let adjacent = makeManager(workspaces: [model("x", inProject: false), model("g1"), model("g2"), model("y", inProject: false)])
        XCTAssertEqual(names(adjacent), ["x", "g1", "g2", "y"])
    }

    func testCollapsedStateClearedWhenGroupDissolves() {
        let g1 = model("g1"), g2 = model("g2")
        let manager = makeManager(workspaces: [g1, g2])
        manager.setGroupCollapsed(project.id, true)
        XCTAssertTrue(manager.isGroupCollapsed(project.id))

        manager.deleteWorkspace(g2.id)

        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertNil(manager.document.collapsedProjectIDs)

        let loaded = makeManager(workspaces: [model("only")], collapsed: [project.id])
        XCTAssertFalse(loaded.isGroupCollapsed(project.id))
        XCTAssertNil(loaded.document.collapsedProjectIDs)
    }

    func testSettingCollapsedPersistsThroughChangeNotification() {
        let manager = makeManager(workspaces: [model("g1"), model("g2")])
        var changes: [WorkspaceChange] = []
        manager.onChange = { changes.append($0) }

        manager.setGroupCollapsed(project.id, true)
        manager.setGroupCollapsed(project.id, true)

        XCTAssertEqual(changes, [.list])
        manager.setGroupCollapsed(project.id, false)
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
    }

    func testSelectingHiddenMemberKeepsGroupCollapsed() throws {
        let manager = makeManager(workspaces: [model("x", inProject: false)])
        let g1 = try addMember(manager, "g1")
        let g2 = try addMember(manager, "g2")
        manager.selectWorkspace(g1)
        manager.setGroupCollapsed(project.id, true)

        manager.selectWorkspace(atIndex: manager.workspaces.firstIndex { $0.id == g2 }!)
        XCTAssertEqual(manager.selectedWorkspace?.id, g2)
        XCTAssertTrue(manager.isGroupCollapsed(project.id))

        manager.selectAdjacentWorkspace(offset: -1)
        XCTAssertEqual(manager.selectedWorkspace?.id, g1)
        XCTAssertTrue(manager.isGroupCollapsed(project.id))

        let sessionID = try XCTUnwrap(manager.workspace(g2)?.sessions.keys.first)
        XCTAssertTrue(manager.revealSession(sessionID))
        XCTAssertEqual(manager.selectedWorkspace?.id, g2)
        XCTAssertTrue(manager.isGroupCollapsed(project.id))
    }

    func testMoveWorkspaceToStillTakesDocumentIndex() {
        let a = model("a", inProject: false), b = model("b", inProject: false), c = model("c", inProject: false)
        let manager = makeManager(workspaces: [a, b, c])

        manager.moveWorkspace(a.id, to: 3)
        XCTAssertEqual(names(manager), ["b", "c", "a"])

        manager.moveWorkspace(a.id, to: 0)
        XCTAssertEqual(names(manager), ["a", "b", "c"])
    }

    func testMoveWorkspacesMovesBlockBeforeTarget() {
        let g1 = model("g1"), g2 = model("g2")
        let x = model("x", inProject: false), y = model("y", inProject: false)
        let manager = makeManager(workspaces: [g1, g2, x, y])

        manager.moveWorkspaces([g1.id, g2.id], before: nil)
        XCTAssertEqual(names(manager), ["x", "y", "g1", "g2"])

        manager.moveWorkspaces([g1.id, g2.id], before: y.id)
        XCTAssertEqual(names(manager), ["x", "g1", "g2", "y"])
    }

    func testMoveWorkspacesBeforeMemberOfBlockDoesNothing() {
        let g1 = model("g1"), g2 = model("g2"), x = model("x", inProject: false)
        let manager = makeManager(workspaces: [g1, g2, x])
        var changes: [WorkspaceChange] = []
        manager.onChange = { changes.append($0) }

        manager.moveWorkspaces([g1.id, g2.id], before: g2.id)

        XCTAssertEqual(names(manager), ["g1", "g2", "x"])
        XCTAssertTrue(changes.isEmpty)
    }
}
