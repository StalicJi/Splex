import XCTest
@testable import Splex

/// 清單搜尋框的比對規則：標題、`#編號`（含不帶 `#` 的數字）、標籤；不分大小寫、去前後空白、多個關鍵字要全部符合。
final class IssueSearchTests: XCTestCase {
    private let item = GitLabTestFixtures.item(
        id: 7, iid: 68, ref: "api-v2#68", title: "Login 頁面逾時", labels: ["Backend", "急件"])

    func testMatchesTitle() {
        XCTAssertTrue(IssueSearch.matches(item, query: "頁面"))
        XCTAssertFalse(IssueSearch.matches(item, query: "報表"))
    }

    func testMatchesReferenceWithOrWithoutHash() {
        XCTAssertTrue(IssueSearch.matches(item, query: "#68"))
        XCTAssertTrue(IssueSearch.matches(item, query: "68"))
        XCTAssertFalse(IssueSearch.matches(item, query: "#69"))
        XCTAssertFalse(IssueSearch.matches(item, query: "api-v2"), "專案路徑不在比對範圍")
    }

    func testMatchesLabel() {
        XCTAssertTrue(IssueSearch.matches(item, query: "急件"))
        XCTAssertTrue(IssueSearch.matches(item, query: "backend"))
    }

    func testIgnoresCaseAndSurroundingWhitespace() {
        XCTAssertTrue(IssueSearch.matches(item, query: "  LOGIN  "))
        XCTAssertTrue(IssueSearch.matches(item, query: "BACKEND"))
    }

    func testEveryTermMustMatch() {
        XCTAssertTrue(IssueSearch.matches(item, query: "login backend"), "標題＋標籤")
        XCTAssertTrue(IssueSearch.matches(item, query: "#68  逾時"), "多個空白也算分隔")
        XCTAssertFalse(IssueSearch.matches(item, query: "login 報表"), "有一個關鍵字不符合就不算")
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(IssueSearch.matches(item, query: ""))
        XCTAssertTrue(IssueSearch.matches(item, query: "   "))
        XCTAssertFalse(IssueSearch.isActive("  "))
        XCTAssertTrue(IssueSearch.isActive(" a "))
    }

    func testSectionsKeepOrderAndDropEmptyKinds() {
        let open = GitLabTestFixtures.item(id: 1, ref: "web#1", kind: .task, title: "登入")
        let closed = GitLabTestFixtures.item(id: 2, ref: "web#2", kind: .task, title: "舊的登入", isClosed: true)
        let issue = GitLabTestFixtures.item(id: 3, ref: "web#3", kind: .issue, title: "報表")
        let sections = IssueSearch.sections(of: [closed, issue, open], matching: "登入")
        XCTAssertEqual(sections.map(\.kind), [.task], "沒有符合的類型段不出現")
        XCTAssertEqual(sections.first?.items.map(\.id), [1, 2], "段內仍是先開著後已關閉")
        XCTAssertEqual(sections.first?.openCount, 1)
        XCTAssertEqual(sections.first?.closedCount, 1)
    }
}
