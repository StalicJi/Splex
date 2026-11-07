import XCTest
@testable import Splex

final class SidebarLayoutTests: XCTestCase {
    private let project = ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a/l1-ems")
    private let otherProject = ProjectModel(id: ProjectID(), name: "web", rootDirectory: "/a/web")

    private func workspace(_ name: String, in project: ProjectModel? = nil) -> WorkspaceModel {
        WorkspaceModel(
            id: WorkspaceID(), name: name, projectID: project?.id,
            workingDirectory: project?.rootDirectory ?? "/tmp/\(name)",
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }

    /// 兩個獨立 Workspace 後接五個成員：編號 1、2 為獨立，成員為 3...7。
    private func makeFiveMemberFixture() -> (workspaces: [WorkspaceModel], members: [WorkspaceModel]) {
        let members = (1...5).map { workspace("m\($0)", in: project) }
        return ([workspace("s1"), workspace("s2")] + members, members)
    }

    private func entries(
        _ workspaces: [WorkspaceModel], collapsed: Set<ProjectID> = [], selected: WorkspaceID? = nil,
        status: [WorkspaceID: SessionStatus] = [:]
    ) -> [SidebarEntry] {
        SidebarLayout.entries(
            workspaces: workspaces, projects: [project, otherProject], collapsed: collapsed,
            selected: selected, status: { status[$0] })
    }

    private func group(in entries: [SidebarEntry]) -> SidebarGroup {
        for case .group(let group) in entries { return group }
        fatalError("沒有群組列")
    }

    private func visibleWorkspaceIDs(_ entries: [SidebarEntry]) -> [WorkspaceID] {
        entries.compactMap { if case .workspace(let id, _, _) = $0 { id } else { nil } }
    }

    func testExpandedGroupListsAllMembersWithNoStatus() {
        let (workspaces, members) = makeFiveMemberFixture()
        let result = entries(workspaces, status: [members[0].id: .running])
        let group = group(in: result)
        XCTAssertNil(group.hiddenStatus)
        XCTAssertFalse(group.isCollapsed)
        XCTAssertEqual(group.memberCount, 5)
        XCTAssertEqual(group.name, "l1-ems")
        XCTAssertEqual(group.firstMember, members[0].id)
        XCTAssertEqual(group.shortcutRange, 3...7)
        XCTAssertEqual(visibleWorkspaceIDs(result), workspaces.map(\.id))
        XCTAssertEqual(result.count, 8)
    }

    func testCollapsedKeepsSelectedAndWaitingAndFailedMembers() {
        let (workspaces, members) = makeFiveMemberFixture()
        let result = entries(
            workspaces, collapsed: [project.id], selected: members[3].id,
            status: [members[1].id: .waiting, members[4].id: .failed, members[2].id: .running])
        XCTAssertEqual(
            visibleWorkspaceIDs(result),
            [workspaces[0].id, workspaces[1].id, members[1].id, members[3].id, members[4].id])
        XCTAssertTrue(group(in: result).isCollapsed)
    }

    func testHiddenStatusSummarizesOnlyHiddenMembers() {
        let (workspaces, members) = makeFiveMemberFixture()
        let result = entries(
            workspaces, collapsed: [project.id], selected: members[0].id,
            status: [members[0].id: .waiting, members[1].id: .running, members[2].id: .idle])
        // m1 被選取而留下；隱藏的 m2、m3 有 RUN 與 IDLE。
        XCTAssertEqual(group(in: result).hiddenStatus, .running)
    }

    func testHiddenStatusIsNilWhenNothingIsHidden() {
        let (workspaces, members) = makeFiveMemberFixture()
        let status = Dictionary(uniqueKeysWithValues: members.map { ($0.id, SessionStatus.waiting) })
        XCTAssertNil(group(in: entries(workspaces, collapsed: [project.id], status: status)).hiddenStatus)
    }

    func testShortcutsDoNotChangeWhenCollapsed() {
        let (workspaces, members) = makeFiveMemberFixture()
        let status = [members[1].id: SessionStatus.waiting, members[3].id: .failed]
        func shortcuts(_ entries: [SidebarEntry]) -> [WorkspaceID: Int] {
            var result: [WorkspaceID: Int] = [:]
            for case .workspace(let id, _, let shortcut?) in entries { result[id] = shortcut }
            return result
        }
        let expanded = shortcuts(entries(workspaces, status: status))
        let collapsed = shortcuts(entries(workspaces, collapsed: [project.id], status: status))
        XCTAssertEqual(collapsed[members[1].id], 4)
        XCTAssertEqual(collapsed[members[3].id], 6)
        for (id, shortcut) in collapsed { XCTAssertEqual(expanded[id], shortcut) }
        XCTAssertEqual(group(in: entries(workspaces, collapsed: [project.id])).shortcutRange, 3...7)
    }

    func testShortcutRangeExcludesMembersBeyondNine() {
        let leading = (1...7).map { workspace("s\($0)") }
        let members = (1...4).map { workspace("m\($0)", in: project) }
        let result = entries(leading + members)
        XCTAssertEqual(group(in: result).shortcutRange, 8...9)
        let shortcuts = result.compactMap { entry -> Int?? in
            if case .workspace(_, _, let shortcut) = entry { return .some(shortcut) } else { return nil }
        }
        XCTAssertEqual(shortcuts, [1, 2, 3, 4, 5, 6, 7, 8, 9, nil, nil])

        let allBeyond = (1...9).map { workspace("s\($0)") } + members
        XCTAssertNil(group(in: entries(allBeyond)).shortcutRange)
    }

    func testWaitingCountForSpokenLabel() {
        let (workspaces, members) = makeFiveMemberFixture()
        let status = [members[0].id: SessionStatus.waiting, members[4].id: .waiting, members[2].id: .failed]
        XCTAssertEqual(group(in: entries(workspaces, collapsed: [project.id], status: status)).waitingCount, 2)
    }

    func testWorkspaceEntryCarriesGroupID() {
        let (workspaces, members) = makeFiveMemberFixture()
        let result = entries(workspaces)
        XCTAssertEqual(result[0], .workspace(workspaces[0].id, group: nil, shortcut: 1))
        XCTAssertEqual(result[3], .workspace(members[0].id, group: project.id, shortcut: 3))
    }

    // 版面：0 s1, 1 群組列, 2 m1, 3 m2, 4 m3, 5 s2
    private func makeDropFixture() -> (workspaces: [WorkspaceModel], entries: [SidebarEntry]) {
        let members = (1...3).map { workspace("m\($0)", in: project) }
        let workspaces = [workspace("s1")] + members + [workspace("s2")]
        return (workspaces, entries(workspaces))
    }

    func testDropMemberOnlyInsideOwnGroup() {
        let (workspaces, entries) = makeDropFixture()
        let drag = SidebarDrag.workspace(workspaces[1].id)
        XCTAssertNil(SidebarLayout.drop(proposedRow: 0, dragging: drag, entries: entries, workspaces: workspaces))
        XCTAssertNil(SidebarLayout.drop(proposedRow: 1, dragging: drag, entries: entries, workspaces: workspaces))
        XCTAssertNil(SidebarLayout.drop(proposedRow: 6, dragging: drag, entries: entries, workspaces: workspaces))
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 4, dragging: drag, entries: entries, workspaces: workspaces),
            SidebarDrop(row: 4, before: workspaces[3].id))
        // 群組尾端：before 是群組後的下一個 Workspace。
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 5, dragging: drag, entries: entries, workspaces: workspaces),
            SidebarDrop(row: 5, before: workspaces[4].id))
    }

    func testDropOnItselfNeverReturnsDraggedIDAsBefore() {
        let (workspaces, entries) = makeDropFixture()
        let drag = SidebarDrag.workspace(workspaces[1].id)
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 2, dragging: drag, entries: entries, workspaces: workspaces),
            SidebarDrop(row: 2, before: workspaces[2].id))
    }

    func testDropOutsiderIntoGroupRetargetsAboveOrBelow() {
        let (workspaces, entries) = makeDropFixture()
        let drag = SidebarDrag.workspace(workspaces[0].id)
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 3, dragging: drag, entries: entries, workspaces: workspaces),
            SidebarDrop(row: 1, before: workspaces[1].id))
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 4, dragging: drag, entries: entries, workspaces: workspaces),
            SidebarDrop(row: 5, before: workspaces[4].id))
    }

    func testDropGroupIntoOwnRangeIsRejected() {
        let (workspaces, entries) = makeDropFixture()
        let drag = SidebarDrag.group(project.id)
        for row in 1...5 {
            XCTAssertNil(SidebarLayout.drop(proposedRow: row, dragging: drag, entries: entries, workspaces: workspaces))
        }
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 0, dragging: drag, entries: entries, workspaces: workspaces),
            SidebarDrop(row: 0, before: workspaces[0].id))
    }

    func testDropAtEndHasNilBefore() {
        let (workspaces, entries) = makeDropFixture()
        XCTAssertEqual(
            SidebarLayout.drop(
                proposedRow: entries.count, dragging: .workspace(workspaces[0].id),
                entries: entries, workspaces: workspaces),
            SidebarDrop(row: entries.count, before: nil))
        XCTAssertEqual(
            SidebarLayout.drop(
                proposedRow: entries.count, dragging: .group(project.id),
                entries: entries, workspaces: workspaces),
            SidebarDrop(row: entries.count, before: nil))
    }

    func testDropBeforeCollapsedGroupUsesFirstMember() {
        let members = (1...3).map { workspace("m\($0)", in: project) }
        let workspaces = [workspace("s1")] + members + [workspace("s2")]
        let collapsed = entries(workspaces, collapsed: [project.id])
        // 0 s1, 1 群組列, 2 s2
        XCTAssertEqual(
            SidebarLayout.drop(
                proposedRow: 1, dragging: .workspace(workspaces[4].id), entries: collapsed, workspaces: workspaces),
            SidebarDrop(row: 1, before: members[0].id))
    }
}
