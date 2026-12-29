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
        _ workspaces: [WorkspaceModel], collapsed: Set<ProjectID> = [], status: [WorkspaceID: SessionStatus] = [:]
    ) -> [SidebarEntry] {
        SidebarLayout.entries(
            workspaces: workspaces, projects: [project, otherProject], collapsed: collapsed, status: { status[$0] })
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
        XCTAssertNil(group.collapsedStatus, "展開時群組列不顯示狀態")
        XCTAssertFalse(group.isCollapsed)
        XCTAssertEqual(group.memberCount, 5)
        XCTAssertEqual(group.name, "l1-ems")
        XCTAssertEqual(group.firstMember, members[0].id)
        XCTAssertEqual(visibleWorkspaceIDs(result), workspaces.map(\.id))
        XCTAssertEqual(result.count, 8)
    }

    /// 收合就整組收起：成員和它們的 SSH 列一律不輸出，WAIT、FAIL 的成員也一樣（選取與否不影響版面）。
    func testCollapsedGroupHidesEveryMemberEvenWaitingOrFailed() {
        let (workspaces, members) = makeFiveMemberFixture()
        let result = entries(
            workspaces, collapsed: [project.id],
            status: [members[1].id: .waiting, members[4].id: .failed, members[2].id: .running])
        XCTAssertEqual(visibleWorkspaceIDs(result), [workspaces[0].id, workspaces[1].id])
        XCTAssertEqual(result.count, 3, "兩個未分組的 Workspace 加群組列")
        XCTAssertTrue(group(in: result).isCollapsed)
        XCTAssertEqual(group(in: result).memberCount, 5)
        XCTAssertEqual(group(in: result).members, members.map(\.id))
    }

    /// 收合時群組列顯示全部成員的彙總：WAIT 優先，再來 FAIL、RUN、IDLE。
    func testCollapsedStatusSummarizesAllMembersWaitFirst() {
        let (workspaces, members) = makeFiveMemberFixture()
        func collapsedStatus(_ status: [WorkspaceID: SessionStatus]) -> SessionStatus? {
            group(in: entries(workspaces, collapsed: [project.id], status: status)).collapsedStatus
        }
        XCTAssertEqual(collapsedStatus([members[0].id: .failed, members[3].id: .waiting, members[4].id: .running]), .waiting)
        XCTAssertEqual(collapsedStatus([members[0].id: .running, members[3].id: .failed]), .failed)
        XCTAssertEqual(collapsedStatus([members[0].id: .idle, members[3].id: .running]), .running)
        XCTAssertEqual(collapsedStatus(Dictionary(uniqueKeysWithValues: members.map { ($0.id, .idle) })), .idle)
        XCTAssertNil(collapsedStatus([:]), "沒有任何終端機")
    }

    /// 收合不改編號：群組後面的 Workspace 照樣是 ⌘8。
    func testShortcutsDoNotChangeWhenCollapsed() {
        let (fixture, _) = makeFiveMemberFixture()
        let workspaces = fixture + [workspace("s3")]
        func shortcuts(_ entries: [SidebarEntry]) -> [WorkspaceID: Int] {
            var result: [WorkspaceID: Int] = [:]
            for case .workspace(let id, _, let shortcut?) in entries { result[id] = shortcut }
            return result
        }
        let expanded = shortcuts(entries(workspaces))
        let collapsed = shortcuts(entries(workspaces, collapsed: [project.id]))
        XCTAssertEqual(collapsed[workspaces[7].id], 8)
        XCTAssertEqual(collapsed.count, 3)
        for (id, shortcut) in collapsed { XCTAssertEqual(expanded[id], shortcut) }
    }

    func testTaskInGroupHasNoShortcutAndLaterNumbersDoNotShift() {
        let members = (1...2).map { workspace("m\($0)", in: project) }
        let task = WorkspaceModel(
            id: WorkspaceID(), name: "t", projectID: project.id, workingDirectory: "/a/l1-ems.worktrees/t",
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
        let after = workspace("after")
        let result = entries([workspace("s")] + members + [task, after])
        let shortcuts = result.compactMap { entry -> Int?? in
            if case .workspace(_, _, let shortcut) = entry { return .some(shortcut) } else { return nil }
        }
        XCTAssertEqual(shortcuts, [1, 2, 3, nil, 4])
        XCTAssertEqual(group(in: result).members, members.map(\.id) + [task.id])
    }

    func testMembersBeyondNineHaveNoShortcut() {
        let leading = (1...7).map { workspace("s\($0)") }
        let members = (1...4).map { workspace("m\($0)", in: project) }
        let result = entries(leading + members)
        let shortcuts = result.compactMap { entry -> Int?? in
            if case .workspace(_, _, let shortcut) = entry { return .some(shortcut) } else { return nil }
        }
        XCTAssertEqual(shortcuts, [1, 2, 3, 4, 5, 6, 7, 8, 9, nil, nil])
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

    func testSingleMemberGroupsAppearBetweenUnlinkedAndDanglingWorkspaces() {
        let missing = ProjectModel(id: ProjectID(), name: "D", rootDirectory: "/missing")
        let s = workspace("S")
        let w = workspace("W", in: project)
        let v = workspace(otherProject.name, in: otherProject)
        let d = workspace("D", in: missing)

        let layout = entries([s, w, v, d])

        XCTAssertEqual(layout, [
            .workspace(s.id, group: nil, shortcut: 1),
            .group(SidebarGroup(
                projectID: project.id, name: project.name, members: [w.id], isCollapsed: false,
                collapsedStatus: nil, waitingCount: 0)),
            .workspace(w.id, group: project.id, shortcut: 2),
            .group(SidebarGroup(
                projectID: otherProject.id, name: otherProject.name, members: [v.id], isCollapsed: false,
                collapsedStatus: nil, waitingCount: 0)),
            .workspace(v.id, group: otherProject.id, shortcut: 3),
            .workspace(d.id, group: nil, shortcut: 4),
        ])
    }

    func testMultiMemberGroupRetargetingRejectsItsOwnBoundary() {
        let first = [workspace("P1", in: project), workspace("P2", in: project)]
        let second = (1...3).map { workspace("Q\($0)", in: otherProject) }
        let workspaces = first + second
        let layout = entries(workspaces)
        let drag = SidebarDrag.group(project.id)

        // 0 [P]、1 P1、2 P2、3 [Q]、4 Q1、5 Q2、6 Q3。
        XCTAssertNil(SidebarLayout.drop(proposedRow: 5, dragging: drag, entries: layout, workspaces: workspaces))
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 6, dragging: drag, entries: layout, workspaces: workspaces),
            SidebarDrop(row: 7, before: nil))
        for row in 0...layout.count {
            guard let drop = SidebarLayout.drop(proposedRow: row, dragging: drag, entries: layout, workspaces: workspaces)
            else { continue }
            XCTAssertEqual(
                SidebarLayout.drop(proposedRow: drop.row, dragging: drag, entries: layout, workspaces: workspaces),
                drop, "第 \(row) 列")
        }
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

    // MARK: - SSH 列

    private func sshEntry(_ name: String) -> SSHEntry {
        SSHEntry(id: .saved(SSHConnectionID()), name: name, command: SSHCommand(arguments: [name]), sessions: [])
    }

    private func entries(
        _ workspaces: [WorkspaceModel], ssh: [WorkspaceID: [SSHEntry]], collapsed: Set<ProjectID> = [],
        status: [WorkspaceID: SessionStatus] = [:]
    ) -> [SidebarEntry] {
        SidebarLayout.entries(
            workspaces: workspaces, projects: [project, otherProject], collapsed: collapsed,
            status: { status[$0] }, sshEntries: { ssh[$0] ?? [] })
    }

    /// 每一列寫成好讀的文字：群組列加方括號，SSH 列寫成「Workspace › 項目」。
    private func labels(_ entries: [SidebarEntry], in workspaces: [WorkspaceModel]) -> [String] {
        let names = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0.name) })
        return entries.map { entry in
            switch entry {
            case .group(let group): "[\(group.name)]"
            case .workspace(let id, _, _): names[id] ?? "?"
            case .ssh(let id, let ssh): "\(names[id] ?? "?") › \(ssh.name)"
            }
        }
    }

    func testSSHRowsFollowTheirWorkspaceAndHideWithHiddenMember() {
        let (workspaces, members) = makeFiveMemberFixture()
        let ssh = [
            workspaces[0].id: [sshEntry("autoserver"), sshEntry("pj2603018-1")],
            members[1].id: [sshEntry("hidden")],
            members[3].id: [sshEntry("kept")],
        ]

        XCTAssertEqual(labels(entries(workspaces, ssh: ssh), in: workspaces), [
            "s1", "s1 › autoserver", "s1 › pj2603018-1", "s2",
            "[l1-ems]", "m1", "m2", "m2 › hidden", "m3", "m4", "m4 › kept", "m5",
        ])
        // 收合：成員連同 SSH 列全部收起，m2 轉 WAIT 也一樣。
        XCTAssertEqual(
            labels(entries(workspaces, ssh: ssh, collapsed: [project.id]), in: workspaces),
            ["s1", "s1 › autoserver", "s1 › pj2603018-1", "s2", "[l1-ems]"])
        XCTAssertEqual(
            labels(entries(workspaces, ssh: ssh, collapsed: [project.id], status: [members[1].id: .waiting]), in: workspaces),
            ["s1", "s1 › autoserver", "s1 › pj2603018-1", "s2", "[l1-ems]"])
    }

    func testDropBetweenWorkspaceAndItsSSHRowsRetargetsAfterThem() {
        let workspaces = [workspace("s1"), workspace("s2"), workspace("s3")]
        // 0 s1, 1 s1 › a, 2 s1 › b, 3 s2, 4 s3
        let layout = entries(workspaces, ssh: [workspaces[0].id: [sshEntry("a"), sshEntry("b")]])
        let drag = SidebarDrag.workspace(workspaces[2].id)
        for row in [1, 2, 3] {
            XCTAssertEqual(
                SidebarLayout.drop(proposedRow: row, dragging: drag, entries: layout, workspaces: workspaces),
                SidebarDrop(row: 3, before: workspaces[1].id), "第 \(row) 列：放到 SSH 列之後")
        }
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 0, dragging: drag, entries: layout, workspaces: workspaces),
            SidebarDrop(row: 0, before: workspaces[0].id), "Workspace 列上方不受影響")
    }

    /// 群組的範圍包含成員的 SSH 列：成員可以放到最後一個成員的 SSH 列之後，外人不能切開成員和它的 SSH 列。
    func testGroupSpanIncludesMembersSSHRows() {
        let members = (1...3).map { workspace("m\($0)", in: project) }
        let workspaces = [workspace("s1")] + members + [workspace("s2")]
        // 0 s1, 1 群組列, 2 m1, 3 m1 › x, 4 m2, 5 m3, 6 m3 › y, 7 s2
        let layout = entries(workspaces, ssh: [members[0].id: [sshEntry("x")], members[2].id: [sshEntry("y")]])
        XCTAssertEqual(labels(layout, in: workspaces), ["s1", "[l1-ems]", "m1", "m1 › x", "m2", "m3", "m3 › y", "s2"])

        let member = SidebarDrag.workspace(members[0].id)
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 6, dragging: member, entries: layout, workspaces: workspaces),
            SidebarDrop(row: 7, before: workspaces[4].id), "m3 和它的 SSH 列之間，改成 SSH 列之後，仍在群組內")
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 7, dragging: member, entries: layout, workspaces: workspaces),
            SidebarDrop(row: 7, before: workspaces[4].id))
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 3, dragging: .workspace(members[2].id), entries: layout, workspaces: workspaces),
            SidebarDrop(row: 4, before: members[1].id), "m1 和它的 SSH 列之間，改成 SSH 列之後")

        let outsider = SidebarDrag.workspace(workspaces[0].id)
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 6, dragging: outsider, entries: layout, workspaces: workspaces),
            SidebarDrop(row: 7, before: workspaces[4].id), "外人落在 m3 和它的 SSH 列之間，改到群組下方（SSH 列之後）")
        XCTAssertEqual(
            SidebarLayout.drop(proposedRow: 3, dragging: outsider, entries: layout, workspaces: workspaces),
            SidebarDrop(row: 1, before: members[0].id), "外人落在群組上半部，改到群組上方")
    }

    // MARK: - 留白

    /// 群組列上方、群組最後一列（含成員的 SSH 列）下方各留一次白；兩組相鄰時只留一次（下一組群組列的上方），
    /// 群組外的列不留。
    func testGapsSurroundEachGroupOnce() {
        let members = (1...3).map { workspace("m\($0)", in: project) }
        let others = (1...2).map { workspace("o\($0)", in: otherProject) }
        let workspaces = [workspace("s1")] + members + others + [workspace("s2")]
        let ssh = [members[2].id: [sshEntry("y")], others[1].id: [sshEntry("z")]]
        let none = SidebarRowGaps()
        let above = SidebarRowGaps(above: true)
        let below = SidebarRowGaps(below: true)

        let expanded = entries(workspaces, ssh: ssh)
        XCTAssertEqual(
            labels(expanded, in: workspaces),
            ["s1", "[l1-ems]", "m1", "m2", "m3", "m3 › y", "[web]", "o1", "o2", "o2 › z", "s2"])
        XCTAssertEqual(
            SidebarLayout.gaps(for: expanded),
            [none, above, none, none, none, none, above, none, none, below, none])

        // 收合：群組列自己就是群組的最後一列，留白都在群組列上；相鄰的兩組之間仍然只留一次。
        let collapsed = entries(workspaces, ssh: ssh, collapsed: [project.id, otherProject.id])
        XCTAssertEqual(labels(collapsed, in: workspaces), ["s1", "[l1-ems]", "[web]", "s2"])
        XCTAssertEqual(
            SidebarLayout.gaps(for: collapsed), [none, above, SidebarRowGaps(above: true, below: true), none])
    }

    /// 清單第一列是群組列時上方不留白；群組在清單最後時，最後一列下方照樣留白。
    func testGapsAtListEdges() {
        let members = (1...2).map { workspace("m\($0)", in: project) }
        let groupFirst = members + [workspace("s1")]
        let leading = entries(groupFirst)
        XCTAssertEqual(labels(leading, in: groupFirst), ["[l1-ems]", "m1", "m2", "s1"])
        XCTAssertEqual(
            SidebarLayout.gaps(for: leading), [SidebarRowGaps(), SidebarRowGaps(), SidebarRowGaps(below: true), SidebarRowGaps()])

        let collapsedFirst = entries(groupFirst, collapsed: [project.id])
        XCTAssertEqual(SidebarLayout.gaps(for: collapsedFirst), [SidebarRowGaps(below: true), SidebarRowGaps()])

        let groupLast = [workspace("s1")] + members
        let trailing = entries(groupLast)
        XCTAssertEqual(labels(trailing, in: groupLast), ["s1", "[l1-ems]", "m1", "m2"])
        XCTAssertEqual(
            SidebarLayout.gaps(for: trailing), [SidebarRowGaps(), SidebarRowGaps(above: true), SidebarRowGaps(), SidebarRowGaps(below: true)])
    }

    func testNoGapsWithoutGroups() {
        let workspaces = [workspace("s1"), workspace("s2")]
        let layout = entries(workspaces, ssh: [workspaces[0].id: [sshEntry("a")]])
        XCTAssertEqual(SidebarLayout.gaps(for: layout), Array(repeating: SidebarRowGaps(), count: 3))
    }

    // MARK: - 選取卡片

    /// 選取的 Workspace 有 SSH 列時，卡片分成上、中、下段，接起來是一張；沒有 SSH 列時是完整的一張。
    func testCardSegmentsWrapSelectedWorkspaceAndItsSSHRows() {
        let members = (1...2).map { workspace("m\($0)", in: project) }
        let workspaces = [workspace("s1"), workspace("s2")] + members
        let ssh = [
            workspaces[0].id: [sshEntry("a"), sshEntry("b"), sshEntry("c")],
            members[1].id: [sshEntry("d")],
        ]
        let layout = entries(workspaces, ssh: ssh)
        XCTAssertEqual(
            labels(layout, in: workspaces), ["s1", "s1 › a", "s1 › b", "s1 › c", "s2", "[l1-ems]", "m1", "m2", "m2 › d"])

        XCTAssertEqual(
            SidebarLayout.cardSegments(for: layout, selected: workspaces[0].id),
            [.top, .middle, .middle, .bottom, nil, nil, nil, nil, nil])
        XCTAssertEqual(
            SidebarLayout.cardSegments(for: layout, selected: workspaces[1].id),
            [nil, nil, nil, nil, .whole, nil, nil, nil, nil])
        XCTAssertEqual(
            SidebarLayout.cardSegments(for: layout, selected: members[1].id),
            [nil, nil, nil, nil, nil, nil, nil, .top, .bottom], "群組成員也一樣，卡片不畫在群組列")
        XCTAssertEqual(SidebarLayout.cardSegments(for: layout, selected: nil), Array(repeating: nil, count: 9))
    }

    /// 選取的成員被收合藏起來時，卡片畫在群組列上；只有它所屬的那一組。
    func testCardSitsOnCollapsedGroupRowWhenSelectionIsHidden() {
        let members = (1...2).map { workspace("m\($0)", in: project) }
        let others = (1...2).map { workspace("o\($0)", in: otherProject) }
        let workspaces = [workspace("s1")] + members + others
        let layout = entries(workspaces, ssh: [members[1].id: [sshEntry("d")]], collapsed: [project.id, otherProject.id])
        XCTAssertEqual(labels(layout, in: workspaces), ["s1", "[l1-ems]", "[web]"])

        XCTAssertEqual(SidebarLayout.cardSegments(for: layout, selected: members[1].id), [nil, .whole, nil])
        XCTAssertEqual(SidebarLayout.cardSegments(for: layout, selected: others[0].id), [nil, nil, .whole])
        XCTAssertEqual(SidebarLayout.cardSegments(for: layout, selected: workspaces[0].id), [.whole, nil, nil])
    }

    /// `workspaces.json` 被手動編輯或合併出重複的 WorkspaceID 時不能當掉；編號照第一次出現的位置。
    func testDuplicateWorkspaceIDsDoNotCrash() {
        let first = workspace("a")
        let copy = WorkspaceModel(
            id: first.id, name: "a-copy", projectID: nil, workingDirectory: "/tmp/a-copy",
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
        let result = entries([first, workspace("b"), copy])

        XCTAssertEqual(visibleWorkspaceIDs(result).count, 3)
        guard case .workspace(let id, _, let shortcut) = result.first else { return XCTFail("第一列不是 Workspace") }
        XCTAssertEqual(id, first.id)
        XCTAssertEqual(shortcut, 1)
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
