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

    func testGroupsByProjectLatestProjectFirst() throws {
        let items = [
            Fixtures.item(id: 1, projectID: 7, ref: "l1-ems#68", updatedAt: Date(timeIntervalSince1970: 500)),
            Fixtures.item(id: 2, projectID: 9, ref: "go-device-simulator#9", updatedAt: Date(timeIntervalSince1970: 900)),
            Fixtures.item(id: 3, projectID: 7, ref: "l1-ems#65", updatedAt: Date(timeIntervalSince1970: 700)),
            Fixtures.item(id: 4, projectID: 7, ref: "l1-ems#64", updatedAt: Date(timeIntervalSince1970: 100)),
        ]
        let section = try XCTUnwrap(GitLabSections.make(items).first)
        XCTAssertEqual(section.groups.map(\.name), ["go-device-simulator", "l1-ems"], "最近有更新的專案在前")
        XCTAssertEqual(section.groups.map(\.projectID), [9, 7])
        XCTAssertEqual(section.groups[1].items.map(\.id), [3, 1, 4], "組內新到舊")
        XCTAssertEqual(section.items.map(\.id), [2, 3, 1, 4], "items 照畫面順序一組一組排")
    }

    func testSameLatestTimeOrdersProjectsByName() {
        let time = Date(timeIntervalSince1970: 100)
        let items = [
            Fixtures.item(id: 1, projectID: 2, ref: "web#1", updatedAt: time),
            Fixtures.item(id: 2, projectID: 1, ref: "api#2", updatedAt: time),
        ]
        XCTAssertEqual(GitLabSections.make(items).first?.groups.map(\.name), ["api", "web"])
    }

    func testProjectNameAndShortReference() {
        let item = Fixtures.item(ref: "l1-ems#68")
        XCTAssertEqual(GitLabSections.projectName(of: item), "l1-ems")
        XCTAssertEqual(GitLabSections.shortReference(of: item), "#68")
        let odd = Fixtures.item(ref: "no-hash")
        XCTAssertEqual(GitLabSections.projectName(of: odd), "no-hash")
        XCTAssertEqual(GitLabSections.shortReference(of: odd), "no-hash")
    }
}
