import AppKit
import XCTest
@testable import Splex

/// Git 歷史標題列的輸入框：打分支名稱或 commit 編號，直接跳過去檢視。使用假的 `GitRepository`，不執行 git。
@MainActor
final class GitRefSearchTests: XCTestCase {
    private var window: NSWindow!
    private var history: GitHistoryViewController!
    private var repository: SearchableGitRepository!
    private var defaults: UserDefaults!
    private static let suite = "SplexGitRefSearchTests"
    private static let logCollapsedKey = "SplexGitLogCollapsed"
    private var savedLogCollapsed: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedLogCollapsed = UserDefaults.standard.object(forKey: Self.logCollapsedKey)
        UserDefaults.standard.set(false, forKey: Self.logCollapsedKey)
        defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suite))
        repository = SearchableGitRepository()
    }

    /// 開一個視窗並等第一頁讀完。不能放在 async 的 setUp：在主執行緒的 Task 裡等待，讀取結果永遠套用不到畫面。
    private func open() {
        history = GitHistoryViewController(makeRepository: { [repository] _ in repository! }, recentRefs: GitRecentRefs(defaults: defaults))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = history
        window.setContentSize(NSSize(width: 1000, height: 700))
        history.show(directory: "/work/app")
        waitUntil("讀到第一頁") { self.selectedSubject == "main 0" }
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        history?.cancelRequests()
        defaults.removePersistentDomain(forName: Self.suite)
        UserDefaults.standard.set(savedLogCollapsed, forKey: Self.logCollapsedKey)
        try await super.tearDown()
    }

    // MARK: - 標題列

    func testHeaderShowsOnlyBranchAndRefresh() throws {
        open()
        let card = try XCTUnwrap(descendants(of: GitPaneCard.self, in: history.view).first { $0.accessibilityLabel() == "git log" })
        XCTAssertTrue(card.titleLabel.isHidden, "沒有「git log」字樣")
        XCTAssertEqual(history.refField.title, "⎇ main")
        let buttons = descendants(of: NSButton.self, in: card.header).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, ["檢視的分支：main", "重新整理"])
        let labels = descendants(of: NSTextField.self, in: card.header)
            .filter { !$0.isHiddenOrHasHiddenAncestor && !($0.superview is NSButton) }
        XCTAssertEqual(labels, [], "路徑不佔標題列")
        XCTAssertEqual(history.refField.toolTip?.contains("/work/app"), true, "路徑在 tooltip")
    }

    func testClickingBeginsEditingAndEscRestoresBranch() throws {
        open()
        XCTAssertTrue(history.branchPicker.view.isHidden)
        try branchButton().performClick(nil)

        XCTAssertTrue(history.refField.isEditing)
        XCTAssertFalse(history.branchPicker.view.isHidden, "清單展開在標題列下方")
        XCTAssertNotNil(history.refField.textField.currentEditor(), "可以直接打字")
        XCTAssertEqual(history.branchPicker.selectedItem?.refName, "HEAD")

        type("feat")
        press(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(history.refField.isEditing)
        XCTAssertTrue(history.branchPicker.view.isHidden)
        XCTAssertEqual(history.refField.title, "⎇ main", "恢復顯示目前分支")
        XCTAssertEqual(history.selectedRef, "HEAD")

        history.beginSearch()
        XCTAssertEqual(history.refField.textField.stringValue, "", "下一次從空白開始")
    }

    func testLosingFocusClosesListAndListRowsNeverTakeFocus() {
        open()
        history.beginSearch()
        XCTAssertFalse(history.branchPicker.table.acceptsFirstResponder, "點清單不會讓輸入框失去焦點")
        window.makeFirstResponder(nil)
        XCTAssertFalse(history.refField.isEditing)
        XCTAssertTrue(history.branchPicker.view.isHidden)
    }

    /// 窄欄也放得下，展開清單不改變視窗與日誌欄的寬度。
    func testOpeningListDoesNotResizeWindowOrColumn() throws {
        open()
        window.setContentSize(NSSize(width: 640, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()
        let card = try XCTUnwrap(descendants(of: GitPaneCard.self, in: history.view).first { $0.accessibilityLabel() == "git log" })
        let before = (window.frame, card.frame)
        history.beginSearch()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame, before.0)
        XCTAssertEqual(card.frame, before.1)
        let list = history.branchPicker.view.convert(history.branchPicker.view.bounds, to: card)
        XCTAssertGreaterThan(list.height, 60)
        XCTAssertTrue(card.bounds.insetBy(dx: -0.5, dy: -0.5).contains(list), "清單留在卡片裡：\(list)")
    }

    /// 清單的底色只畫在自己的範圍：標題列的按鈕與清單下方的日誌都還看得到（View 預設不裁切繪製）。
    func testOpenListDoesNotPaintOverHeaderOrLog() throws {
        open()
        let card = try XCTUnwrap(descendants(of: GitPaneCard.self, in: history.view).first { $0.accessibilityLabel() == "git log" })
        history.beginSearch()
        window.contentView?.layoutSubtreeIfNeeded()
        let list = history.branchPicker.view.convert(history.branchPicker.view.bounds, to: card)
        XCTAssertLessThan(list.height, card.bounds.height - 200, "前提：清單下方還有日誌")
        XCTAssertGreaterThan(try colorCount(in: card, rect: card.header.frame), 3, "標題列有內容")
        let below = card.isFlipped
            ? NSRect(x: 8, y: list.maxY + 20, width: card.bounds.width - 16, height: 120)
            : NSRect(x: 8, y: list.minY - 140, width: card.bounds.width - 16, height: 120)
        XCTAssertGreaterThan(try colorCount(in: card, rect: below), 3, "清單下方的日誌有內容")
    }

    /// 放得下時整份清單都看得到，不必捲動；commit 標題只有一行。
    func testListFitsItsRowsAndCommitTitleStaysOnOneLine() throws {
        open()
        history.beginSearch()
        window.contentView?.layoutSubtreeIfNeeded()
        let table = history.branchPicker.table
        let visible = try XCTUnwrap(table.enclosingScrollView).documentVisibleRect
        XCTAssertTrue(visible.contains(table.rect(ofRow: 0)), "第一列")
        XCTAssertTrue(visible.contains(table.rect(ofRow: table.numberOfRows - 1)), "最後一列")

        repository.longSubject = true
        type(String(SearchableGitRepository.orphanSHA.prefix(8)))
        waitUntil("查到 commit") { self.history.branchPicker.model.items.first?.commit != nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NSTableCellView)
        cell.layoutSubtreeIfNeeded()
        let title = try XCTUnwrap(cell.textField)
        XCTAssertLessThan(title.frame.height, 22)
        let style = title.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.lineBreakMode, .byTruncatingTail, "放不下時有刪節號")
        let detail = try XCTUnwrap(descendants(of: NSTextField.self, in: cell).first { $0.stringValue == "W" })
        XCTAssertEqual(title.frame.midY, detail.frame.midY, accuracy: 0.6, "名稱和右側說明對齊")
        XCTAssertEqual(title.cell?.usesSingleLineMode, false, "單行模式的文字會低 2pt")
    }

    func testSearchExpandsCollapsedLog() {
        open()
        history.toggleLogCollapsed()
        XCTAssertTrue(history.isLogCollapsed)
        history.beginSearch()
        XCTAssertFalse(history.isLogCollapsed)
        XCTAssertTrue(history.refField.isEditing)
    }

    // MARK: - 分支

    func testTypingBranchNameAndReturnViewsIt() {
        open()
        history.beginSearch()
        type("G-651")
        XCTAssertEqual(history.branchPicker.model.items.map(\.refName), ["refs/heads/Feat/G-651"])
        press(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(history.selectedRef, "refs/heads/Feat/G-651")
        XCTAssertFalse(history.refField.isEditing)
        XCTAssertEqual(history.refField.title, "⎇ Feat/G-651")
        waitUntil("日誌換成那個分支") { self.selectedSubject == "side 0" }

        history.beginSearch()
        press(#selector(NSResponder.moveUp(_:)))
        XCTAssertTrue(history.branchPicker.model.items.contains { $0.refName == "HEAD" }, "回到 HEAD 用清單第一列")
    }

    func testUnknownTextSaysNothingFound() {
        open()
        history.beginSearch()
        type("zzz")
        XCTAssertEqual(history.branchPicker.model.rows, [.message("找不到符合的分支或 commit")])
        press(#selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(history.refField.isEditing, "沒有東西可以跳時留在原地")

        type("ffff")
        XCTAssertEqual(history.branchPicker.model.rows, [.message("正在找 commit…")], "還在查就不先說找不到")
        waitUntil("查完") { self.history.branchPicker.model.rows == [.message("找不到符合的分支或 commit")] }
    }

    // MARK: - commit 編號

    func testLoadedCommitIsSelectedWithoutChangingBranch() {
        open()
        history.beginSearch()
        let sha = SearchableGitRepository.mainSHA(7)
        type(String(sha.prefix(8)))
        waitUntil("查到 commit") { self.history.branchPicker.model.items.count == 1 }
        let item = history.branchPicker.model.items[0]
        XCTAssertEqual(history.branchPicker.model.rows.first, .section("Commit"))
        XCTAssertTrue(item.title.hasPrefix(String(sha.prefix(7))) && item.title.contains("main 7"))
        XCTAssertEqual(item.detail, "W")

        press(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(selectedSubject, "main 7")
        XCTAssertEqual(history.selectedRef, "HEAD")
        XCTAssertFalse(history.refField.isEditing)
    }

    /// 打完馬上按 Return：查詢還沒回來，回來就跳過去。
    func testReturnBeforeResultArrivesJumpsWhenFound() {
        open()
        history.beginSearch()
        type(String(SearchableGitRepository.mainSHA(3).prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(history.refField.isEditing)
        waitUntil("查到後跳過去") { self.selectedSubject == "main 3" }
        XCTAssertFalse(history.refField.isEditing)
    }

    /// 比 parent 的 2,000 筆上限還舊的 commit 也找得到。
    func testOldCommitLoadsMoreUntilFound() {
        open()
        history.beginSearch()
        type(String(SearchableGitRepository.mainSHA(5_900).prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
        waitUntil("往下讀到找到") { self.selectedSubject == "main 5900" }
        XCTAssertEqual(history.selectedRef, "HEAD")
        XCTAssertEqual(history.refField.title, "⎇ main")
    }

    /// 跳過去的 commit 停在日誌最上面，不是捲到剛好看得見的最底下；本來就看得見的也移上去。
    func testJumpedCommitIsAtTopOfLog() throws {
        open()
        // 499 是第一頁的最後一筆：下面還沒有內容可以捲，要等下一頁載入。5900 要往下讀好幾頁。
        for index in [300, 7, 499, 5_900] {
            jump(toSHA: SearchableGitRepository.mainSHA(index))
            waitUntil("跳到 main \(index)") { self.selectedSubject == "main \(index)" }
            waitUntil("main \(index) 在最上面") { self.selectedRowOffset.map { abs($0) < 1 } ?? false }
        }

        jump(toSHA: SearchableGitRepository.sideSHA(0))
        waitUntil("換分支") { self.selectedSubject == "side 0" }
        XCTAssertEqual(try XCTUnwrap(selectedRowOffset), 0, accuracy: 60, "分支的第一筆：上面只有日期標題")
    }

    /// 接近歷史的盡頭時，下面的內容不夠就捲到底，選取的列仍看得見。
    func testJumpNearEndOfHistoryScrollsAsFarAsPossible() throws {
        open()
        jump(toSHA: SearchableGitRepository.mainSHA(5_998))
        waitUntil("跳到倒數第二筆") { self.selectedSubject == "main 5998" }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let table = try logTable()
        XCTAssertTrue(table.visibleRect.intersects(table.rect(ofRow: table.selectedRow)))
        XCTAssertEqual(table.visibleRect.maxY, table.bounds.maxY, accuracy: 12, "捲到底")
    }

    func testEscCancelsLongJumpBeforeClosing() {
        open()
        var closed = 0
        history.onClose = { closed += 1 }
        repository.holdsPagesAfterFirst = true
        history.beginSearch()
        type(String(SearchableGitRepository.mainSHA(5_900).prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
        waitUntil("開始往下讀") { self.history.refField.title.contains("正在找") }

        history.cancelOperation(nil)
        XCTAssertEqual(closed, 0, "第一次 Esc 只取消尋找")
        XCTAssertEqual(history.refField.title, "⎇ main")
        repository.holdsPagesAfterFirst = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(selectedSubject, "main 0", "取消後不會再跳")
        history.cancelOperation(nil)
        XCTAssertEqual(closed, 1)
    }

    func testCommitOutsideCurrentBranchSwitchesToContainingBranch() {
        open()
        history.beginSearch()
        type(String(SearchableGitRepository.sideSHA(0).prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
        waitUntil("切到包含它的分支並選取") { self.selectedSubject == "side 0" }
        XCTAssertEqual(history.selectedRef, "refs/heads/Feat/G-651", "本機優先於遠端")
        XCTAssertEqual(GitRecentRefs(defaults: defaults).refs(in: "/work/app"), ["refs/heads/Feat/G-651"])
    }

    func testCommitWithoutAnyBranchIsViewedByItself() throws {
        open()
        let sha = SearchableGitRepository.orphanSHA
        history.beginSearch()
        type(String(sha.prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
        waitUntil("從那個 commit 往回檢視") { self.selectedSubject == "orphan" }
        XCTAssertEqual(history.selectedRef, sha)
        XCTAssertEqual(history.refField.title, "commit \(sha.prefix(7))")
        XCTAssertEqual(GitRecentRefs(defaults: defaults).refs(in: "/work/app"), [], "不記到最近檢視")

        let refresh = try XCTUnwrap(descendants(of: NSButton.self, in: history.view).first { $0.accessibilityLabel() == "重新整理" })
        refresh.performClick(nil)
        waitUntil("重新整理後仍在那個 commit") { self.repository.refsCount >= 3 && self.selectedSubject == "orphan" }
        XCTAssertEqual(history.selectedRef, sha)
    }

    /// 換分支時取消了進行中的分頁，之後仍要能繼續往下載入。
    func testPagingStillWorksAfterSwitchingBranchDuringLoad() {
        open()
        repository.holdsPagesAfterFirst = true
        history.beginSearch()
        type(String(SearchableGitRepository.mainSHA(5_900).prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
        waitUntil("卡在分頁") { self.history.refField.title.contains("正在找") }
        history.viewRef("refs/heads/main")
        XCTAssertEqual(history.refField.title, "⎇ main", "改看別的分支就不再找")
        repository.holdsPagesAfterFirst = false
        waitUntil("main 的第一頁") { self.selectedSubject == "main 0" }
        history.beginSearch()
        type(String(SearchableGitRepository.mainSHA(900).prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
        waitUntil("還能往下載入") { self.selectedSubject == "main 900" }
    }

    // MARK: - 輔助

    private func jump(toSHA sha: String) {
        history.beginSearch()
        type(String(sha.prefix(8)))
        press(#selector(NSResponder.insertNewline(_:)))
    }

    private func logTable() throws -> NSTableView {
        try XCTUnwrap(descendants(of: NSTableView.self, in: history.view).first { $0.accessibilityLabel() == "Commit 清單" })
    }

    /// 選取列的上緣離日誌可見範圍上緣多遠；0 是最上面。
    private var selectedRowOffset: CGFloat? {
        guard let table = try? logTable(), table.selectedRow >= 0 else { return nil }
        return table.rect(ofRow: table.selectedRow).minY - table.visibleRect.minY
    }

    private var selectedSubject: String? { history.selectedCommit?.subject }

    private func branchButton() throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: history.view)
            .first { $0.accessibilityLabel()?.hasPrefix("檢視的分支") == true && !$0.isHiddenOrHasHiddenAncestor })
    }

    /// 畫出 `view` 的一塊，數出現幾種顏色（取樣）；只有底色時是 1。
    private func colorCount(in view: NSView, rect: NSRect) throws -> Int {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        var colors: Set<String> = []
        for x in stride(from: rect.minX + 2, to: rect.maxX - 2, by: 1) {
            for y in stride(from: rect.minY + 2, to: rect.maxY - 2, by: 1) {
                let top = view.isFlipped ? y : view.bounds.height - y
                guard let color = rep.colorAt(x: Int(x * scale), y: Int(top * scale))?.usingColorSpace(.sRGB) else { continue }
                colors.insert(String(format: "%.1f %.1f %.1f", color.redComponent, color.greenComponent, color.blueComponent))
            }
        }
        return colors.count
    }

    private func type(_ text: String) {
        history.refField.textField.stringValue = text
        history.refField.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: history.refField.textField))
    }

    private func press(_ command: Selector) {
        XCTAssertTrue(history.refField.control(history.refField.textField, textView: NSTextView(), doCommandBy: command))
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

/// main 有 6,000 筆；`Feat/G-651`（本機與遠端）有自己的一筆；另有一筆沒有任何分支包含。
private final class SearchableGitRepository: GitRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var _holds = false
    private var _refsCount = 0
    var holdsPagesAfterFirst: Bool {
        get { lock.withLock { _holds } }
        set { lock.withLock { _holds = newValue } }
    }
    /// 找到的 commit 標題改成很長的一句。
    var longSubject: Bool {
        get { lock.withLock { _longSubject } }
        set { lock.withLock { _longSubject = newValue } }
    }
    private var _longSubject = false
    var refsCount: Int { lock.withLock { _refsCount } }

    static func mainSHA(_ index: Int) -> String { String(format: "%08x", 0x1000_0000 + index) + String(repeating: "1", count: 32) }
    static func sideSHA(_ index: Int) -> String { String(format: "%08x", 0x2000_0000 + index) + String(repeating: "2", count: 32) }
    static let orphanSHA = String(repeating: "c", count: 40)

    private static func commit(_ sha: String, _ subject: String, parents: [String] = []) -> GitCommit {
        GitCommit(sha: sha, parents: parents, authorName: "W", authorEmail: "w@x",
                  authorDate: Date(timeIntervalSince1970: 1_760_000_000), decorations: [], subject: subject)
    }
    private static let main = (0..<6_000).map { commit(mainSHA($0), "main \($0)", parents: $0 < 5_999 ? [mainSHA($0 + 1)] : []) }
    private static let side = [commit(sideSHA(0), "side 0", parents: [mainSHA(10)])] + main.dropFirst(10)
    private static let orphan = [commit(orphanSHA, "orphan", parents: [mainSHA(1)])] + main.dropFirst(1)

    func refs() async throws -> GitRefs {
        lock.withLock { _refsCount += 1 }
        return GitRefs(topLevel: "/work/app", head: .branch("main"), branches: [
            GitBranch(refName: "refs/heads/main", kind: .local),
            GitBranch(refName: "refs/heads/Feat/G-651", kind: .local),
            GitBranch(refName: "refs/remotes/origin/main", kind: .remote),
        ])
    }

    func fetch() async throws {}

    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] {
        while skip > 0, holdsPagesAfterFirst { try await Task.sleep(nanoseconds: 10_000_000) }
        let all = switch ref {
        case "refs/heads/Feat/G-651": Self.side
        case Self.orphanSHA: Self.orphan
        default: Self.main
        }
        return Array(all.dropFirst(skip).prefix(limit))
    }

    func commits(matching abbreviatedSHA: String) async throws -> [GitCommitMatch] {
        let mainRefs = ["HEAD", "refs/heads/main", "refs/remotes/origin/main"]
        let all = Self.main.map { GitCommitMatch(commit: $0, containingRefs: mainRefs) } + [
            GitCommitMatch(commit: Self.side[0], containingRefs: ["refs/heads/Feat/G-651", "refs/remotes/origin/Feat/G-651", "refs/tags/v1"]),
            GitCommitMatch(
                commit: longSubject
                    ? Self.commit(Self.orphanSHA, String(repeating: "Even out pane header buttons ", count: 8)) : Self.orphan[0],
                containingRefs: []),
        ]
        return all.filter { $0.commit.sha.hasPrefix(abbreviatedSHA.lowercased()) }
    }

    func commitDetail(sha: String) async throws -> GitCommitDetail {
        let commit = try XCTUnwrap((Self.main + Self.side.prefix(1) + Self.orphan.prefix(1)).first { $0.sha == sha })
        return GitCommitDetail(commit: commit, message: commit.subject, changes: [])
    }
    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff { GitDiff(lines: [], isBinary: false, isTruncated: false) }
    func tree(sha: String, directory: String) async throws -> [GitTreeEntry] { [] }
    func fileContent(sha: String, path: String) async throws -> GitFileContent { .binary }
}
