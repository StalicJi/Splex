import AppKit
import XCTest
@testable import Splex

/// Git 歷史打開與重新整理時在背景跟遠端同步：先顯示本機現況，同步完有變才重讀；連不上時保留本機資料並提示。
/// 使用假的 `GitRepository`，不執行 git 也不連網路。
@MainActor
final class GitHistoryFetchTests: XCTestCase {
    private var window: NSWindow!
    private var history: GitHistoryViewController!
    private var repository: FetchingGitRepository!
    private var defaults: UserDefaults!
    private static let suite = "SplexGitHistoryFetchTests"
    private static let logCollapsedKey = "SplexGitLogCollapsed"
    private static let notice = "連不上遠端，顯示的是上次同步的狀態"
    private var savedLogCollapsed: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedLogCollapsed = UserDefaults.standard.object(forKey: Self.logCollapsedKey)
        UserDefaults.standard.set(false, forKey: Self.logCollapsedKey)
        defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suite))
        repository = FetchingGitRepository()
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        history?.cancelRequests()
        defaults.removePersistentDomain(forName: Self.suite)
        UserDefaults.standard.set(savedLogCollapsed, forKey: Self.logCollapsedKey)
        try await super.tearDown()
    }

    /// 開一個視窗並等本機的日誌讀完。不能放在 async 的 setUp：在主執行緒的 Task 裡等待，讀取結果永遠套用不到畫面。
    private func open() {
        history = GitHistoryViewController(makeRepository: { [repository] _ in repository! }, recentRefs: GitRecentRefs(defaults: defaults))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = history
        window.setContentSize(NSSize(width: 1000, height: 700))
        history.show(directory: "/work/app")
        waitUntil("讀到本機的日誌") { self.history.selectedCommit?.subject == "local" }
    }

    func testOpeningShowsLocalHistoryFirstThenReloadsAfterFetch() throws {
        repository.holdsFetch = true
        open()
        XCTAssertEqual(repository.fetchCount, 1, "打開就開始同步")
        XCTAssertEqual(behindCount(of: "refs/heads/main"), 0, "同步還沒完成，先顯示本機現況")

        repository.holdsFetch = false
        waitUntil("同步後重讀") { self.behindCount(of: "refs/heads/main") == 2 }
        waitUntil("日誌重讀後留在原本的 commit") { self.repository.logCount == 2 && self.history.selectedCommit?.subject == "local" }
        XCTAssertFalse(visibleTexts.contains(Self.notice))
    }

    func testNothingReloadsWhenFetchChangesNothing() {
        repository.changesOnFetch = false
        open()
        waitUntil("同步完成") { self.repository.finishedFetchCount == 1 }
        spinRunLoop()
        XCTAssertEqual(repository.logCount, 1, "遠端沒有新東西就不重讀日誌，不打斷正在看的內容")
    }

    func testRefreshFetchesAgain() throws {
        repository.changesOnFetch = false
        open()
        waitUntil("第一次同步完成") { self.repository.finishedFetchCount == 1 }

        repository.changesOnFetch = true
        try refreshButton().performClick(nil)
        waitUntil("重新整理也會同步") { self.repository.finishedFetchCount == 2 }
        waitUntil("同步後看得到落後數") { self.behindCount(of: "refs/heads/main") == 2 }
    }

    func testRefreshDuringFetchDoesNotStartAnother() throws {
        repository.holdsFetch = true
        open()
        try refreshButton().performClick(nil)
        waitUntil("重新整理重讀本機") { self.repository.logCount == 2 }
        XCTAssertEqual(repository.fetchCount, 1, "同步還在跑就不重複發出")
        XCTAssertEqual(repository.cancelledFetchCount, 0, "也不會被重新整理取消")

        repository.holdsFetch = false
        waitUntil("原本那次同步照樣完成") { self.behindCount(of: "refs/heads/main") == 2 }
    }

    func testFetchFailureKeepsLocalHistoryAndShowsNotice() throws {
        repository.fetchError = .commandFailed(stderr: "fatal: unable to access 'https://gitlab.example/app.git/': Could not resolve host")
        open()
        waitUntil("顯示提示") { self.visibleTexts.contains(Self.notice) }
        XCTAssertEqual(history.selectedCommit?.subject, "local", "本機的日誌留著")
        XCTAssertEqual(repository.logCount, 1)
        let label = try XCTUnwrap(descendants(of: NSTextField.self, in: history.view).first { $0.stringValue == Self.notice })
        XCTAssertEqual(label.toolTip?.contains("Could not resolve host"), true, "原因寫在 tooltip")

        repository.fetchError = nil
        try refreshButton().performClick(nil)
        waitUntil("連上後提示消失") { !self.visibleTexts.contains(Self.notice) && self.behindCount(of: "refs/heads/main") == 2 }
    }

    func testNotARepositoryShowsNoSyncNotice() {
        repository.isRepository = false
        history = GitHistoryViewController(makeRepository: { [repository] _ in repository! }, recentRefs: GitRecentRefs(defaults: defaults))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = history
        history.show(directory: "/work/plain")
        waitUntil("顯示不是 repo") { self.visibleTexts.contains("這個目錄不是 Git repository。") }
        waitUntil("同步也結束了") { self.repository.fetchCount == 1 }
        spinRunLoop()
        XCTAssertFalse(visibleTexts.contains(Self.notice))
    }

    func testLeavingGitHistoryCancelsFetch() {
        repository.holdsFetch = true
        open()
        history.cancelRequests()
        waitUntil("同步被取消") { self.repository.cancelledFetchCount == 1 }

        repository.holdsFetch = false
        history.show(directory: "/work/app")
        waitUntil("再打開會重新同步") { self.repository.finishedFetchCount == 1 }
    }

    // MARK: - 輔助

    private var visibleTexts: [String] {
        descendants(of: NSTextField.self, in: history.view).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    /// 分支面板上這個分支標示的落後數；面板的內容跟著 Git 歷史目前讀到的 refs。
    private func behindCount(of refName: String) -> Int? {
        history.beginSearch()
        defer { history.refField.onCancel?() }
        return history.branchPicker.model.items.first { $0.refName == refName }?.behind
    }

    private func refreshButton() throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: history.view).first { $0.accessibilityLabel() == "重新整理" })
    }

    private func spinRunLoop() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

/// 同步前 `main` 與 `origin/main` 在同一個 commit；同步成功後 `origin/main` 往前兩個 commit，`main` 落後 2。
private final class FetchingGitRepository: GitRepository, @unchecked Sendable {
    private struct State {
        var holdsFetch = false
        var changesOnFetch = true
        var fetchError: GitError?
        var isRepository = true
        var hasFetched = false
        var fetchCount = 0
        var finishedFetchCount = 0
        var cancelledFetchCount = 0
        var logCount = 0
    }

    private let lock = NSLock()
    private var state = State()

    private func read<Value>(_ keyPath: KeyPath<State, Value>) -> Value { lock.withLock { state[keyPath: keyPath] } }
    private func write<Value>(_ keyPath: WritableKeyPath<State, Value>, _ value: Value) { lock.withLock { state[keyPath: keyPath] = value } }

    /// 同步停在半路，直到設回 false。
    var holdsFetch: Bool {
        get { read(\.holdsFetch) }
        set { write(\.holdsFetch, newValue) }
    }
    var changesOnFetch: Bool {
        get { read(\.changesOnFetch) }
        set { write(\.changesOnFetch, newValue) }
    }
    var fetchError: GitError? {
        get { read(\.fetchError) }
        set { write(\.fetchError, newValue) }
    }
    var isRepository: Bool {
        get { read(\.isRepository) }
        set { write(\.isRepository, newValue) }
    }
    var fetchCount: Int { read(\.fetchCount) }
    var finishedFetchCount: Int { read(\.finishedFetchCount) }
    var cancelledFetchCount: Int { read(\.cancelledFetchCount) }
    var logCount: Int { read(\.logCount) }

    private static let localSHA = String(repeating: "a", count: 40)
    private static let remoteSHA = String(repeating: "b", count: 40)
    private static let local = GitCommit(
        sha: localSHA, parents: [], authorName: "W", authorEmail: "w@x",
        authorDate: Date(timeIntervalSince1970: 1_760_000_000), decorations: [], subject: "local")

    func refs() async throws -> GitRefs {
        guard isRepository else { throw GitError.notARepository }
        let hasFetched = read(\.hasFetched)
        return GitRefs(topLevel: "/work/app", head: .branch("main"), branches: [
            GitBranch(refName: "refs/heads/main", kind: .local, behindUpstream: hasFetched ? 2 : 0, tip: Self.localSHA),
            GitBranch(refName: "refs/remotes/origin/main", kind: .remote, tip: hasFetched ? Self.remoteSHA : Self.localSHA),
        ])
    }

    func fetch() async throws {
        lock.withLock { state.fetchCount += 1 }
        guard isRepository else { throw GitError.notARepository }
        do {
            while holdsFetch { try await Task.sleep(nanoseconds: 10_000_000) }
        } catch {
            lock.withLock { state.cancelledFetchCount += 1 }
            throw error
        }
        if let fetchError { throw fetchError }
        lock.withLock {
            if state.changesOnFetch { state.hasFetched = true }
            state.finishedFetchCount += 1
        }
    }

    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] {
        guard isRepository else { throw GitError.notARepository }
        lock.withLock { state.logCount += 1 }
        return skip == 0 ? [Self.local] : []
    }

    func commits(matching abbreviatedSHA: String) async throws -> [GitCommitMatch] { [] }
    func commitDetail(sha: String) async throws -> GitCommitDetail {
        GitCommitDetail(commit: Self.local, message: "local", changes: [])
    }
    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff { GitDiff(lines: [], isBinary: false, isTruncated: false) }
    func tree(sha: String, directory: String) async throws -> [GitTreeEntry] { [] }
    func fileContent(sha: String, path: String) async throws -> GitFileContent { .binary }
}
