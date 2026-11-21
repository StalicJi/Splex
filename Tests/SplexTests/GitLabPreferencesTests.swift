import XCTest
@testable import Splex

final class GitLabPreferencesTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testValidateAcceptsHTTPAndHTTPS() throws {
        XCTAssertEqual(try GitLabPreferences.validate("http://gitlab.internal").get(), URL(string: "http://gitlab.internal"))
        XCTAssertEqual(try GitLabPreferences.validate("https://gitlab.internal").get(), URL(string: "https://gitlab.internal"))
    }

    func testValidateRejectsOtherSchemesAndMissingHost() {
        XCTAssertEqual(GitLabPreferences.validate("ftp://x"), .failure(.unsupportedScheme))
        XCTAssertEqual(GitLabPreferences.validate("gitlab.internal"), .failure(.unsupportedScheme))
        XCTAssertEqual(GitLabPreferences.validate("http://"), .failure(.missingHost))
    }

    func testEmptyMeansDisabled() {
        XCTAssertEqual(GitLabPreferences.validate("  "), .success(nil))
        XCTAssertEqual(GitLabPreferences.validate(""), .success(nil))
    }

    func testNormalizesPastedURL() throws {
        let url = try GitLabPreferences.validate(" HTTP://10.0.0.5/gitlab/ ").get()
        XCTAssertEqual(url?.absoluteString, "http://10.0.0.5/gitlab")
    }

    func testNeedsATSWarning() {
        XCTAssertTrue(GitLabPreferences.needsATSWarning(URL(string: "http://gitlab.internal")!))
        XCTAssertFalse(GitLabPreferences.needsATSWarning(URL(string: "http://10.0.0.5")!))
        XCTAssertFalse(GitLabPreferences.needsATSWarning(URL(string: "http://[fd00::1]")!))
        XCTAssertFalse(GitLabPreferences.needsATSWarning(URL(string: "http://gitlab.local")!))
        XCTAssertFalse(GitLabPreferences.needsATSWarning(URL(string: "http://gitlab")!))
        XCTAssertFalse(GitLabPreferences.needsATSWarning(URL(string: "https://gitlab.example.com")!))
    }

    func testSavePostsDidChangeOnlyWhenChanged() {
        let preferences = GitLabPreferences(defaults: defaults)
        var postCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: GitLabPreferences.didChange, object: nil, queue: nil
        ) { _ in postCount += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        preferences.save(nil)
        XCTAssertEqual(postCount, 0)
        let url = URL(string: "http://10.0.0.5")!
        preferences.save(url)
        XCTAssertEqual(postCount, 1)
        preferences.save(url)
        XCTAssertEqual(postCount, 1)
        preferences.save(nil)
        XCTAssertEqual(postCount, 2)
    }

    /// 沒存過勾選時跟著網址走：新使用者（沒有網址）不勾，已經填過網址的舊使用者照常啟用。
    func testEnabledFollowsSavedURLUntilToggled() {
        let preferences = GitLabPreferences(defaults: defaults)
        XCTAssertFalse(preferences.isEnabled)
        XCTAssertNil(preferences.activeBaseURL)

        let url = URL(string: "http://10.0.0.5")!
        preferences.save(url)
        XCTAssertTrue(preferences.isEnabled)
        XCTAssertEqual(preferences.activeBaseURL, url)
        XCTAssertNil(defaults.object(forKey: "SplexGitLabEnabled"), "只讀不寫")
    }

    func testSetEnabledKeepsURLAndPostsOnlyWhenChanged() {
        let preferences = GitLabPreferences(defaults: defaults)
        let url = URL(string: "http://10.0.0.5")!
        preferences.save(url)
        var postCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: GitLabPreferences.didChange, object: nil, queue: nil
        ) { _ in postCount += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        preferences.setEnabled(false)
        XCTAssertEqual(postCount, 1)
        XCTAssertFalse(preferences.isEnabled)
        XCTAssertNil(preferences.activeBaseURL)
        XCTAssertEqual(preferences.baseURL, url, "取消勾選不清網址")
        XCTAssertEqual(defaults.object(forKey: "SplexGitLabEnabled") as? Bool, false)

        preferences.setEnabled(false)
        XCTAssertEqual(postCount, 1)

        preferences.setEnabled(true)
        XCTAssertEqual(postCount, 2)
        XCTAssertEqual(preferences.activeBaseURL, url)
    }

    func testEnabledWithoutURLIsNotActive() {
        let preferences = GitLabPreferences(defaults: defaults)
        preferences.setEnabled(true)
        XCTAssertTrue(preferences.isEnabled)
        XCTAssertNil(preferences.activeBaseURL)
    }

    func testBaseURLRoundTrip() {
        let preferences = GitLabPreferences(defaults: defaults)
        XCTAssertNil(preferences.baseURL)
        preferences.save(URL(string: "https://gitlab.internal/sub"))
        XCTAssertEqual(preferences.baseURL?.absoluteString, "https://gitlab.internal/sub")
        XCTAssertEqual(defaults.string(forKey: "SplexGitLabURL"), "https://gitlab.internal/sub")
        preferences.save(nil)
        XCTAssertNil(preferences.baseURL)
    }
}
