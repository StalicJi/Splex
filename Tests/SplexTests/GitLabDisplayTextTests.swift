import AppKit
import XCTest
@testable import Splex

final class GitLabDisplayTextTests: XCTestCase {
    private typealias Fixtures = GitLabTestFixtures

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testRelativeTime() {
        let now = date(2026, 11, 12)
        func text(_ secondsAgo: TimeInterval) -> String {
            GitLabDisplayText.relativeTime(now.addingTimeInterval(-secondsAgo), now: now, calendar: calendar)
        }
        XCTAssertEqual(text(30), "剛剛")
        XCTAssertEqual(text(5 * 60), "5 分")
        XCTAssertEqual(text(3 * 3600), "3 時")
        XCTAssertEqual(text(2 * 86_400), "2 天")
        XCTAssertEqual(text(30 * 86_400), "30 天")
        XCTAssertEqual(text(31 * 86_400), "10/12")
        XCTAssertEqual(
            GitLabDisplayText.relativeTime(date(2025, 10, 12), now: now, calendar: calendar),
            "2025/10/12"
        )
    }

    /// 句子裡寫完整：「7 時」會被讀成 7 點。
    func testTimeAgoSpellsOutUnits() {
        let now = date(2026, 11, 12)
        func text(_ secondsAgo: TimeInterval) -> String {
            GitLabDisplayText.timeAgo(now.addingTimeInterval(-secondsAgo), now: now, calendar: calendar)
        }
        XCTAssertEqual(text(30), "剛剛")
        XCTAssertEqual(text(5 * 60), "5 分鐘前")
        XCTAssertEqual(text(7 * 3600), "7 小時前")
        XCTAssertEqual(text(2 * 86_400), "2 天前")
        XCTAssertEqual(text(31 * 86_400), "10/12")
    }

    func testPersonUsesYouForMe() {
        XCTAssertEqual(GitLabDisplayText.person(Fixtures.alice, me: Fixtures.alice), "你")
        XCTAssertEqual(GitLabDisplayText.person(Fixtures.bob, me: Fixtures.alice), "小華")
        XCTAssertEqual(GitLabDisplayText.person(Fixtures.alice, me: nil), "小明")
        let noName = GitLabUser(id: 9, username: "dave", name: nil)
        XCTAssertEqual(GitLabDisplayText.person(noName, me: nil), "dave")
    }

    func testBylineFormats() {
        let now = Date()
        let fiveMinutesAgo = now.addingTimeInterval(-300)
        let assignedToMe = Fixtures.item(author: Fixtures.alice, assignees: [Fixtures.bob], updatedAt: fiveMinutesAgo)
        XCTAssertEqual(
            GitLabDisplayText.byline(for: assignedToMe, me: Fixtures.bob, now: now),
            "小明 開的 · 指派給你 · 5 分鐘前更新"
        )
        let several = Fixtures.item(author: Fixtures.alice, assignees: [Fixtures.bob, Fixtures.alice], updatedAt: fiveMinutesAgo)
        XCTAssertEqual(
            GitLabDisplayText.byline(for: several, me: Fixtures.bob, now: now),
            "小明 開的 · 指派給你、小明 · 5 分鐘前更新"
        )
        let unassigned = Fixtures.item(author: Fixtures.alice, assignees: [], updatedAt: now)
        XCTAssertEqual(
            GitLabDisplayText.byline(for: unassigned, me: nil, now: now),
            "小明 開的 · 未指派 · 剛剛更新"
        )
        XCTAssertEqual(
            GitLabDisplayText.byline(for: assignedToMe, me: nil, now: now),
            "小明 開的 · 指派給小華 · 5 分鐘前更新"
        )
    }

    func testDueDate() {
        XCTAssertEqual(GitLabDisplayText.dueDate("2026-11-20"), "期限 11/20")
        XCTAssertNil(GitLabDisplayText.dueDate("11/20/2026"))
        XCTAssertNil(GitLabDisplayText.dueDate(""))
    }

    @MainActor
    func testSummary() {
        let sections = GitLabSections.make(
            (1...9).map { Fixtures.item(id: $0, kind: .task) } + [Fixtures.item(id: 20, kind: .issue)]
        )
        let fetchedAt = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 10, minute: 42))!
        let summary = GitLabDisplayText.summary(projectName: "api-v2", sections: sections, fetchedAt: fetchedAt)
        XCTAssertEqual(summary.string, "api-v2 · Task 9 · Issue 1 · 10:42 更新")
        for offset in 0..<"api-v2".count {
            XCTAssertEqual(summary.attribute(.font, at: offset, effectiveRange: nil) as? NSFont, Typography.text,
                           "專案名稱整段 Text 字型（第 \(offset) 字）")
        }
        let time = (summary.string as NSString).range(of: "10:42")
        XCTAssertEqual(summary.attribute(.font, at: time.location, effectiveRange: nil) as? NSFont, Typography.data)
        XCTAssertEqual(summary.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .secondaryLabelColor)

        XCTAssertEqual(GitLabDisplayText.summary(projectName: "api-v2", sections: [], fetchedAt: fetchedAt).string,
                       "api-v2 · 10:42 更新", "全部 0 張時只寫專案名稱與時間")
    }

    @MainActor
    func testSummaryCountsOpenOnly() {
        let closedAt = Date(timeIntervalSince1970: 1)
        let sections = GitLabSections.make([
            Fixtures.item(id: 1, kind: .task),
            Fixtures.item(id: 2, kind: .task, isClosed: true, closedAt: closedAt),
            Fixtures.item(id: 3, kind: .issue, isClosed: true, closedAt: closedAt),
        ])
        let fetchedAt = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 10, minute: 42))!
        XCTAssertEqual(
            GitLabDisplayText.summary(projectName: "api-v2", sections: sections, fetchedAt: fetchedAt).string,
            "api-v2 · Task 1 · 10:42 更新", "只算開著的單，0 張開著的類型不顯示")
    }
}
