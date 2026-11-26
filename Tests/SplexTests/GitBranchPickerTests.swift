import AppKit
import XCTest
@testable import Splex

/// 分支面板：分段、最近檢視、過濾、鍵盤操作。只切換檢視，不會 checkout。
@MainActor
final class GitBranchPickerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_300_000)
    private lazy var refs = GitRefs(topLevel: "/work/app", head: .branch("main"), branches: [
        GitBranch(refName: "refs/heads/main", kind: .local, lastCommitDate: now.addingTimeInterval(-60)),
        GitBranch(refName: "refs/heads/feature/cards", kind: .local, lastCommitDate: now.addingTimeInterval(-3 * 3600)),
        GitBranch(refName: "refs/heads/fix/menu", kind: .local),
        GitBranch(refName: "refs/remotes/origin/main", kind: .remote),
        GitBranch(refName: "refs/remotes/origin/feature/cards", kind: .remote),
    ])

    private func sections(_ model: GitBranchPickerModel) -> [String] {
        model.rows.compactMap { if case .section(let title) = $0 { title } else { nil } }
    }

    func testSectionsListHeadRecentLocalRemote() {
        let model = GitBranchPickerModel(
            refs: refs, selectedRef: "HEAD", recent: ["refs/heads/feature/cards", "refs/heads/gone"], filter: "", now: now)
        XCTAssertEqual(sections(model), ["目前", "最近檢視", "本機分支", "遠端分支"])
        XCTAssertEqual(model.items.map(\.title), [
            "HEAD · main", "⎇ feature/cards",
            "⎇ main", "⎇ feature/cards", "⎇ fix/menu", "origin/main", "origin/feature/cards",
        ], "最近檢視的分支仍留在原本的區段與位置；已不存在的分支略過")
        XCTAssertEqual(model.items[0].detail, "正在檢視")
        XCTAssertTrue(model.items[0].isViewing)
        XCTAssertNotNil(model.items[1].detail, "其他分支顯示最後 commit 的相對時間")
        XCTAssertNil(model.items[4].detail, "讀不到時間就不寫")
    }

    /// 點過的分支只是多列一份捷徑：原本區段的內容與順序都不變，唯一的遠端分支被點過也不會讓整段消失。
    func testViewingBranchesDoesNotChangeLocalAndRemoteSections() {
        func rowsFromLocal(_ recent: [String]) -> [GitBranchPickerModel.Row] {
            let model = GitBranchPickerModel(refs: refs, selectedRef: "HEAD", recent: recent, filter: "", now: now)
            return Array(model.rows.drop { $0 != .section("本機分支") })
        }
        let untouched = rowsFromLocal([])
        XCTAssertFalse(untouched.isEmpty)
        XCTAssertEqual(rowsFromLocal(refs.branches.map(\.refName)), untouched)
    }

    /// 正在檢視的分支同時在「最近檢視」與原本的區段，兩列都標示；打開面板時選到上面那列。
    func testViewingBranchIsMarkedInBothSectionsAndUpperOneIsSelected() {
        let ref = "refs/heads/fix/menu"
        let picker = GitBranchPicker()
        picker.show(GitBranchPickerModel(refs: refs, selectedRef: ref, recent: [ref], filter: "", now: now), query: "")
        XCTAssertEqual(picker.model.items.filter(\.isViewing).map(\.refName), [ref, ref])
        XCTAssertEqual(picker.selectedItem?.refName, ref)
        XCTAssertEqual(picker.table.selectedRow, 3, "目前、HEAD、最近檢視之後那列")
        picker.moveSelection(by: 1)
        XCTAssertEqual(picker.selectedItem?.refName, "refs/heads/main", "往下進到本機分支，不會卡在重複的列")
    }

    func testViewingBranchIsMarked() {
        let model = GitBranchPickerModel(refs: refs, selectedRef: "refs/heads/fix/menu", recent: [], filter: "", now: now)
        XCTAssertEqual(model.items.first { $0.isViewing }?.refName, "refs/heads/fix/menu")
        XCTAssertEqual(model.items.first { $0.refName == "refs/heads/fix/menu" }?.detail, "正在檢視")
        XCTAssertNil(model.items[0].detail, "HEAD 不是正在檢視的就不寫")
    }

    func testFilterIsCaseInsensitiveAndDropsEmptySections() {
        let model = GitBranchPickerModel(refs: refs, selectedRef: "HEAD", recent: [], filter: "CARD", now: now)
        XCTAssertEqual(sections(model), ["本機分支", "遠端分支"])
        XCTAssertEqual(model.items.map(\.refName), ["refs/heads/feature/cards", "refs/remotes/origin/feature/cards"])
        XCTAssertEqual(GitBranchPickerModel(refs: refs, selectedRef: "HEAD", recent: [], filter: "head", now: now)
            .items.map(\.refName), ["HEAD"])
    }

    func testRecentRefsKeepNewestFirstWithoutHeadOrDuplicates() throws {
        let suite = "SplexGitRecentRefsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recent = GitRecentRefs(defaults: defaults)
        for ref in ["a", "b", "HEAD", "a", "c", "d", "e", "f"] { recent.record(ref, in: "/repo") }
        XCTAssertEqual(recent.refs(in: "/repo"), ["f", "e", "d", "c", "a"], "最多 5 個、新到舊、HEAD 不記")
        XCTAssertEqual(recent.refs(in: "/other"), [], "每個 repo 各自記")
    }

    /// 打字後不列「最近檢視」，同一個分支不會出現兩次。
    func testRecentSectionIsHiddenWhileFiltering() {
        let model = GitBranchPickerModel(
            refs: refs, selectedRef: "HEAD", recent: ["refs/heads/feature/cards"], filter: "cards", now: now)
        XCTAssertEqual(sections(model), ["本機分支", "遠端分支"])
    }

    func testFoundCommitsComeFirst() {
        let commit = GitCommit(sha: "0de287f" + String(repeating: "0", count: 33), parents: [], authorName: "Cary",
                               authorEmail: "c@x", authorDate: now, decorations: [], subject: "Merge")
        let match = GitCommitMatch(commit: commit, containingRefs: ["HEAD"])
        let withBranch = GitRefs(topLevel: "/r", head: .branch("main"), branches: [GitBranch(refName: "refs/heads/fix/0de2", kind: .local)])
        let model = GitBranchPickerModel(
            refs: withBranch, selectedRef: "HEAD", recent: [], filter: "0de2", commits: .found([match]), now: now)
        XCTAssertEqual(sections(model), ["Commit", "本機分支"])
        XCTAssertEqual(model.items[0].title, "0de287f Merge")
        XCTAssertEqual(model.items[0].detail, "Cary")
        XCTAssertEqual(model.items[0].commit, match)
        XCTAssertEqual(model.items[1].refName, "refs/heads/fix/0de2", "名稱裡有編號的分支照樣列出")
    }

    /// 落後遠端的本機分支標出數量；HEAD 那一列跟著目前 checkout 的分支。
    func testBranchesBehindUpstreamShowTheCount() throws {
        let behind = GitRefs(topLevel: "/work/app", head: .branch("develop"), branches: [
            GitBranch(refName: "refs/heads/develop", kind: .local, behindUpstream: 3),
            GitBranch(refName: "refs/heads/master", kind: .local),
            GitBranch(refName: "refs/remotes/origin/develop", kind: .remote),
        ])
        let model = GitBranchPickerModel(
            refs: behind, selectedRef: "HEAD", recent: ["refs/heads/develop"], filter: "", now: now)
        XCTAssertEqual(model.items.map(\.title), ["HEAD · develop", "⎇ develop", "⎇ develop", "⎇ master", "origin/develop"])
        XCTAssertEqual(model.items.map(\.behind), [3, 3, 3, 0, 0])

        let picker = GitBranchPicker()
        picker.show(model, query: "")
        let labels = (0..<picker.table.numberOfRows).map { row -> [String] in
            let cell = picker.tableView(picker.table, viewFor: nil, row: row)
            return descendants(of: NSTextField.self, in: cell).map(\.stringValue)
        }
        XCTAssertEqual(labels.filter { $0.contains("↓3") }.count, 3)
        XCTAssertFalse(labels.joined().contains("↓0"), "沒有落後就不標")
        let developRow = try XCTUnwrap(model.rows.firstIndex { if case .item(let item) = $0 { item.refName == "refs/heads/develop" } else { false } })
        let cell = try XCTUnwrap(picker.tableView(picker.table, viewFor: nil, row: developRow))
        XCTAssertEqual(cell.accessibilityLabel()?.contains("落後遠端 3 個 commit"), true)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }

    func testKeyboardSkipsSectionsAndChooses() {
        let picker = GitBranchPicker()
        var chosen: [String] = []
        picker.onChoose = { chosen.append($0.refName) }
        picker.show(GitBranchPickerModel(refs: refs, selectedRef: "HEAD", recent: [], filter: "", now: now), query: "")
        XCTAssertEqual(picker.selectedItem?.refName, "HEAD")

        picker.moveSelection(by: 1)
        XCTAssertEqual(picker.selectedItem?.refName, "refs/heads/main", "跳過「本機分支」標題")
        picker.moveSelection(by: -1)
        picker.moveSelection(by: -1)
        XCTAssertEqual(picker.selectedItem?.refName, "HEAD", "最上面再往上不動")
        picker.moveSelection(by: 1)
        XCTAssertTrue(picker.chooseSelected())
        XCTAssertEqual(chosen, ["refs/heads/main"])

        picker.show(GitBranchPickerModel(refs: refs, selectedRef: "HEAD", recent: [], filter: "zzz", now: now), query: "zzz")
        XCTAssertFalse(picker.chooseSelected(), "沒有東西可以選")
    }

    /// 查到 commit 時清單會多出一段：已經用方向鍵選過就留在原本那一列，沒有就選第一個。
    func testLateCommitResultsKeepUserSelection() {
        let commit = GitCommit(sha: String(repeating: "f", count: 40), parents: [], authorName: "W", authorEmail: "w@x",
                               authorDate: now, decorations: [], subject: "x")
        let found = GitCommitSearch.found([GitCommitMatch(commit: commit, containingRefs: [])])
        func model(_ search: GitCommitSearch) -> GitBranchPickerModel {
            GitBranchPickerModel(refs: refs, selectedRef: "HEAD", recent: [], filter: "f", commits: search, now: now)
        }
        let picker = GitBranchPicker()
        picker.show(model(.searching), query: "f")
        picker.show(model(found), query: "f")
        XCTAssertEqual(picker.selectedItem?.commit?.commit, commit, "沒動過就選第一個")

        picker.show(model(.searching), query: "f ")
        picker.moveSelection(by: 1)
        let moved = picker.selectedItem?.refName
        picker.show(model(found), query: "f ")
        XCTAssertEqual(picker.selectedItem?.refName, moved)
    }

    func testMatchedTextIsBold() {
        let item = GitBranchPickerModel.Item(
            refName: "refs/heads/feature/cards", title: "⎇ feature/cards", matchText: "feature/cards", detail: nil, isViewing: false)
        let text = GitBranchPicker.highlighted(item, query: "fea")
        let start = ("⎇ " as NSString).length
        XCTAssertEqual(text.attribute(.font, at: start, effectiveRange: nil) as? NSFont, Typography.dataEmphasized)
        XCTAssertEqual(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, Typography.data)
    }
}
