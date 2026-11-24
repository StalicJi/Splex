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
        let picker = GitBranchPicker { [refs, now] filter in
            GitBranchPickerModel(refs: refs, selectedRef: ref, recent: [ref], filter: filter, now: now)
        }
        _ = picker.view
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

    func testKeyboardSkipsSectionsAndChooses() {
        let picker = GitBranchPicker { [refs, now] filter in
            GitBranchPickerModel(refs: refs, selectedRef: "HEAD", recent: [], filter: filter, now: now)
        }
        var chosen: [String] = []
        var closed = 0
        picker.onChoose = { chosen.append($0) }
        picker.onClose = { closed += 1 }
        _ = picker.view
        XCTAssertEqual(picker.selectedItem?.refName, "HEAD")

        let textView = NSTextView()
        XCTAssertTrue(picker.control(picker.searchField, textView: textView, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(picker.selectedItem?.refName, "refs/heads/main", "跳過「本機分支」標題")
        picker.moveSelection(by: -1)
        XCTAssertEqual(picker.selectedItem?.refName, "HEAD")
        picker.moveSelection(by: -1)
        XCTAssertEqual(picker.selectedItem?.refName, "HEAD", "最上面再往上不動")

        XCTAssertTrue(picker.control(picker.searchField, textView: textView, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(picker.control(picker.searchField, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(chosen, ["refs/heads/main"])
        XCTAssertEqual(closed, 1, "選完關掉面板")

        XCTAssertTrue(picker.control(picker.searchField, textView: textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(closed, 2, "esc 關掉面板")
        XCTAssertEqual(chosen.count, 1)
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
