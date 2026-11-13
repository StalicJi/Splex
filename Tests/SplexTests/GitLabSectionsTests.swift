import XCTest
@testable import Splex

final class GitLabSectionsTests: XCTestCase {
    private typealias Fixtures = GitLabTestFixtures

    func testOrderTaskIssueThenOthersByName() {
        let items = [
            Fixtures.item(id: 1, kind: .other("epic")),
            Fixtures.item(id: 2, kind: .incident),
            Fixtures.item(id: 3, kind: .issue),
            Fixtures.item(id: 4, kind: .task),
        ]
        let sections = GitLabSections.make(items)
        XCTAssertEqual(sections.map(\.kind), [.task, .issue, .incident, .other("epic")])
    }

    func testEmptySectionsAreOmitted() {
        let sections = GitLabSections.make([Fixtures.item(id: 1, kind: .issue)])
        XCTAssertEqual(sections.map(\.kind), [.issue])
        XCTAssertTrue(GitLabSections.make([]).isEmpty)
    }

    func testItemsNewestFirst() {
        let items = [
            Fixtures.item(id: 1, updatedAt: Date(timeIntervalSince1970: 100)),
            Fixtures.item(id: 2, updatedAt: Date(timeIntervalSince1970: 300)),
            Fixtures.item(id: 3, updatedAt: Date(timeIntervalSince1970: 200)),
        ]
        let section = GitLabSections.make(items).first
        XCTAssertEqual(section?.items.map(\.id), [2, 3, 1])
    }

    func testShortReference() {
        let item = Fixtures.item(ref: "api-v2#68")
        XCTAssertEqual(GitLabSections.shortReference(of: item), "#68")
        let odd = Fixtures.item(ref: "no-hash")
        XCTAssertEqual(GitLabSections.shortReference(of: odd), "no-hash")
    }

    func testOpenBeforeClosed() {
        let at = { (seconds: Double) in Date(timeIntervalSince1970: seconds) }
        let items = [
            Fixtures.item(id: 1, updatedAt: at(500), isClosed: true, closedAt: at(500)),
            Fixtures.item(id: 2, updatedAt: at(100)),
            Fixtures.item(id: 3, updatedAt: at(300)),
            Fixtures.item(id: 4, updatedAt: at(400), isClosed: true, closedAt: at(400)),
        ]
        XCTAssertEqual(GitLabSections.make(items).first?.items.map(\.id), [3, 2, 1, 4])
    }

    func testOpenCount() {
        let items = [
            Fixtures.item(id: 1),
            Fixtures.item(id: 2, isClosed: true, closedAt: Date(timeIntervalSince1970: 1)),
            Fixtures.item(id: 3, isClosed: true, closedAt: Date(timeIntervalSince1970: 1)),
        ]
        let section = GitLabSections.make(items).first
        XCTAssertEqual(section?.items.count, 3)
        XCTAssertEqual(section?.openCount, 1)
    }
}
