import XCTest
@testable import Splex

final class GitLabPromptTests: XCTestCase {
    private typealias Fixtures = GitLabTestFixtures

    func testPromptFormat() {
        let item = Fixtures.item(title: "準備模擬器 A與設定檔", description: "- [ ] 步驟一")
        let expected = """
        請處理這張 GitLab 單：
        web#65（Task）準備模擬器 A與設定檔
        http://gitlab.internal/group/web/-/work_items/65

        描述：
        - [ ] 步驟一
        """
        XCTAssertEqual(GitLabPrompt.text(for: item), expected)
    }

    func testPromptOmitsEmptyDescription() {
        let expected = """
        請處理這張 GitLab 單：
        web#65（Task）標題
        http://gitlab.internal/group/web/-/work_items/65
        """
        XCTAssertEqual(GitLabPrompt.text(for: Fixtures.item(description: nil)), expected)
        XCTAssertEqual(GitLabPrompt.text(for: Fixtures.item(description: " \n  ")), expected)
    }

    func testGitHubPromptNamesGitHub() {
        let item = Fixtures.item(source: .gitHub, ref: "demo#12", title: "標題", description: "內容")
        let expected = """
        請處理這張 GitHub 單：
        demo#12（Task）標題
        http://gitlab.internal/group/web/-/work_items/65

        描述：
        內容
        """
        XCTAssertEqual(GitLabPrompt.text(for: item), expected)
    }
}
