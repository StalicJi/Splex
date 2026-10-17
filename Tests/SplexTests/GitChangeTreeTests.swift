import XCTest
@testable import Splex

/// Changes 分頁左側的資料夾樹：巢狀資料夾、排序、搜尋過濾、rename 比對舊路徑。
final class GitChangeTreeTests: XCTestCase {
    private let changes = [
        GitFileChange(status: .modified, path: "README.md", oldPath: nil),
        GitFileChange(status: .added, path: "apps/frontend/src/page.tsx", oldPath: nil),
        GitFileChange(status: .modified, path: "apps/frontend/src/components/Actions.tsx", oldPath: nil),
        GitFileChange(status: .renamed, path: "UI/GitDiffView.swift", oldPath: "UI/DiffPane.swift"),
    ]

    func testBuildsNestedFoldersWithFoldersBeforeFiles() {
        let tree = GitChangeTree.build(changes)

        XCTAssertEqual(tree.map(\.name), ["apps", "UI", "README.md"], "資料夾在前，各自依名稱排序（不分大小寫）")
        let src = tree[0].children[0].children[0]
        XCTAssertEqual(src.path, "apps/frontend/src")
        XCTAssertEqual(src.children.map(\.name), ["components", "page.tsx"])
        XCTAssertEqual(src.children[1].change?.status, .added)
        XCTAssertTrue(src.isFolder)
        XCTAssertFalse(src.children[1].isFolder)
    }

    func testFilterKeepsParentsOfMatchingFiles() {
        let tree = GitChangeTree.build(changes, filter: "ACTIONS")

        XCTAssertEqual(tree.map(\.name), ["apps"], "沒有符合檔案的資料夾與檔案不顯示")
        XCTAssertEqual(tree[0].children[0].children[0].children.map(\.name), ["components"])
        XCTAssertEqual(tree[0].children[0].children[0].children[0].children.map(\.path),
                       ["apps/frontend/src/components/Actions.tsx"])
    }

    func testFilterMatchesOldPathOfRenamedFiles() {
        XCTAssertEqual(GitChangeTree.build(changes, filter: "diffpane").first?.children.first?.name, "GitDiffView.swift")
        XCTAssertEqual(GitChangeTree.build(changes, filter: "  ").count, 3, "空白搜尋等於沒有過濾")
        XCTAssertEqual(GitChangeTree.build(changes, filter: "nothing"), [])
    }
}
