import XCTest
@testable import Splex

final class GitHubPreferencesTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testToggleAndNotification() {
        let preferences = GitHubPreferences(defaults: defaults)
        XCTAssertFalse(preferences.isEnabled)

        var postCount = 0
        let token = NotificationCenter.default.addObserver(forName: GitHubPreferences.didChange, object: nil, queue: nil) { _ in
            postCount += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        preferences.setEnabled(true)
        XCTAssertTrue(preferences.isEnabled)
        XCTAssertEqual(postCount, 1)

        preferences.setEnabled(true)
        XCTAssertEqual(postCount, 1)
    }
}
