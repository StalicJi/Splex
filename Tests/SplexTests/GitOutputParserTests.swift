import XCTest
@testable import Splex

/// 解析 git 指令輸出：log、decorations、分支、變更檔案、diff、檔案樹。
final class GitOutputParserTests: XCTestCase {
    private let us = "\u{1f}"
    private let nul = "\u{0}"

    // MARK: - log

    func testParsesLogRecordsWithParentsAndDecorations() {
        let output = [
            ["aaa1", "bbb1 ccc1", "Walker", "w@x", "1760000000",
             "HEAD -> refs/heads/develop, refs/remotes/origin/develop", "Merge feat"].joined(separator: us),
            ["bbb1", "", "李小明", "lee@x", "1759990000", "", "Feat(Views): 第一個 commit"].joined(separator: us),
        ].joined(separator: nul) + nul

        let commits = GitOutputParser.commits(fromLog: output)

        XCTAssertEqual(commits.count, 2)
        XCTAssertEqual(commits[0].sha, "aaa1")
        XCTAssertEqual(commits[0].parents, ["bbb1", "ccc1"])
        XCTAssertEqual(commits[0].authorDate, Date(timeIntervalSince1970: 1_760_000_000))
        XCTAssertEqual(commits[0].decorations, [
            GitDecoration(name: "develop", kind: .localBranch, isHead: true),
            GitDecoration(name: "origin/develop", kind: .remoteBranch, isHead: false),
        ])
        XCTAssertEqual(commits[1].parents, [], "root commit 沒有 parent")
        XCTAssertEqual(commits[1].authorName, "李小明")
        XCTAssertEqual(commits[1].subject, "Feat(Views): 第一個 commit")
    }

    func testDecorationsCoverTagsDetachedHeadAndSkipRemoteHeadPointer() {
        XCTAssertEqual(
            GitOutputParser.decorations(from: "HEAD, tag: refs/tags/v1.0, refs/remotes/origin/HEAD, refs/remotes/origin/main"),
            [
                GitDecoration(name: "HEAD", kind: .detachedHead, isHead: true),
                GitDecoration(name: "v1.0", kind: .tag, isHead: false),
                GitDecoration(name: "origin/main", kind: .remoteBranch, isHead: false),
            ])
        XCTAssertEqual(GitOutputParser.decorations(from: ""), [])
    }

    func testCommitWithMessageKeepsFullBodyAndUsesFirstLineAsSubject() {
        let output = ["aaa1", "bbb1", "W", "w@x", "1760000000", "",
                      "Feat: 標題\n\n1. 第一點\n2. 第二點\n"].joined(separator: us) + nul

        let parsed = GitOutputParser.commitWithMessage(from: output)

        XCTAssertEqual(parsed?.0.subject, "Feat: 標題")
        XCTAssertEqual(parsed?.1, "Feat: 標題\n\n1. 第一點\n2. 第二點")
    }

    // MARK: - refs

    func testBranchesListLocalFirstAndSkipRemoteHead() {
        let output = """
            refs/heads/main
            refs/remotes/origin/HEAD
            refs/remotes/origin/main
            refs/heads/feat/ui

            """
        let branches = GitOutputParser.branches(fromRefList: output)
        XCTAssertEqual(branches.map(\.name), ["main", "feat/ui", "origin/main"])
        XCTAssertEqual(branches.map(\.kind), [.local, .local, .remote])
        XCTAssertEqual(branches.map(\.lastCommitDate), [nil, nil, nil], "舊格式沒有時間")
    }

    func testBranchesReadLastCommitDate() {
        let output = "refs/heads/main\t1795300000\nrefs/remotes/origin/HEAD\t1795300000\nrefs/remotes/origin/dev\t1700000000\n"
        let branches = GitOutputParser.branches(fromRefList: output)
        XCTAssertEqual(branches.map(\.name), ["main", "origin/dev"])
        XCTAssertEqual(branches.map(\.lastCommitDate), [
            Date(timeIntervalSince1970: 1_795_300_000), Date(timeIntervalSince1970: 1_700_000_000),
        ])
    }

    /// 第三欄是 `%(upstream:track,nobracket)`，第四欄是分支指向的 commit。
    func testBranchesReadBehindCountAndTip() {
        let output = [
            "refs/heads/main\t1795300000\tbehind 3\t\(String(repeating: "a", count: 40))",
            "refs/heads/feat\t1795300000\tahead 2, behind 12\t\(String(repeating: "b", count: 40))",
            "refs/heads/pushed\t1795300000\tahead 1\t\(String(repeating: "c", count: 40))",
            "refs/heads/orphaned\t1795300000\tgone\t\(String(repeating: "d", count: 40))",
            "refs/remotes/origin/main\t1795300000\t\t\(String(repeating: "e", count: 40))",
        ].joined(separator: "\n") + "\n"
        let branches = GitOutputParser.branches(fromRefList: output)
        XCTAssertEqual(branches.map(\.name), ["main", "feat", "pushed", "orphaned", "origin/main"])
        XCTAssertEqual(branches.map(\.behindUpstream), [3, 12, 0, 0, 0])
        XCTAssertEqual(branches.map(\.tip), ["a", "b", "c", "d", "e"].map { String(repeating: $0, count: 40) })
        XCTAssertEqual(branches[4].lastCommitDate, Date(timeIntervalSince1970: 1_795_300_000))
    }

    // MARK: - 變更檔案

    func testFileChangesHandleRenamesSpacesAndChinesePaths() {
        let output = ["M", "a b.txt", "R100", "old/名稱.swift", "new/名稱.swift", "A", "bin.dat", "D", "gone"]
            .joined(separator: nul) + nul

        XCTAssertEqual(GitOutputParser.fileChanges(fromNameStatus: output), [
            GitFileChange(status: .modified, path: "a b.txt", oldPath: nil),
            GitFileChange(status: .renamed, path: "new/名稱.swift", oldPath: "old/名稱.swift"),
            GitFileChange(status: .added, path: "bin.dat", oldPath: nil),
            GitFileChange(status: .deleted, path: "gone", oldPath: nil),
        ])
    }

    // MARK: - diff

    func testDiffClassifiesLines() {
        let output = """
            diff --git a/c.txt b/c.txt
            index 7898192..1b8a6d3 100644
            --- a/c.txt
            +++ b/c.txt
            @@ -1 +1,2 @@
             a
            +y
            -z

            """
        let diff = GitOutputParser.diff(from: output, isTruncated: false)

        XCTAssertEqual(diff.lines.map(\.kind), [
            .fileHeader, .fileHeader, .fileHeader, .fileHeader, .hunkHeader, .context, .addition, .deletion,
        ])
        XCTAssertFalse(diff.isBinary)
    }

    func testDiffDetectsBinaryFiles() {
        let output = """
            diff --git a/bin.dat b/bin.dat
            new file mode 100644
            index 0000000..bdc955b
            Binary files /dev/null and b/bin.dat differ

            """
        XCTAssertTrue(GitOutputParser.diff(from: output, isTruncated: false).isBinary)
    }

    // MARK: - 檔案樹

    func testTreeEntriesPutDirectoriesFirstAndRecognizeSubmodules() {
        let output = [
            "100644 blob 08ae\tc.txt",
            "040000 tree 6e26\td",
            "160000 commit 1234\tVendor/ghostty",
            "100644 blob bdc9\ta b.txt",
        ].joined(separator: nul) + nul

        let entries = GitOutputParser.treeEntries(fromLsTree: output)

        XCTAssertEqual(entries.map(\.path), ["d", "a b.txt", "c.txt", "Vendor/ghostty"])
        XCTAssertEqual(entries.map(\.kind), [.directory, .file, .file, .submodule])
        XCTAssertEqual(entries[3].name, "ghostty")
    }
}
