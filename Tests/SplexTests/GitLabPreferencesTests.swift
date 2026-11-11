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
