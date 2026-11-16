import XCTest
@testable import Splex

/// 標題列「我的單」選單：每個有未讀的 repo 要切到哪個 Workspace、顯示什麼字。純值測試，不開視窗、不跑 git。
final class IssueUnreadMenuPlanTests: XCTestCase {
    private typealias Candidate = IssueWorkspaceCandidate

    private func project(
        _ path: String, source: IssueSource = .gitLab, new: Int = 1, comments: Int = 0, latest: Double = 100,
        url: URL? = URL(string: "http://gitlab.internal/g/p")
    ) -> IssueProjectUnread {
        IssueProjectUnread(
            source: source, path: path, projectURL: url, newCount: new, unreadCommentCount: comments,
            latestActivity: Date(timeIntervalSince1970: latest))
    }

    private func candidate(
        _ name: String, _ mapping: Candidate.Mapping, isTask: Bool = false, id: WorkspaceID = WorkspaceID()
    ) -> Candidate {
        Candidate(id: id, name: name, isTask: isTask, mapping: mapping)
    }

    private func entry(
        for project: IssueProjectUnread, _ candidates: [Candidate], selected: WorkspaceID? = nil
    ) -> IssueUnreadMenuEntry? {
        IssueUnreadMenuPlan.entries(projects: [project], workspaces: candidates, selectedWorkspaceID: selected).first
    }

    // MARK: 要切到哪個 Workspace

    func testSelectedWorkspaceIsPreferredAmongMatches() {
        let first = candidate("茂林案", .project(.gitLab, path: "g/l1-ems"))
        let selected = candidate("苗栗案", .project(.gitLab, path: "g/l1-ems"))

        let result = entry(for: project("g/l1-ems"), [first, selected], selected: selected.id)

        XCTAssertEqual(result?.target, .workspace(selected.id))
        XCTAssertEqual(result?.subtitle, "GitLab · 茂林案、苗栗案")
    }

    func testFirstNonTaskWorkspaceInSidebarOrderWhenSelectedDoesNotMatch() {
        let task = candidate("任務 #83", .project(.gitLab, path: "g/l1-ems"), isTask: true)
        let main = candidate("茂林案", .project(.gitLab, path: "g/l1-ems"))
        let other = candidate("splex", .project(.gitHub, path: "me/splex"))

        let result = entry(for: project("g/l1-ems"), [task, main, other], selected: other.id)

        XCTAssertEqual(result?.target, .workspace(main.id), "任務 Workspace 排在後面，免得跳進審閱中的任務")
    }

    func testTaskWorkspaceIsUsedWhenItIsTheOnlyMatch() {
        let task = candidate("任務 #83", .project(.gitLab, path: "g/l1-ems"), isTask: true)

        XCTAssertEqual(entry(for: project("g/l1-ems"), [task])?.target, .workspace(task.id))
    }

    func testMatchingIgnoresPathCaseButNotSource() {
        let gitHub = candidate("GitHub 版", .project(.gitHub, path: "g/p"))
        let gitLab = candidate("GitLab 版", .project(.gitLab, path: "G/P"))

        XCTAssertEqual(entry(for: project("g/p"), [gitHub, gitLab])?.target, .workspace(gitLab.id))
    }

    // MARK: 沒有對應的 Workspace

    func testPendingWhenNoMatchYetAndSomeWorkspaceIsStillResolving() {
        let resolving = candidate("剛開的", .pending)

        let result = entry(for: project("g/p"), [resolving])

        XCTAssertEqual(result?.target, .pending)
        XCTAssertEqual(result?.subtitle, "GitLab · 判斷中…")
    }

    func testBrowserWhenNoWorkspaceMatches() {
        let unrelated = candidate("SSH 窗格", .unavailable)
        let url = URL(string: "http://gitlab.internal/g/api-v2")!

        let result = entry(for: project("g/api-v2", url: url), [unrelated])

        XCTAssertEqual(result?.target, .browser(url))
        XCTAssertEqual(result?.subtitle, "GitLab · 沒有對應的本機 Workspace，在瀏覽器開啟")
    }

    func testUnavailableWithoutWorkspaceOrURL() {
        let result = entry(for: project("g/p", url: nil), [])

        XCTAssertEqual(result?.target, .unavailable)
        XCTAssertEqual(result?.subtitle, "GitLab · 沒有對應的本機 Workspace")
    }

    // MARK: 文字

    func testTitleUsesLastPathComponentAndFullPathOnCollision() {
        let entries = IssueUnreadMenuPlan.entries(
            projects: [project("a/api"), project("b/api", source: .gitHub), project("g/l1-ems")],
            workspaces: [], selectedWorkspaceID: nil)

        XCTAssertEqual(entries.map(\.title), ["a/api", "b/api", "l1-ems"], "撞名時寫完整路徑才分得出來")
    }

    func testCountTextShowsNewItems() {
        XCTAssertEqual(entry(for: project("g/p", new: 2, comments: 3), [])?.newItemsText, "新單 2")
        XCTAssertNil(entry(for: project("g/p", new: 0, comments: 3), [])?.newItemsText, "只有留言時不寫新單")
    }

    func testTooltipListsProjectsWithTotals() {
        let projects = [project("g/l1-ems", new: 1, comments: 1), project("g/go-device-simulator", new: 0, comments: 1)]

        XCTAssertEqual(IssueUnreadMenuPlan.tooltip(projects: projects), "我的單（⌃⌘G）：l1-ems 2、go-device-simulator 1")
        XCTAssertEqual(IssueUnreadMenuPlan.tooltip(projects: []), "我的單（⌃⌘G）")
    }
}
