import XCTest
@testable import Splex

/// 對暫存目錄裡的真實 repo 執行 `GitCLIRepository` 的查詢。
final class GitRepositoryTests: XCTestCase {
    private var directory: URL!
    /// 每個 git 指令遞增的時間，讓 commit 時間各不相同，log 的順序才固定。
    private var clock = 1_700_000_000

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexGitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 建立：root commit → rename＋二進位檔 → feat 分支 → merge（no-ff）→ tag。
    private func makeHistory() throws -> GitCLIRepository {
        try git("init", "-q", "-b", "main")
        try write("a b.txt", "a\n")
        try write("d/中文.txt", "x\n")
        try git("add", "-A")
        try git("commit", "-qm", "first")
        try git("mv", "a b.txt", "c.txt")
        try FileManager.default.createFile(
            atPath: directory.appendingPathComponent("bin.dat").path, contents: Data([0, 1, 2]))
        try git("add", "-A")
        try git("commit", "-qm", "second", "-m", "body line")
        try git("checkout", "-qb", "feat")
        try write("c.txt", "a\ny\n")
        try git("commit", "-qam", "feature")
        try git("checkout", "-q", "main")
        try git("merge", "-q", "--no-ff", "feat", "-m", "merge feat")
        try git("tag", "v1")
        return GitCLIRepository(directory: directory.path)
    }

    func testRefsReportHeadAndBranches() async throws {
        let repository = try makeHistory()
        let refs = try await repository.refs()
        XCTAssertEqual(refs.head, .branch("main"))
        XCTAssertEqual(refs.branches.map(\.name), ["feat", "main"])
        XCTAssertEqual(
            URL(fileURLWithPath: refs.topLevel).resolvingSymlinksInPath(), directory.resolvingSymlinksInPath())
    }

    func testLogPagesThroughHistoryWithDecorations() async throws {
        let repository = try makeHistory()

        let firstPage = try await repository.log(ref: "HEAD", skip: 0, limit: 2)
        let secondPage = try await repository.log(ref: "HEAD", skip: 2, limit: 10)

        XCTAssertEqual(firstPage.map(\.subject), ["merge feat", "feature"])
        XCTAssertEqual(secondPage.map(\.subject), ["second", "first"])
        XCTAssertTrue(firstPage[0].decorations.contains(GitDecoration(name: "main", kind: .localBranch, isHead: true)))
        XCTAssertTrue(firstPage[0].decorations.contains(GitDecoration(name: "v1", kind: .tag, isHead: false)))
        XCTAssertEqual(firstPage[0].parents.count, 2)

        let featOnly = try await repository.log(ref: "refs/heads/feat", skip: 0, limit: 10)
        XCTAssertEqual(featOnly.map(\.subject), ["feature", "second", "first"])
    }

    // MARK: - 用編號找 commit

    func testFindsCommitByShortSHAWithContainingRefsHeadFirst() async throws {
        let repository = try makeHistory()
        try git("update-ref", "refs/remotes/origin/main", "main")
        let commits = try await repository.log(ref: "HEAD", skip: 0, limit: 10)
        let second = try XCTUnwrap(commits.first { $0.subject == "second" })

        let matches = try await repository.commits(matching: String(second.sha.prefix(7)).uppercased())

        XCTAssertEqual(matches.map(\.commit.sha), [second.sha], "不分大小寫")
        XCTAssertEqual(matches.first?.commit.subject, "second")
        XCTAssertEqual(matches.first?.containingRefs, [
            "HEAD", "refs/heads/feat", "refs/heads/main", "refs/remotes/origin/main", "refs/tags/v1",
        ])
        let full = try await repository.commits(matching: second.sha)
        XCTAssertEqual(full.map(\.commit.sha), [second.sha], "完整 SHA 也行")
    }

    func testCommitOutsideHeadListsOnlyItsBranch() async throws {
        let repository = try makeHistory()
        try git("checkout", "-qb", "side", "main")
        try write("side.txt", "s\n")
        try git("add", "-A")
        try git("commit", "-qm", "side work")
        try git("checkout", "-q", "main")
        let side = try await repository.log(ref: "refs/heads/side", skip: 0, limit: 1)[0]

        let match = try await repository.commits(matching: side.shortSHA).first

        XCTAssertEqual(match?.containingRefs, ["refs/heads/side"])
    }

    /// amend 前的 commit 還在物件庫裡，但沒有任何 ref 走得到。
    func testUnreachableCommitHasNoContainingRefs() async throws {
        let repository = try makeHistory()
        try write("c.txt", "amended\n")
        try git("commit", "-qam", "before amend")
        let old = try await repository.log(ref: "HEAD", skip: 0, limit: 1)[0]
        try git("commit", "-q", "--amend", "-m", "after amend")

        let matches = try await repository.commits(matching: old.shortSHA)

        XCTAssertEqual(matches.map(\.commit.sha), [old.sha])
        XCTAssertEqual(matches.first?.containingRefs, [])
    }

    /// 編號撞到多個物件時只列 commit：檔案與資料夾（blob、tree）的編號不算。
    func testAmbiguousPrefixListsEveryCommitAndSkipsOtherObjects() async throws {
        try git("init", "-q", "-b", "main")
        // 4 碼共 65536 種，1500 個 commit 一定有撞號的；時間與內容固定，SHA 每次都一樣。fast-import 一次建完。
        let stream = (0..<1_500).map { index in
            let message = "commit \(index)"
            return "commit refs/heads/main\ncommitter T <t@example.com> \(1_700_000_000 + index) +0000\n"
                + "data \(message.utf8.count)\n\(message)\n"
        }.joined()
        try output("fast-import", "--quiet", input: stream)
        let repository = GitCLIRepository(directory: directory.path)
        let all = try output("log", "--format=%H", "main").split(separator: "\n").map(String.init)
        let collided = try XCTUnwrap(Dictionary(grouping: all) { $0.prefix(4) }.values.first { $0.count > 1 })
        let tree = try output("rev-parse", "main^{tree}")

        let matches = try await repository.commits(matching: String(collided[0].prefix(4)))
        XCTAssertEqual(Set(matches.map(\.commit.sha)), Set(collided))

        let treeMatches = try await repository.commits(matching: String(tree.prefix(12)))
        XCTAssertEqual(treeMatches, [], "tree 不是 commit")
    }

    func testInvalidOrUnknownNumbersFindNothing() async throws {
        let repository = try makeHistory()
        for text in ["", "abc", "main", "--all", "HEAD", "zzzz", "0000000", String(repeating: "a", count: 41)] {
            let matches = try await repository.commits(matching: text)
            XCTAssertEqual(matches, [], "「\(text)」不是找得到的編號")
        }
    }

    /// feature 分支的 commit 時間比 parent 還早（時鐘偏差）：預設排序會把 parent A 排在 F 之前，分支圖會錯亂。
    func testLogKeepsChildrenBeforeParentsWhenClocksAreSkewed() async throws {
        try git("init", "-q", "-b", "main")
        clock = 1_700_001_000
        try write("f", "a\n")
        try git("add", "-A")
        try git("commit", "-qm", "A")
        try git("checkout", "-qb", "feat")
        clock = 1_700_000_000
        try write("g", "f\n")
        try git("add", "-A")
        try git("commit", "-qm", "F")
        try git("checkout", "-q", "main")
        clock = 1_700_002_000
        try write("f", "b\n")
        try git("commit", "-qam", "B")
        try git("merge", "-q", "--no-ff", "feat", "-m", "M")

        let subjects = try await GitCLIRepository(directory: directory.path).log(ref: "HEAD", skip: 0, limit: 10)
            .map(\.subject)

        XCTAssertEqual(subjects.first, "M")
        XCTAssertLessThan(try XCTUnwrap(subjects.firstIndex(of: "F")), try XCTUnwrap(subjects.firstIndex(of: "A")),
                          "child F 必須在 parent A 之前")
    }

    func testCommitDetailListsRenamesAndRootCommitFiles() async throws {
        let repository = try makeHistory()
        let commits = try await repository.log(ref: "HEAD", skip: 0, limit: 10)

        let second = try await repository.commitDetail(sha: commits[2].sha)
        XCTAssertEqual(second.message, "second\n\nbody line")
        XCTAssertEqual(Set(second.changes), [
            GitFileChange(status: .renamed, path: "c.txt", oldPath: "a b.txt"),
            GitFileChange(status: .added, path: "bin.dat", oldPath: nil),
        ])

        let root = try await repository.commitDetail(sha: commits[3].sha)
        XCTAssertEqual(Set(root.changes.map(\.path)), ["a b.txt", "d/中文.txt"])
    }

    func testMergeCommitComparesWithFirstParent() async throws {
        let repository = try makeHistory()
        let merge = try await repository.log(ref: "HEAD", skip: 0, limit: 1)[0]

        let detail = try await repository.commitDetail(sha: merge.sha)
        XCTAssertEqual(detail.changes, [GitFileChange(status: .modified, path: "c.txt", oldPath: nil)])

        let diff = try await repository.diff(of: detail.changes[0], in: merge)
        XCTAssertEqual(diff.lines.filter { $0.kind == .addition }.map(\.text), ["+y"])
    }

    func testDiffHandlesRenamesBinaryFilesAndRootCommits() async throws {
        let repository = try makeHistory()
        let commits = try await repository.log(ref: "HEAD", skip: 0, limit: 10)
        let second = try await repository.commitDetail(sha: commits[2].sha)

        let rename = try await repository.diff(
            of: GitFileChange(status: .renamed, path: "c.txt", oldPath: "a b.txt"), in: second.commit)
        XCTAssertTrue(rename.lines.contains { $0.text.hasPrefix("rename from") })

        let binary = try await repository.diff(
            of: GitFileChange(status: .added, path: "bin.dat", oldPath: nil), in: second.commit)
        XCTAssertTrue(binary.isBinary)

        let root = try await repository.diff(
            of: GitFileChange(status: .added, path: "d/中文.txt", oldPath: nil), in: commits[3])
        XCTAssertEqual(root.lines.filter { $0.kind == .addition }.map(\.text), ["+x"])
    }

    func testTreeAndFileContent() async throws {
        let repository = try makeHistory()
        let head = try await repository.log(ref: "HEAD", skip: 0, limit: 1)[0].sha

        let rootEntries = try await repository.tree(sha: head, directory: "")
        XCTAssertEqual(rootEntries.map(\.path), ["d", "bin.dat", "c.txt"])
        let nested = try await repository.tree(sha: head, directory: "d")
        XCTAssertEqual(nested.map(\.path), ["d/中文.txt"])

        let text = try await repository.fileContent(sha: head, path: "c.txt")
        XCTAssertEqual(text, .text("a\ny\n"))
        let binary = try await repository.fileContent(sha: head, path: "bin.dat")
        XCTAssertEqual(binary, .binary)
    }

    func testDetachedAndUnbornHeads() async throws {
        try git("init", "-q", "-b", "main")
        let repository = GitCLIRepository(directory: directory.path)
        let unborn = try await repository.refs()
        XCTAssertEqual(unborn.head, .unborn(branch: "main"))

        try write("f", "1\n")
        try git("add", "-A")
        try git("commit", "-qm", "only")
        try git("checkout", "-q", "--detach")
        let detached = try await repository.refs()
        guard case .detached(let sha) = detached.head else { return XCTFail("應為 detached HEAD") }
        XCTAssertEqual(sha.count, 40)
    }

    // MARK: - 跟遠端同步

    /// 遠端放在 repo 裡的 `remote.git`；本機的 `origin/main` 停在舊的位置，遠端已經多一個 commit、少一個分支。
    private func makeStaleClone() throws -> GitCLIRepository {
        let repository = try makeHistory()
        let remote = directory.appendingPathComponent("remote.git").path
        try git("clone", "-q", "--bare", ".", remote)
        try git("remote", "add", "origin", remote)
        try git("fetch", "-q", "origin")
        try git("branch", "-q", "-u", "origin/main", "main")
        let staleTip = try output("rev-parse", "main")
        try git("checkout", "-qb", "upstream-work")
        try write("c.txt", "a\ny\nz\n")
        try git("commit", "-qam", "pushed by someone else")
        try git("push", "-q", "origin", "upstream-work:main")
        try git("checkout", "-q", "main")
        try git("branch", "-qD", "upstream-work")
        try git("update-ref", "refs/remotes/origin/main", staleTip)
        try git("--git-dir", remote, "update-ref", "-d", "refs/heads/feat")
        return repository
    }

    func testFetchUpdatesRemoteBranchesAndCountsCommitsBehind() async throws {
        let repository = try makeStaleClone()
        let before = try await repository.refs()
        XCTAssertEqual(before.branches.map(\.name), ["feat", "main", "origin/feat", "origin/main"])
        XCTAssertEqual(before.branches.map(\.behindUpstream), [0, 0, 0, 0])
        let localTip = try output("rev-parse", "main")

        try await repository.fetch()

        let after = try await repository.refs()
        XCTAssertEqual(after.branches.map(\.name), ["feat", "main", "origin/main"], "遠端已刪除的分支跟著移除，本機分支留著")
        XCTAssertEqual(after.branches.map(\.behindUpstream), [0, 1, 0])
        XCTAssertEqual(after.branches[1].tip, localTip, "本機分支不動")
        XCTAssertNotEqual(after.branches[2].tip, before.branches[3].tip, "遠端分支更新了")
        XCTAssertNotEqual(after, before)
        let remoteLog = try await repository.log(ref: "refs/remotes/origin/main", skip: 0, limit: 1)
        XCTAssertEqual(remoteLog.map(\.subject), ["pushed by someone else"])
    }

    func testFetchWithoutRemotesSucceeds() async throws {
        let repository = try makeHistory()
        try await repository.fetch()
    }

    func testFetchFailureThrowsAndLeavesLocalRefsReadable() async throws {
        let repository = try makeHistory()
        try git("remote", "add", "origin", directory.appendingPathComponent("missing.git").path)
        do {
            try await repository.fetch()
            XCTFail("應該拋出錯誤")
        } catch {
            guard case .commandFailed = error as? GitError else { return XCTFail("應為 commandFailed，實際為 \(error)") }
        }
        let refs = try await repository.refs()
        XCTAssertEqual(refs.branches.map(\.name), ["feat", "main"])
    }

    func testFetchGivesUpAfterTimeout() async throws {
        let fakeGit = directory.appendingPathComponent("slow-git")
        try "#!/bin/sh\nexec sleep 30\n".write(to: fakeGit, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGit.path)
        var repository = GitCLIRepository(directory: directory.path)
        repository.runner.executable = fakeGit
        repository.fetchTimeout = 0.2
        let start = Date()
        do {
            try await repository.fetch()
            XCTFail("應該逾時")
        } catch {
            guard case .commandFailed = error as? GitError else { return XCTFail("應為 commandFailed，實際為 \(error)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "逾時後結束 git，不會等到它自己結束")
    }

    func testDirectoryOutsideRepositoryThrowsNotARepository() async {
        let repository = GitCLIRepository(directory: directory.path)
        do {
            _ = try await repository.refs()
            XCTFail("應該拋出錯誤")
        } catch {
            XCTAssertEqual(error as? GitError, .notARepository)
        }
    }

    func testMissingExecutableThrowsGitNotFound() async {
        var repository = GitCLIRepository(directory: directory.path)
        repository.runner.executable = URL(fileURLWithPath: "/nonexistent/git")
        do {
            _ = try await repository.refs()
            XCTFail("應該拋出錯誤")
        } catch {
            guard case .gitNotFound = error as? GitError else { return XCTFail("應為 gitNotFound，實際為 \(error)") }
        }
    }

    func testCancellingStopsTheCommand() async throws {
        // 假的 git：直接 exec 成 sleep，結束它就等於結束長時間執行的指令。
        let fakeGit = directory.appendingPathComponent("slow-git")
        try "#!/bin/sh\nexec sleep 30\n".write(to: fakeGit, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGit.path)
        var runner = GitCommandRunner()
        runner.executable = fakeGit
        let task = Task { [runner, directory] in
            try await runner.run(["log"], in: directory!.path)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        let start = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("應該被取消")
        } catch {
            XCTAssertTrue(error is CancellationError, "實際為 \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "取消後應該很快結束，不會等到 sleep 結束")
    }

    // MARK: - 輔助

    private func write(_ path: String, _ content: String) throws {
        let url = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    /// 執行 git 並回傳去掉換行的輸出。
    @discardableResult
    private func output(_ arguments: String..., input: String? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        if let input {
            let file = directory.appendingPathComponent("stdin-\(UUID().uuidString)")
            try input.write(to: file, atomically: true, encoding: .utf8)
            process.standardInput = try FileHandle(forReadingFrom: file)
        }
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) 失敗")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                             "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"] + arguments
        clock += 60
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_AUTHOR_DATE"] = "@\(clock) +0800"
        environment["GIT_COMMITTER_DATE"] = "@\(clock) +0800"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) 失敗")
    }
}
