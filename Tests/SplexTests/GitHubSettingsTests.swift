import AppKit
import XCTest
@testable import Splex

/// 可記呼叫次數、可回傳指定結果、可延遲到測試放行的假 gh token reader。
final class GitHubFakeTokenReader: GitLabTokenReading, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var result: Result<String, GitLabError> = .success("test-token-not-real")
    private var gate: CheckedContinuation<Void, Never>?
    private var holds = false
    private var released = false

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls }

    func setResult(_ newResult: Result<String, GitLabError>) {
        lock.lock(); result = newResult; lock.unlock()
    }

    func holdNextRead() {
        lock.lock(); holds = true; released = false; lock.unlock()
    }

    /// 在同一把鎖下標記放行並取出已停住的 continuation；read 還沒停住時，它之後會看到 released 而直接繼續。
    func release() {
        lock.lock()
        released = true
        holds = false
        let pending = gate
        gate = nil
        lock.unlock()
        pending?.resume()
    }

    private func recordCall() -> Bool {
        lock.lock(); defer { lock.unlock() }
        calls += 1
        return holds
    }

    /// 「已放行就立即繼續，否則存起來等 release」在同一個鎖區段內完成，避免和 release 交錯而永遠不被 resume。
    private func parkUntilReleased(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if released {
            lock.unlock()
            continuation.resume()
        } else {
            gate = continuation
            lock.unlock()
        }
    }

    private func currentResult() -> Result<String, GitLabError> {
        lock.lock(); defer { lock.unlock() }
        return result
    }

    func read() async throws(GitLabError) -> String {
        if recordCall() {
            await withCheckedContinuation { parkUntilReleased($0) }
        }
        return try currentResult().get()
    }
}

@MainActor
final class GitHubSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var preferences: GitHubPreferences!
    private var reader: GitHubFakeTokenReader!

    private let uncheckedText = "勾選後，GitHub 專案的 Workspace 會顯示指派給你、你開的或你留過言的 issue。"

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        preferences = GitHubPreferences(defaults: defaults)
        reader = GitHubFakeTokenReader()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    private func makeRow() -> GitHubSettingsRow {
        GitHubSettingsRow(preferences: preferences, tokenReader: reader)
    }

    private func check(_ row: GitHubSettingsRow) async {
        row.checkbox.state = .on
        row.toggle()
        await row.pendingCheck?.value
    }

    func testOpeningDoesNotRunGh() {
        let row = makeRow()
        row.reload()
        XCTAssertEqual(reader.callCount, 0)
        XCTAssertEqual(row.statusLine.stringValue, uncheckedText)
        XCTAssertEqual(row.checkbox.title, "使用 GitHub（沿用 gh 的登入）")
    }

    func testOpeningWhenAlreadyEnabledDoesNotRunGh() {
        preferences.setEnabled(true)
        let row = makeRow()
        row.reload()
        XCTAssertEqual(reader.callCount, 0)
        XCTAssertEqual(row.checkbox.state, .on)
        XCTAssertEqual(row.statusLine.stringValue, "還沒檢查 gh 的登入。", "沒執行 gh 也要說還沒檢查，不留空白")
    }

    func testCheckingRunsGhOnce() async {
        let row = makeRow()
        await check(row)
        XCTAssertEqual(reader.callCount, 1)
        XCTAssertTrue(preferences.isEnabled)
        XCTAssertEqual(row.statusLine.stringValue, "已取得 gh 的登入。")
    }

    func testStatusTexts() async {
        let cases: [(GitLabError, String)] = [
            (.ghNotLoggedIn, "gh 尚未登入：在終端機執行 gh auth login。"),
            (.ghNotFound, "找不到 gh：brew install gh。"),
            (.keychainUnavailable, "無法執行 gh（鑰匙圈鎖定、逾時或無法執行）。"),
        ]
        for (error, text) in cases {
            reader.setResult(.failure(error))
            let row = makeRow()
            await check(row)
            XCTAssertEqual(row.statusLine.stringValue, text)
            XCTAssertTrue(row.statusLine.isSelectable, "指令要能選取拷貝")
        }

        reader.holdNextRead()
        let row = makeRow()
        row.checkbox.state = .on
        row.toggle()
        XCTAssertEqual(row.statusLine.stringValue, "檢查 gh 的登入…")
        reader.release()
        await row.pendingCheck?.value
    }

    func testRecheckOnlyWhenChecked() async {
        let row = makeRow()
        row.reload()
        XCTAssertFalse(row.recheckButton.isEnabled)
        XCTAssertTrue(row.recheckButton.isHidden, "停用的文字按鈕看起來像能按，直接收起來")
        await check(row)
        XCTAssertTrue(row.recheckButton.isEnabled)
        XCTAssertFalse(row.recheckButton.isHidden)
        XCTAssertEqual(row.recheckButton.title, "重新檢查")

        await row.recheck()
        XCTAssertEqual(reader.callCount, 2)

        row.checkbox.state = .off
        row.toggle()
        XCTAssertFalse(row.recheckButton.isEnabled)
        await row.recheck()
        XCTAssertEqual(reader.callCount, 2, "沒勾選時不執行 gh")
    }

    func testStaleCheckDoesNotOverwrite() async {
        reader.holdNextRead()
        let row = makeRow()
        row.checkbox.state = .on
        row.toggle()
        let staleCheck = row.pendingCheck

        row.checkbox.state = .off
        row.toggle()
        reader.release()
        await staleCheck?.value

        XCTAssertFalse(preferences.isEnabled)
        XCTAssertEqual(row.statusLine.stringValue, uncheckedText)
    }
}
