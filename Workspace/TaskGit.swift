import Darwin
import Foundation

/// 任務流程需要的 git 查詢與寫入。所有方法都會執行子程序，請在背景呼叫。
protocol TaskGit: Sendable {
    /// detached HEAD 時回傳 nil。
    func currentBranch(repository: String) async throws -> String?
    func localBranches(repository: String) async throws -> [String]
    func commit(of ref: String, repository: String) async throws -> String
    func branchExists(_ branch: String, repository: String) async throws -> Bool
    func addWorktree(repository: String, path: String, branch: String, baseCommit: String) async throws
    func headBranch(worktree: String) async throws -> String?
    /// 目錄所屬 repo 的主工作目錄；目錄在某個 worktree 裡時也回傳主工作目錄。
    func mainWorktreeRoot(containing directory: String) async throws -> String
    /// 目錄已不存在時改做 `git worktree prune`。
    func removeWorktree(repository: String, path: String) async throws
    /// branch 不存在時不報錯。
    func deleteBranch(_ branch: String, repository: String) async throws

    /// 任務 worktree 目前內容和基底的分岔點比較，含已 commit、未 commit 與未追蹤的檔案。
    func review(worktree: String, baseBranch: String) async throws -> TaskReview
    func reviewDiff(of change: GitFileChange, worktree: String, mergeBase: String) async throws -> GitDiff
    func mainTreeStatus(repository: String) async throws -> MainTreeStatus
    func commitCount(from base: String, to branch: String, repository: String) async throws -> Int
    /// `tip` 有幾個 commit 既不在 `base`、也不在任何遠端追蹤分支（還沒合併、也還沒 push）。
    func unsettledCommitCount(from base: String, to tip: String, repository: String) async throws -> Int
    /// 未 commit 與未追蹤的檔案數。
    func uncommittedCount(worktree: String) async throws -> Int
    /// 查詢被 assume-unchanged 或 skip-worktree 隱藏的工作目錄修改。
    func hiddenWorktreeChanges(worktree: String) async throws -> [String]
    /// 有未 commit 或未追蹤的檔案時全部加入並 commit；沒有時回傳 false。
    func commitAll(worktree: String, message: String) async throws -> Bool
    /// 在主工作目錄 `git merge --squash`，暫存區必須是空的（否則拋 `TaskGitError.stagedChanges`）；
    /// 衝突時先還原，再拋 `TaskGitError.conflicts`。
    func squashMerge(branch: String, repository: String) async throws -> StagedSquash
    /// 還原尚未 commit 的 squash，只動它改到的路徑；別人在這之後暫存或修改的其他檔案不受影響。
    /// 別人又改了同一個檔案時什麼都不動，拋 `TaskGitError.squashModified`。
    func resetMerge(_ squash: StagedSquash, repository: String) async throws
    func commit(repository: String, message: String) async throws

    /// 整個 worktree 內容（含未追蹤、遵守 `.gitignore`）的 tree hash，不動任務自己的 index。
    func worktreeFingerprint(worktree: String) async throws -> String
    /// 兩個 tree 之間有變動的路徑，依路徑排序。
    func changedPaths(from: String, to: String, worktree: String) async throws -> [String]
}

/// 審閱畫面的摘要與變更清單。
struct TaskReview: Equatable, Sendable {
    let mergeBase: String
    /// 依路徑排序；未追蹤的檔案狀態為 `.added`。
    let changes: [GitFileChange]
    let insertions: Int
    let deletions: Int
    /// 基底 branch 在分岔點之後多了幾個 commit。
    let baseAheadCount: Int
}

/// 主工作目錄的狀態，合併前檢查用。
struct MainTreeStatus: Equatable, Sendable {
    let branch: String?
    let stagedPaths: [String]
    let unstagedOrUntrackedPaths: [String]
}

/// 已放進主工作目錄暫存區、還沒 commit 的 squash；還原時用來分辨哪些是合併放進去的、哪些是別人的。
struct StagedSquash: Equatable, Sendable {
    /// 這次合併收進來的任務 commit。
    let commit: String
    /// squash 完成當下整個暫存區的 tree。
    let tree: String
    /// squash 改到的路徑（新增、修改、刪除）。
    let paths: Set<String>
}

enum TaskGitError: Error, Equatable {
    /// 主工作目錄有別人暫存的修改，squash 會和它們混在一起；附上路徑，什麼都沒做。
    case stagedChanges([String])
    /// squash 改到的檔案之後又被改過，還原會蓋掉那些修改；附上路徑，什麼都沒做。
    case squashModified([String])
    /// squash 合併有衝突（已還原），附上衝突的檔案。
    case conflicts([String])
    /// `git worktree add` 回報 branch 或路徑已存在（被 Splex 以外的程序搶先建立），這次沒有留下任何東西；附上 git 的 stderr。
    case alreadyExists(String)
}

/// 審閱畫面交給 `GitChangesPane` 的變更來源。
struct TaskReviewChanges: GitChangeSource {
    let review: TaskReview
    let worktree: String
    let git: TaskGit

    var changes: [GitFileChange] { review.changes }
    var emptyMessage: String { "這個任務還沒有修改。" }

    func diff(of change: GitFileChange) async throws -> GitDiff {
        try await git.reviewDiff(of: change, worktree: worktree, mergeBase: review.mergeBase)
    }
}

/// 以 `git` 指令實作的 `TaskGit`。
struct TaskGitCLI: TaskGit {
    var runner = GitCommandRunner()

    func currentBranch(repository: String) async throws -> String? {
        // detached HEAD 時 symbolic-ref 回傳 1 且沒有輸出。
        let name = try await text(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repository, acceptedExitCodes: [0, 1])
        return name.isEmpty ? nil : name
    }

    func localBranches(repository: String) async throws -> [String] {
        try await text(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repository)
            .split(separator: "\n").map(String.init).sorted()
    }

    func commit(of ref: String, repository: String) async throws -> String {
        try await text(["rev-parse", "--verify", "\(ref)^{commit}"], in: repository)
    }

    func branchExists(_ branch: String, repository: String) async throws -> Bool {
        let output = try await runner.run(
            ["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], in: repository, acceptedExitCodes: [0, 1])
        return output.exitCode == 0
    }

    func addWorktree(repository: String, path: String, branch: String, baseCommit: String) async throws {
        do {
            _ = try await runner.run(["worktree", "add", "-b", branch, path, baseCommit], in: repository, isReadOnly: false)
        } catch GitError.commandFailed(let stderr) where stderr.contains("already exists") {
            // git 以 LC_ALL=C 執行，訊息固定。branch 已存在（a branch named … already exists）時什麼都沒建；
            // 路徑已存在（'…' already exists）時 git 已先建好 -b 的 branch 才檢查路徑，那條 branch 是這次建的，
            // 刪掉它，讓 alreadyExists 一律表示這次沒留下任何東西（資料夾是別人的，不動）。
            if !stderr.contains("a branch named") {
                try? await deleteBranch(branch, repository: repository)
            }
            throw TaskGitError.alreadyExists(stderr)
        }
    }

    func headBranch(worktree: String) async throws -> String? {
        try await currentBranch(repository: worktree)
    }

    func mainWorktreeRoot(containing directory: String) async throws -> String {
        // 所有 worktree 共用主工作目錄的 .git，它的上一層就是主工作目錄；--show-toplevel 只會回傳所在的 worktree。
        let commonDirectory = try await text(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: directory)
        return URL(fileURLWithPath: commonDirectory).deletingLastPathComponent().standardizedFileURL.path
    }

    func removeWorktree(repository: String, path: String) async throws {
        guard FileManager.default.fileExists(atPath: path) else {
            _ = try await runner.run(["worktree", "prune"], in: repository, isReadOnly: false)
            return
        }
        _ = try await runner.run(["worktree", "remove", "--force", path], in: repository, isReadOnly: false)
    }

    func deleteBranch(_ branch: String, repository: String) async throws {
        guard try await branchExists(branch, repository: repository) else { return }
        _ = try await runner.run(["branch", "-D", branch], in: repository, isReadOnly: false)
    }

    // MARK: - 審閱

    func review(worktree: String, baseBranch: String) async throws -> TaskReview {
        let mergeBase = try await text(["merge-base", baseBranch, "HEAD"], in: worktree)
        let tracked = GitOutputParser.fileChanges(
            fromNameStatus: try await runner.run(["diff", "--name-status", "-z", "-M", mergeBase], in: worktree).text)
        let untrackedPaths = try await untrackedFiles(worktree: worktree)
        let untracked = untrackedPaths.map { GitFileChange(status: .added, path: $0, oldPath: nil) }

        var insertions = 0
        var deletions = 0
        for line in try await text(["diff", "--numstat", mergeBase], in: worktree).split(separator: "\n") {
            let fields = line.split(separator: "\t")
            // 二進位檔的行數是「-」，不計入。
            if fields.count >= 2 {
                insertions += Int(fields[0]) ?? 0
                deletions += Int(fields[1]) ?? 0
            }
        }
        insertions += untrackedPaths.reduce(0) { $0 + Self.lineCount(ofFileAt: worktree + "/" + $1) }

        let ahead = Int(try await text(["rev-list", "--count", "\(mergeBase)..\(baseBranch)"], in: worktree)) ?? 0
        return TaskReview(
            mergeBase: mergeBase, changes: (tracked + untracked).sorted { $0.path < $1.path },
            insertions: insertions, deletions: deletions, baseAheadCount: ahead)
    }

    func reviewDiff(of change: GitFileChange, worktree: String, mergeBase: String) async throws -> GitDiff {
        let arguments: [String]
        if change.status == .added {
            // 新增的檔案（含未追蹤）直接和空檔比較；git diff <commit> 看不到未追蹤的檔案。
            arguments = ["diff", "--no-index", "--no-color", "--no-ext-diff", "--", "/dev/null", change.path]
        } else {
            // rename 要同時給新舊路徑，git 才認得出是同一個檔案。
            arguments = ["diff", "--no-color", "--no-ext-diff", "-M", mergeBase, "--"]
                + [change.oldPath, change.path].compactMap { $0 }
        }
        let output = try await runner.run(
            arguments, in: worktree, maxOutputBytes: GitCLIRepository.maximumDiffBytes, acceptedExitCodes: [0, 1])
        return GitCLIRepository.limitedDiff(from: output)
    }

    // MARK: - 合併

    func mainTreeStatus(repository: String) async throws -> MainTreeStatus {
        var staged: [String] = []
        var unstaged: [String] = []
        for entry in try await statusEntries(in: repository) {
            if entry.isStaged { staged.append(entry.path) }
            if entry.isUnstagedOrUntracked { unstaged.append(entry.path) }
        }
        return MainTreeStatus(
            branch: try await currentBranch(repository: repository), stagedPaths: staged,
            unstagedOrUntrackedPaths: unstaged)
    }

    func commitCount(from base: String, to branch: String, repository: String) async throws -> Int {
        Int(try await text(["rev-list", "--count", "\(base)..\(branch)"], in: repository)) ?? 0
    }

    func unsettledCommitCount(from base: String, to tip: String, repository: String) async throws -> Int {
        Int(try await text(["rev-list", "--count", tip, "--not", base, "--remotes"], in: repository)) ?? 0
    }

    func uncommittedCount(worktree: String) async throws -> Int {
        try await statusEntries(in: worktree).count
    }

    func hiddenWorktreeChanges(worktree: String) async throws -> [String] {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("splex-hidden-index-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let index = directory.appendingPathComponent("index")
        let input = directory.appendingPathComponent("paths")
        let indexOutput = try await runner.run(
            ["rev-parse", "--path-format=absolute", "--git-path", "index"], in: worktree)
        let indexPath = String(decoding: indexOutput.data.dropLast(), as: UTF8.self)
        // 保留 index 的 mtime，讓 Git 檢查同一秒、同大小的修改。
        try files.copyItem(at: URL(fileURLWithPath: indexPath), to: index)

        let environment = ["GIT_INDEX_FILE": index.path]
        let config = ["-c", "core.splitIndex=false", "-c", "core.fsmonitor=false"]
        let entries = try await runner.run(config + ["ls-files", "-v", "-z"], in: worktree, environment: environment)
        var hidden: Set<Data> = []
        var assumeUnchanged = Data()
        var skipWorktree = Data()
        for entry in entries.data.split(separator: 0) where entry.count > 2 {
            let tag = entry[entry.startIndex]
            let assume = (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(tag)
            let skip = tag == UInt8(ascii: "S") || tag == UInt8(ascii: "s")
            guard assume || skip else { continue }
            let path = Data(entry.dropFirst(2))
            if skip, try !Self.exists(path, in: worktree) { continue }
            hidden.insert(path)
            // 同時設定兩種標記時，Git 得分兩次取消。
            if assume {
                assumeUnchanged.append(path)
                assumeUnchanged.append(0)
            }
            if skip {
                skipWorktree.append(path)
                skipWorktree.append(0)
            }
        }
        guard !hidden.isEmpty else { return [] }

        for (option, paths) in [("--no-assume-unchanged", assumeUnchanged), ("--no-skip-worktree", skipWorktree)]
            where !paths.isEmpty {
            try paths.write(to: input)
            _ = try await runner.run(config + ["update-index", option, "-z", "--stdin"], in: worktree,
                                     isReadOnly: false, environment: environment, standardInput: input)
        }
        let status = try await runner.run(
            config + ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames"],
            in: worktree, environment: environment)
        return try status.data.split(separator: 0).compactMap { entry in
            guard entry.count > 3, entry[entry.startIndex + 1] != UInt8(ascii: " ") else { return nil }
            let path = Data(entry.dropFirst(3))
            guard hidden.remove(path) != nil else { return nil }
            guard let name = String(data: path, encoding: .utf8) else {
                throw GitError.commandFailed(stderr: "Git 傳回無法以 UTF-8 顯示的檔名。")
            }
            return name
        }.sorted()
    }

    private static func exists(_ path: Data, in worktree: String) throws -> Bool {
        var name = Data((worktree + "/").utf8)
        name.append(path)
        name.append(0)
        var info = stat()
        let result = name.withUnsafeBytes { buffer in
            lstat(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), &info)
        }
        if result == 0 { return true }
        let code = errno
        if code == ENOENT || code == ENOTDIR { return false }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    func commitAll(worktree: String, message: String) async throws -> Bool {
        guard try await uncommittedCount(worktree: worktree) > 0 else { return false }
        _ = try await runner.run(["add", "-A"], in: worktree, isReadOnly: false)
        // 這個 commit 只為了讓 squash 收得到修改，不會出現在基底上；hook 留給最後真正的 commit 執行。
        _ = try await runner.run(["commit", "-q", "--no-verify", "-m", message], in: worktree, isReadOnly: false)
        return true
    }

    func squashMerge(branch: String, repository: String) async throws -> StagedSquash {
        // 快轉的 squash 不會因為暫存區有別的修改而失敗，要自己擋，之後才分得出哪些是 squash 放進去的。
        let staged = try await statusEntries(in: repository).filter(\.isStaged).map(\.path)
        guard staged.isEmpty else { throw TaskGitError.stagedChanges(staged) }
        // 先定下 commit 再合併它：branch 可能在這期間又往前。
        let commit = try await commit(of: "refs/heads/\(branch)", repository: repository)
        do {
            _ = try await runner.run(["merge", "--squash", commit], in: repository, isReadOnly: false)
        } catch {
            let conflicts = try await text(["diff", "--name-only", "--diff-filter=U"], in: repository)
                .split(separator: "\n").map(String.init)
            guard !conflicts.isEmpty else { throw error }
            try await resetAll(repository: repository)
            throw TaskGitError.conflicts(conflicts)
        }
        do {
            let tree = try await runner.run(["write-tree"], in: repository, isReadOnly: false).text
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let paths = try await paths(
                ["diff-index", "--cached", "--name-only", "--no-renames", "-z", "HEAD"], in: repository)
            return StagedSquash(commit: commit, tree: tree, paths: paths)
        } catch {
            try await resetAll(repository: repository)
            throw error
        }
    }

    /// 只用在剛 squash 完、確定暫存區裡沒有別人修改的時候：`reset --merge` 會清掉整個暫存區。
    private func resetAll(repository: String) async throws {
        _ = try await runner.run(["reset", "--merge"], in: repository, isReadOnly: false)
    }

    func resetMerge(_ squash: StagedSquash, repository: String) async throws {
        let stagedSince = try await paths(
            ["diff-index", "--cached", "--name-only", "--no-renames", "-z", squash.tree], in: repository)
        // squash 不會更新 submodule 的工作目錄，那個差異不是別人改的。
        let editedSince = try await paths(
            ["diff", "--name-only", "--no-renames", "--no-ext-diff", "--ignore-submodules=all", "-z"], in: repository)
        let modified = squash.paths.intersection(stagedSince.union(editedSince))
        guard modified.isEmpty else { throw TaskGitError.squashModified(modified.sorted()) }

        if !squash.paths.isEmpty {
            // 路徑可能很多，超過命令列長度上限，改用檔案傳；檔名裡的 `[`、`*` 不當成 pathspec。
            let pathFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("splex-paths-\(UUID().uuidString)")
            try Data(squash.paths.joined(separator: "\0").utf8).write(to: pathFile)
            defer { try? FileManager.default.removeItem(at: pathFile) }
            _ = try await runner.run(
                ["--literal-pathspecs", "restore", "--source=HEAD", "--staged", "--worktree",
                 "--pathspec-from-file=\(pathFile.path)", "--pathspec-file-nul"],
                in: repository, isReadOnly: false)
        }
        // 留著的話，會變成下一次 git commit 預填的訊息。
        let messagePath = try await text(
            ["rev-parse", "--path-format=absolute", "--git-path", "SQUASH_MSG"], in: repository)
        try? FileManager.default.removeItem(atPath: messagePath)
    }

    func commit(repository: String, message: String) async throws {
        let messageFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("splex-commit-\(UUID().uuidString).txt")
        try message.write(to: messageFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: messageFile) }
        _ = try await runner.run(["commit", "-q", "-F", messageFile.path], in: repository, isReadOnly: false)
    }

    // MARK: - 指紋

    func worktreeFingerprint(worktree: String) async throws -> String {
        // 複製一份 index 到暫存檔再 add -A：不動任務的 index，也不和 agent 的 index.lock 衝突。
        // copyItem 保留 mtime；否則 racy-git 會讓同一秒、同大小的修改不進指紋。
        let indexPath = try await text(["rev-parse", "--path-format=absolute", "--git-path", "index"], in: worktree)
        let temporaryIndex = NSTemporaryDirectory() + "splex-index-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: temporaryIndex) }
        if FileManager.default.fileExists(atPath: indexPath) {
            try FileManager.default.copyItem(atPath: indexPath, toPath: temporaryIndex)
        }
        let environment = ["GIT_INDEX_FILE": temporaryIndex]
        _ = try await runner.run(["add", "-A"], in: worktree, isReadOnly: false, environment: environment)
        return try await runner.run(["write-tree"], in: worktree, isReadOnly: false, environment: environment).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func changedPaths(from: String, to: String, worktree: String) async throws -> [String] {
        try await text(["diff-tree", "-r", "--name-only", from, to], in: worktree)
            .split(separator: "\n").map(String.init).sorted()
    }

    // MARK: - 輔助

    /// `git status --porcelain=v1 -z` 的一筆：`XY path`，rename／copy 後面多一筆舊路徑。
    private struct StatusEntry {
        let indexStatus: Character
        let worktreeStatus: Character
        let path: String

        var isStaged: Bool { indexStatus != " " && indexStatus != "?" }
        var isUnstagedOrUntracked: Bool { worktreeStatus != " " }
    }

    private func statusEntries(in directory: String) async throws -> [StatusEntry] {
        let output = try await runner.run(
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"], in: directory).text
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var entries: [StatusEntry] = []
        while let token = tokens.popFirst(), token.count > 3 {
            let characters = Array(token)
            let entry = StatusEntry(indexStatus: characters[0], worktreeStatus: characters[1], path: String(token.dropFirst(3)))
            if entry.indexStatus == "R" || entry.indexStatus == "C" { _ = tokens.popFirst() }
            entries.append(entry)
        }
        return entries
    }

    /// 以 NUL 分隔路徑的指令（`-z`）輸出。
    private func paths(_ arguments: [String], in directory: String) async throws -> Set<String> {
        Set(try await runner.run(arguments, in: directory).text.split(separator: "\0").map(String.init))
    }

    private func untrackedFiles(worktree: String) async throws -> [String] {
        try await runner.run(["ls-files", "--others", "--exclude-standard", "-z"], in: worktree).text
            .split(separator: "\0").map(String.init)
    }

    /// 文字檔的行數；二進位檔（含 NUL）或讀不到時為 0。
    private static func lineCount(ofFileAt path: String) -> Int {
        guard let data = FileManager.default.contents(atPath: path), !data.isEmpty, !data.contains(0) else { return 0 }
        let newlines = data.reduce(0) { $0 + ($1 == UInt8(ascii: "\n") ? 1 : 0) }
        return data.last == UInt8(ascii: "\n") ? newlines : newlines + 1
    }

    private func text(
        _ arguments: [String], in directory: String, acceptedExitCodes: Set<Int32> = [0]
    ) async throws -> String {
        try await runner.run(arguments, in: directory, acceptedExitCodes: acceptedExitCodes).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
