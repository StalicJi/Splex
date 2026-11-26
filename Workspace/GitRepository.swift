import Foundation

/// Git 歷史檢視取得資料的介面。除了 `fetch` 都是唯讀查詢。所有方法都會執行子程序，請在背景呼叫。
protocol GitRepository: Sendable {
    func refs() async throws -> GitRefs
    /// 跟所有遠端同步（`git fetch --all --prune`）：只更新本機記得的遠端分支，不動本機分支、index 與工作目錄。
    /// 連不上、需要輸入密碼或太久沒回應都會拋出錯誤；沒有設定遠端時什麼都不做。
    func fetch() async throws
    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit]
    /// 用 SHA 或它的前幾碼（至少 4 碼）找 commit；撞號時全部回傳，不是編號或找不到時回傳空陣列。
    func commits(matching abbreviatedSHA: String) async throws -> [GitCommitMatch]
    func commitDetail(sha: String) async throws -> GitCommitDetail
    /// 單一檔案在這個 commit 的變更；merge commit 和第一個 parent 比較。
    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff
    /// 資料夾裡的項目；`directory` 為空字串表示根目錄。
    func tree(sha: String, directory: String) async throws -> [GitTreeEntry]
    func fileContent(sha: String, path: String) async throws -> GitFileContent
}

/// 以 `git` 指令實作的 `GitRepository`。
struct GitCLIRepository: GitRepository {
    static let maximumDiffBytes = 1_000_000
    static let maximumDiffLines = 5_000
    static let maximumFileBytes = 1_000_000
    /// 判斷二進位檔時檢查的前段長度（和 git 自己的判斷方式相同）。
    private static let binaryProbeBytes = 8_000

    let directory: String
    var runner = GitCommandRunner()
    /// `fetch` 最多等這麼久；VPN 沒開時連線要一分多鐘才會自己放棄。
    var fetchTimeout: TimeInterval = 30

    func refs() async throws -> GitRefs {
        let topLevel = try await text(["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
        // detached HEAD 時 symbolic-ref 會失敗；還沒有 commit 時 rev-parse 會失敗。
        let symbolicHead = try? await text(["symbolic-ref", "-q", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let headSHA = try? await text(["rev-parse", "-q", "--verify", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let head: GitHead
        if let symbolicHead, !symbolicHead.isEmpty {
            let branch = GitBranch(refName: symbolicHead, kind: .local).name
            head = headSHA == nil ? .unborn(branch: branch) : .branch(branch)
        } else {
            head = .detached(sha: headSHA ?? "")
        }
        let refList = try await text(
            ["for-each-ref", "--format=\(GitOutputParser.branchFormat)", "refs/heads", "refs/remotes"])
        return GitRefs(topLevel: topLevel, head: head, branches: GitOutputParser.branches(fromRefList: refList))
    }

    func fetch() async throws {
        let timeout = fetchTimeout
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                // 會寫入 refs/remotes 與 FETCH_HEAD，要正常取得鎖。
                _ = try await runner.run(["fetch", "--all", "--prune", "--quiet"], in: directory, isReadOnly: false)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw GitError.commandFailed(stderr: "git fetch 超過 \(Int(timeout.rounded(.up))) 秒沒有回應")
            }
            // 先結束的那個決定結果；離開時取消另一個（逾時就結束 git）。
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] {
        let output = try await text([
            // --date-order 保證 child 一定在 parent 之前（commit 時間有偏差時預設排序不保證），分支圖才畫得出來。
            "log", "-z", "--no-color", "--no-show-signature", "--decorate=full", "--date-order",
            "--format=\(GitOutputParser.commitFormat)", "--skip=\(skip)", "-n", "\(limit)", ref, "--",
        ])
        return GitOutputParser.commits(fromLog: output)
    }

    private static let maximumMatches = 20

    func commits(matching abbreviatedSHA: String) async throws -> [GitCommitMatch] {
        let prefix = abbreviatedSHA.lowercased()
        guard GitCommitMatch.looksLikeSHA(prefix) else { return [] }
        // 同一個前綴也可能是檔案、資料夾或附註 tag 的編號；能解成 commit 而且就是它自己的才算。
        let objects = try await text(["rev-parse", "--disambiguate=\(prefix)"]).split(separator: "\n").map(String.init)
        var matches: [GitCommitMatch] = []
        for object in objects where matches.count < Self.maximumMatches {
            try Task.checkCancellation()
            guard let sha = try? await text(["rev-parse", "--verify", "--quiet", "\(object)^{commit}"])
                .trimmingCharacters(in: .whitespacesAndNewlines), sha == object,
                let commit = try await log(ref: sha, skip: 0, limit: 1).first else { continue }
            matches.append(GitCommitMatch(commit: commit, containingRefs: try await refs(containing: sha)))
        }
        return matches
    }

    private func refs(containing sha: String) async throws -> [String] {
        // 還沒有 commit 的 repo 沒有 HEAD；不是祖先時 exit code 是 1。兩種都當作 HEAD 走不到。
        let isInHead = (try? await text(["merge-base", "--is-ancestor", sha, "HEAD"])) != nil
        let refNames = try await text(
            ["for-each-ref", "--contains", sha, "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"])
            .split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/HEAD") }
        return (isInHead ? ["HEAD"] : []) + refNames
    }

    func commitDetail(sha: String) async throws -> GitCommitDetail {
        let metadata = try await text([
            "log", "-1", "-z", "--no-color", "--no-show-signature", "--decorate=full",
            "--format=\(GitOutputParser.commitDetailFormat)", sha, "--",
        ])
        guard let (commit, message) = GitOutputParser.commitWithMessage(from: metadata) else {
            throw GitError.commandFailed(stderr: "無法解析 commit \(sha)")
        }
        let nameStatus = try await text(diffTreeArguments(for: commit) + ["--name-status", "-z"])
        return GitCommitDetail(
            commit: commit, message: message, changes: GitOutputParser.fileChanges(fromNameStatus: nameStatus))
    }

    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff {
        // rename 要同時給新舊路徑，git 才認得出是同一個檔案。
        let paths = [change.oldPath, change.path].compactMap { $0 }
        let output = try await runner.run(
            diffTreeArguments(for: commit) + ["-p", "--no-color", "--no-ext-diff", "--"] + paths,
            in: directory, maxOutputBytes: Self.maximumDiffBytes)
        return Self.limitedDiff(from: output)
    }

    /// 解析 diff 輸出；超過 `maximumDiffLines` 行時只留前段並標成截斷（位元組上限由執行 git 時的 `maxOutputBytes` 負責）。
    static func limitedDiff(from output: GitCommandOutput) -> GitDiff {
        var text = output.text
        var isTruncated = output.isTruncated
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > maximumDiffLines {
            text = lines.prefix(maximumDiffLines).joined(separator: "\n")
            isTruncated = true
        }
        return GitOutputParser.diff(from: text, isTruncated: isTruncated)
    }

    func tree(sha: String, directory treeDirectory: String) async throws -> [GitTreeEntry] {
        var arguments = ["ls-tree", "-z", sha]
        if !treeDirectory.isEmpty { arguments += ["--", treeDirectory + "/"] }
        return GitOutputParser.treeEntries(fromLsTree: try await text(arguments))
    }

    func fileContent(sha: String, path: String) async throws -> GitFileContent {
        let object = "\(sha):\(path)"
        let sizeText = try await text(["cat-file", "-s", object]).trimmingCharacters(in: .whitespacesAndNewlines)
        let size = Int(sizeText) ?? 0
        guard size <= Self.maximumFileBytes else { return .tooLarge(bytes: size) }
        let data = try await runner.run(["cat-file", "-p", object], in: directory).data
        if data.prefix(Self.binaryProbeBytes).contains(0) { return .binary }
        return .text(String(decoding: data, as: UTF8.self))
    }

    // MARK: - 私有輔助

    /// 和第一個 parent 比較；root commit 沒有 parent，改用 `--root` 和空樹比較。
    private func diffTreeArguments(for commit: GitCommit) -> [String] {
        if let parent = commit.parents.first {
            return ["diff-tree", "-r", "-M", "--no-commit-id", parent, commit.sha]
        }
        return ["diff-tree", "-r", "-M", "--no-commit-id", "--root", commit.sha]
    }

    private func text(_ arguments: [String]) async throws -> String {
        try await runner.run(arguments, in: directory).text
    }
}
