import Foundation

/// 解析 git 指令的輸出。全部是純函式，指令的格式字串也定義在這裡，執行與解析才不會對不上。
///
/// 一律使用 `-z`（NUL 分隔記錄）與 `%x1f`（欄位分隔），檔名含空白、換行或中文都不需要處理跳脫。
enum GitOutputParser {
    static let fieldSeparator: Character = "\u{1f}"
    static let recordSeparator: Character = "\u{0}"

    /// `git log` 的格式：sha、parents、作者、email、作者時間、decorations、標題。
    static let commitFormat = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s"
    /// 單一 commit 的格式：同上，但最後一欄是完整訊息。
    static let commitDetailFormat = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%B"

    // MARK: - log

    /// 解析 `git log -z --decorate=full --format=<commitFormat>`。
    static func commits(fromLog output: String) -> [GitCommit] {
        records(output).compactMap { record in
            let fields = record.split(separator: fieldSeparator, omittingEmptySubsequences: false).map(String.init)
            return commit(from: fields)
        }
    }

    /// 解析 `git log -1 -z --decorate=full --format=<commitDetailFormat>`，回傳 commit 與完整訊息。
    static func commitWithMessage(from output: String) -> (GitCommit, String)? {
        guard let record = records(output).first else { return nil }
        let fields = record.split(separator: fieldSeparator, maxSplits: 6, omittingEmptySubsequences: false)
            .map(String.init)
        guard let commit = commit(from: fields) else { return nil }
        let message = fields[6].trimmingCharacters(in: .whitespacesAndNewlines)
        return (commit, message)
    }

    private static func commit(from fields: [String]) -> GitCommit? {
        guard fields.count >= 7, !fields[0].isEmpty else { return nil }
        return GitCommit(
            sha: fields[0],
            parents: fields[1].split(separator: " ").map(String.init),
            authorName: fields[2],
            authorEmail: fields[3],
            authorDate: Date(timeIntervalSince1970: TimeInterval(fields[4]) ?? 0),
            decorations: decorations(from: fields[5]),
            // 單一 commit 的最後一欄是完整訊息，標題取第一行。
            subject: fields[6].split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "")
    }

    /// 解析 `%D`（搭配 `--decorate=full`），例如 `HEAD -> refs/heads/main, tag: refs/tags/v1, refs/remotes/origin/main`。
    /// 遠端的 `HEAD` 指標（`refs/remotes/origin/HEAD`）沒有資訊量，略過。
    static func decorations(from text: String) -> [GitDecoration] {
        text.components(separatedBy: ", ").compactMap { item in
            var name = item.trimmingCharacters(in: .whitespaces)
            var isHead = false
            if name == "HEAD" {
                return GitDecoration(name: "HEAD", kind: .detachedHead, isHead: true)
            }
            if name.hasPrefix("HEAD -> ") {
                isHead = true
                name.removeFirst("HEAD -> ".count)
            }
            if name.hasPrefix("tag: refs/tags/") {
                return GitDecoration(name: String(name.dropFirst("tag: refs/tags/".count)), kind: .tag, isHead: false)
            }
            if name.hasPrefix("refs/heads/") {
                return GitDecoration(
                    name: String(name.dropFirst("refs/heads/".count)), kind: .localBranch, isHead: isHead)
            }
            if name.hasPrefix("refs/remotes/") {
                let remoteName = String(name.dropFirst("refs/remotes/".count))
                guard !remoteName.hasSuffix("/HEAD") else { return nil }
                return GitDecoration(name: remoteName, kind: .remoteBranch, isHead: false)
            }
            return nil
        }
    }

    // MARK: - refs

    /// 解析 `git for-each-ref --format=%(refname)%09%(committerdate:unix) refs/heads refs/remotes`：
    /// 本機分支在前，遠端的 `HEAD` 指標略過。沒有 tab 與時間的舊格式（只有 refname）也接受。
    static func branches(fromRefList output: String) -> [GitBranch] {
        let all = output.split(separator: "\n").map(String.init).compactMap { line -> GitBranch? in
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let refName = String(fields[0])
            let date = fields.count > 1 ? TimeInterval(fields[1].trimmingCharacters(in: .whitespaces)).map(Date.init(timeIntervalSince1970:)) : nil
            if refName.hasPrefix("refs/heads/") {
                return GitBranch(refName: refName, kind: .local, lastCommitDate: date)
            }
            if refName.hasPrefix("refs/remotes/"), !refName.hasSuffix("/HEAD") {
                return GitBranch(refName: refName, kind: .remote, lastCommitDate: date)
            }
            return nil
        }
        return all.filter { $0.kind == .local } + all.filter { $0.kind == .remote }
    }

    // MARK: - 變更檔案

    /// 解析 `git diff-tree -z -r -M --name-status`：`狀態\0路徑\0`，rename／copy 為 `R100\0舊路徑\0新路徑\0`。
    static func fileChanges(fromNameStatus output: String) -> [GitFileChange] {
        var tokens = records(output)[...]
        var changes: [GitFileChange] = []
        while let code = tokens.popFirst(), let first = tokens.popFirst() {
            let status = fileStatus(code)
            if status == .renamed || status == .copied {
                guard let second = tokens.popFirst() else { break }
                changes.append(GitFileChange(status: status, path: second, oldPath: first))
            } else {
                changes.append(GitFileChange(status: status, path: first, oldPath: nil))
            }
        }
        return changes
    }

    private static func fileStatus(_ code: String) -> GitFileChange.Status {
        switch code.first {
        case "A": .added
        case "M": .modified
        case "D": .deleted
        case "R": .renamed
        case "C": .copied
        case "T": .typeChanged
        default: .other
        }
    }

    // MARK: - diff

    /// 把 unified diff 分類成各種行；`Binary files ... differ` 表示二進位檔。
    static func diff(from output: String, isTruncated: Bool) -> GitDiff {
        var lines: [GitDiffLine] = []
        var isBinary = false
        var inHunk = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("diff --git ") {
                inHunk = false
                lines.append(GitDiffLine(kind: .fileHeader, text: line))
            } else if line.hasPrefix("@@") {
                inHunk = true
                lines.append(GitDiffLine(kind: .hunkHeader, text: line))
            } else if !inHunk {
                if line.hasPrefix("Binary files ") { isBinary = true }
                if !line.isEmpty { lines.append(GitDiffLine(kind: .fileHeader, text: line)) }
            } else if line.hasPrefix("+") {
                lines.append(GitDiffLine(kind: .addition, text: line))
            } else if line.hasPrefix("-") {
                lines.append(GitDiffLine(kind: .deletion, text: line))
            } else {
                lines.append(GitDiffLine(kind: .context, text: line))
            }
        }
        // 輸出最後的換行會多切出一個空行。
        if lines.last == GitDiffLine(kind: .context, text: "") { lines.removeLast() }
        return GitDiff(lines: lines, isBinary: isBinary, isTruncated: isTruncated)
    }

    // MARK: - 檔案樹

    /// 解析 `git ls-tree -z`：`<mode> <type> <object>\t<path>\0`。資料夾排在檔案前面，各自依名稱排序。
    static func treeEntries(fromLsTree output: String) -> [GitTreeEntry] {
        let entries = records(output).compactMap { record -> GitTreeEntry? in
            guard let tab = record.firstIndex(of: "\t") else { return nil }
            let info = record[..<tab].split(separator: " ")
            let path = String(record[record.index(after: tab)...])
            guard info.count >= 2 else { return nil }
            let kind: GitTreeEntry.Kind = switch info[1] {
            case "tree": .directory
            case "commit": .submodule
            default: .file
            }
            return GitTreeEntry(kind: kind, path: path)
        }
        return entries.sorted { lhs, rhs in
            let lhsIsDirectory = lhs.kind == .directory
            let rhsIsDirectory = rhs.kind == .directory
            if lhsIsDirectory != rhsIsDirectory { return lhsIsDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - 私有輔助

    private static func records(_ output: String) -> [String] {
        output.split(separator: recordSeparator).map { String($0).trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
    }
}
