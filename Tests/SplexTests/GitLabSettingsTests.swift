import AppKit
import XCTest
@testable import Splex

@MainActor
final class GitLabSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var preferences: GitLabPreferences!
    private var counter: GitLabCallCounter!
    private var settings: SettingsWindowController?
    private let changes = GitLabCallCounter()
    private var changeCount: Int { changes.count }
    private var observer: NSObjectProtocol?

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        preferences = GitLabPreferences(defaults: defaults)
        counter = GitLabCallCounter()
        let changes = changes
        observer = NotificationCenter.default.addObserver(
            forName: GitLabPreferences.didChange, object: nil, queue: nil
        ) { _ in changes.increment() }
    }

    override func tearDown() async throws {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        settings?.close()
        settings = nil
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    private func makeRow(reader: any GitLabTokenReading = GitLabFakeTokenReader(counter: GitLabCallCounter())) -> GitLabSettingsRow {
        GitLabSettingsRow(preferences: preferences, tokenReader: reader)
    }

    private func makeSettings() -> SettingsWindowController {
        let gitHub = makeGitHubSettingsDoubles()
        let controller = SettingsWindowController(
            usageSource: AgentUsageHomeFixture.empty,
            authorization: GitLabDeniedAuthorization(), usageReader: { _ in nil },
            gitLabPreferences: preferences, gitLabTokenReader: GitLabFakeTokenReader(counter: counter),
            gitHubPreferences: gitHub.preferences, gitHubTokenReader: gitHub.tokenReader)
        controller.showWindow(nil)
        settings = controller
        return controller
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }

    func testFieldWidthAndPlaceholder() throws {
        let root = makeSettings().window?.contentView
        let field = try XCTUnwrap(descendants(of: NSTextField.self, in: root)
            .first { $0.placeholderString == "https://gitlab.example.com" })
        let width = try XCTUnwrap(field.constraints.first { $0.firstAttribute == .width })
        XCTAssertEqual(width.constant, 300)

        let grid = try XCTUnwrap(descendants(of: NSGridView.self, in: root).first)
        let buttons = descendants(of: NSButton.self, in: root)
        let notificationBox = try XCTUnwrap(buttons.first { $0.title == "顯示系統通知" })
        let notificationRow = try XCTUnwrap(grid.cell(for: notificationBox)?.row)

        // GitLab、GitHub 兩組同一個樣子：組名和勾選框同一列，GitLab 的網址欄在勾選框下一列。
        let gitLabBox = try XCTUnwrap(buttons.first { $0.title == "使用 GitLab（沿用 Keychain 的 gitlab-token）" })
        let gitHubBox = try XCTUnwrap(buttons.first { $0.title == "使用 GitHub（沿用 gh 的登入）" })
        let gitLabRow = try XCTUnwrap(grid.cell(for: gitLabBox)?.row)
        let gitHubRow = try XCTUnwrap(grid.cell(for: gitHubBox)?.row)
        let fieldRow = try XCTUnwrap(grid.cell(for: field)?.row)
        let labelText = { (row: NSGridRow) in (row.cell(at: 0).contentView as? NSTextField)?.stringValue }
        XCTAssertEqual(labelText(gitLabRow), "GitLab：")
        XCTAssertEqual(labelText(gitHubRow), "GitHub：")
        XCTAssertEqual(grid.index(of: fieldRow), grid.index(of: gitLabRow) + 1)
        XCTAssertGreaterThan(grid.index(of: gitLabRow), grid.index(of: notificationRow))
        XCTAssertEqual(gitLabRow.topPadding, Spacing.gutter)
        XCTAssertEqual(gitHubRow.topPadding, Spacing.gutter)
    }

    /// 第一次使用：沒勾、網址空白、網址欄不能用，「重新檢查」收起來。
    func testNewUserSeesUncheckedEmptyRow() {
        let row = makeRow(reader: GitLabFakeTokenReader(counter: counter))
        XCTAssertEqual(row.checkbox.title, "使用 GitLab（沿用 Keychain 的 gitlab-token）")
        XCTAssertEqual(row.checkbox.state, .off)
        XCTAssertEqual(row.field.stringValue, "")
        XCTAssertFalse(row.field.isEnabled)
        XCTAssertFalse(row.recheckButton.isEnabled)
        XCTAssertTrue(row.recheckButton.isHidden, "停用的文字按鈕看起來像能按，直接收起來")
        XCTAssertEqual(row.statusLine.stringValue, "勾選並填入網址後，GitLab 專案的 Workspace 會顯示指派給你或你開的單。")
        XCTAssertEqual(counter.count, 0)
    }

    func testCheckingWithoutURLEnablesFieldWithoutReadingToken() {
        let row = makeRow(reader: GitLabFakeTokenReader(counter: counter))
        row.checkbox.state = .on
        row.toggle()
        XCTAssertTrue(preferences.isEnabled)
        XCTAssertTrue(row.field.isEnabled)
        XCTAssertFalse(row.recheckButton.isEnabled)
        XCTAssertTrue(row.recheckButton.isHidden)
        XCTAssertEqual(row.statusLine.stringValue, "填入網址後，標題列會出現「我的單」按鈕。")
        XCTAssertNil(row.pendingCheck)
        XCTAssertEqual(counter.count, 0)
    }

    /// 更新前已經填過網址的使用者：視為已勾選，網址照舊顯示。
    func testSavedURLShowsChecked() {
        preferences.save(URL(string: "https://gitlab.example.com"))
        let row = makeRow()
        XCTAssertEqual(row.checkbox.state, .on)
        XCTAssertTrue(row.field.isEnabled)
        XCTAssertEqual(row.field.stringValue, "https://gitlab.example.com")
        XCTAssertTrue(row.recheckButton.isEnabled)
        XCTAssertFalse(row.recheckButton.isHidden)
        XCTAssertEqual(row.statusLine.stringValue, "Keychain 的 gitlab-token：還沒檢查", "打開視窗不讀 token，但要說還沒檢查，不留空白")
    }

    func testUncheckingKeepsURLAndCheckingAgainReadsToken() async {
        preferences.save(URL(string: "https://gitlab.example.com"))
        let row = makeRow(reader: GitLabFakeTokenReader(counter: counter))
        let before = changeCount

        row.checkbox.state = .off
        row.toggle()
        XCTAssertEqual(changeCount, before + 1)
        XCTAssertFalse(preferences.isEnabled)
        XCTAssertEqual(preferences.baseURL, URL(string: "https://gitlab.example.com"), "網址留著")
        XCTAssertFalse(row.field.isEnabled)
        XCTAssertEqual(row.field.stringValue, "https://gitlab.example.com")
        XCTAssertFalse(row.recheckButton.isEnabled)
        XCTAssertEqual(row.statusLine.stringValue, "勾選並填入網址後，GitLab 專案的 Workspace 會顯示指派給你或你開的單。")
        XCTAssertEqual(counter.count, 0)

        row.checkbox.state = .on
        row.toggle()
        await row.pendingCheck?.value
        XCTAssertEqual(counter.count, 1, "勾回來且有網址，檢查一次 token")
        XCTAssertEqual(row.statusLine.stringValue, "Keychain 的 gitlab-token：讀得到")
    }

    func testUncheckingDiscardsUnsavedText() {
        preferences.save(URL(string: "https://gitlab.example.com"))
        let row = makeRow()
        row.field.stringValue = "ftp://x"
        row.checkbox.state = .off
        row.toggle()
        XCTAssertEqual(row.field.stringValue, "https://gitlab.example.com")
        XCTAssertEqual(preferences.baseURL, URL(string: "https://gitlab.example.com"))
        XCTAssertEqual(row.statusLine.stringValue, "勾選並填入網址後，GitLab 專案的 Workspace 會顯示指派給你或你開的單。")
    }

    func testStatusLines() async throws {
        let row = makeRow()
        row.checkbox.state = .on
        row.toggle()
        XCTAssertEqual(row.statusLine.stringValue, "填入網址後，標題列會出現「我的單」按鈕。")
        XCTAssertFalse(row.recheckButton.isEnabled)

        row.field.stringValue = "ftp://x"
        row.commit()
        XCTAssertEqual(row.statusLine.stringValue, "網址要以 http:// 或 https:// 開頭，並包含主機名稱。")

        row.field.stringValue = "http://gitlab.example.com"
        row.commit()
        await row.pendingCheck?.value
        XCTAssertTrue(row.statusLine.stringValue.contains("明文 http 只支援區域網路位址，請改用 https。"))
        XCTAssertTrue(row.statusLine.stringValue.contains("Keychain 的 gitlab-token：讀得到"))
        XCTAssertTrue(row.recheckButton.isEnabled)

        row.field.stringValue = "https://gitlab.example.com"
        row.commit()
        await row.pendingCheck?.value
        XCTAssertEqual(row.statusLine.stringValue, "Keychain 的 gitlab-token：讀得到")

        let missing = GitLabSettingsRow(preferences: preferences, tokenReader: GitLabFailingTokenReader(error: .tokenNotFound))
        await missing.recheck()
        let missingLines = missing.statusLine.stringValue.components(separatedBy: "\n")
        XCTAssertEqual(missingLines.first, "Keychain 的 gitlab-token：讀不到（找不到這筆）")
        XCTAssertEqual(missingLines.count, 3, "接著教怎麼建立，指令自成一行")
        XCTAssertEqual(missingLines.last, #"security add-generic-password -a "$USER" -s gitlab-token -w"#)
        XCTAssertTrue(missing.statusLine.isSelectable, "指令要能選取拷貝")
        let locked = GitLabSettingsRow(preferences: preferences, tokenReader: GitLabFailingTokenReader(error: .keychainUnavailable))
        await locked.recheck()
        XCTAssertEqual(locked.statusLine.stringValue, "Keychain 的 gitlab-token：讀不到（鑰匙圈可能已鎖定）")
    }

    func testInvalidInputKeepsTextAndDoesNotSave() {
        preferences.save(URL(string: "https://old.example.com"))
        let before = changeCount
        let row = makeRow()
        row.field.stringValue = "ftp://x"
        row.commit()
        XCTAssertEqual(row.field.stringValue, "ftp://x")
        XCTAssertEqual(preferences.baseURL, URL(string: "https://old.example.com"))
        XCTAssertEqual(changeCount, before)
    }

    func testValidInputSavesAndChecksToken() async {
        let row = makeRow(reader: GitLabFakeTokenReader(counter: counter))
        row.field.stringValue = "https://gitlab.example.com/"
        row.commit()
        await row.pendingCheck?.value
        XCTAssertEqual(preferences.baseURL, URL(string: "https://gitlab.example.com"))
        XCTAssertEqual(changeCount, 1)
        XCTAssertEqual(counter.count, 1)
    }

    func testOpeningWindowDoesNotReadToken() async throws {
        preferences.save(URL(string: "https://gitlab.example.com"))
        let controller = makeSettings()
        XCTAssertEqual(counter.count, 0)
        let root = controller.window?.contentView
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: root).first { $0.title == "重新檢查" })
        button.performClick(nil)
        for _ in 0..<50 where counter.count == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(counter.count, 1)
    }

    func testOpenAndCloseWindowDoesNotReadToken() {
        preferences.save(URL(string: "https://gitlab.example.com"))
        let controller = makeSettings()
        controller.close()
        XCTAssertEqual(counter.count, 0)
    }

    func testRepeatedCommitWithSameURLReadsTokenOnce() async {
        let row = makeRow(reader: GitLabFakeTokenReader(counter: counter))
        row.field.stringValue = "https://gitlab.example.com"
        row.commit()
        row.commit()
        await row.pendingCheck?.value
        XCTAssertEqual(counter.count, 1)
    }

    func testStaleCheckDoesNotOverwriteStatus() async throws {
        let reader = GitLabGatedTokenReader()
        let row = makeRow(reader: reader)
        row.field.stringValue = "https://a.example.com"
        row.commit()
        let staleCheck = try XCTUnwrap(row.pendingCheck)
        await fulfillment(of: [reader.firstCallStarted], timeout: 5)
        XCTAssertEqual(row.statusLine.stringValue, "Keychain 的 gitlab-token：檢查中…")

        // 第二個網址的檢查立刻回「找不到」；之後才放行第一次（過期）的「讀得到」。
        row.field.stringValue = "https://b.example.com"
        row.commit()
        await row.pendingCheck?.value
        reader.releaseFirstCall()
        await staleCheck.value

        XCTAssertFalse(row.statusLine.stringValue.contains("讀得到"))
        XCTAssertTrue(row.statusLine.stringValue.hasPrefix("Keychain 的 gitlab-token：讀不到（找不到這筆）"))
    }
}

/// 第一次呼叫停住直到 `releaseFirstCall()` 並回傳成功；之後的呼叫立刻回「找不到」。
private final class GitLabGatedTokenReader: GitLabTokenReading, @unchecked Sendable {
    let firstCallStarted = XCTestExpectation(description: "first token read started")
    private let lock = NSLock()
    private var callCount = 0
    private var continuation: CheckedContinuation<Void, Never>?

    private func registerCall() -> Bool {
        lock.lock(); defer { lock.unlock() }
        callCount += 1
        return callCount == 1
    }

    private func store(_ pending: CheckedContinuation<Void, Never>) {
        lock.lock(); defer { lock.unlock() }
        continuation = pending
    }

    func releaseFirstCall() {
        lock.lock(); let pending = continuation; continuation = nil; lock.unlock()
        pending?.resume()
    }

    func read() async throws(GitLabError) -> String {
        guard registerCall() else { throw .tokenNotFound }
        await withCheckedContinuation { (pending: CheckedContinuation<Void, Never>) in
            store(pending)
            firstCallStarted.fulfill()
        }
        return "test-token-not-real"
    }
}

private struct GitLabFailingTokenReader: GitLabTokenReading {
    let error: GitLabError
    func read() async throws(GitLabError) -> String { throw error }
}

@MainActor
private final class GitLabDeniedAuthorization: NotificationAuthorizing {
    func requestAuthorization(completion: @escaping @MainActor (Bool) -> Void) { completion(false) }
    func checkAuthorization(completion: @escaping @MainActor (Bool) -> Void) { completion(false) }
}
