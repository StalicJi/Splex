import Foundation

/// Git 歷史檢視用的唯讀資料模型，由 `GitRepository` 產生。

/// HEAD 目前的狀態。
enum GitHead: Equatable, Sendable {
    case branch(String)
    case detached(sha: String)
    /// 分支還沒有任何 commit（剛 `git init` 的 repo）。
    case unborn(branch: String)
}

/// 可以檢視歷史的分支。
struct GitBranch: Hashable, Sendable {
    enum Kind: Sendable { case local, remote }

    /// 完整名稱，例如 `refs/heads/main`、`refs/remotes/origin/main`，直接給 `git log` 使用。
    let refName: String
    let kind: Kind
    /// 分支最後一個 commit 的時間（分支面板依它顯示「3 小時前」）；讀不到時為 nil。
    var lastCommitDate: Date? = nil
    /// 落後上游（`git pull` 會拉的那個遠端分支）幾個 commit；沒有設定上游、上游已刪除或沒有落後時為 0。
    /// 依本機記得的遠端分支計算，要先 `fetch` 才是遠端現況。
    var behindUpstream = 0
    /// 分支指向的 commit；同步前後比對它才知道分支有沒有動。
    var tip: String? = nil

    /// 顯示用名稱，例如 `main`、`origin/main`。
    var name: String {
        switch kind {
        case .local: refName.replacingOccurrences(of: "refs/heads/", with: "", options: .anchored)
        case .remote: refName.replacingOccurrences(of: "refs/remotes/", with: "", options: .anchored)
        }
    }
}

struct GitRefs: Equatable, Sendable {
    /// repo 的根目錄。
    let topLevel: String
    let head: GitHead
    let branches: [GitBranch]
}

/// commit 上的標籤：指向這個 commit 的分支、遠端分支與 tag（`git log --decorate` 的內容）。
struct GitDecoration: Hashable, Sendable {
    enum Kind: Sendable { case localBranch, remoteBranch, tag, detachedHead }

    let name: String
    let kind: Kind
    /// HEAD 指向這個分支。
    let isHead: Bool

    /// 給 `git log` 的 ref：點 commit 上的標籤時切到它。
    var refName: String {
        switch kind {
        case .localBranch: "refs/heads/\(name)"
        case .remoteBranch: "refs/remotes/\(name)"
        case .tag: "refs/tags/\(name)"
        case .detachedHead: "HEAD"
        }
    }
}

struct GitCommit: Hashable, Sendable {
    let sha: String
    let parents: [String]
    let authorName: String
    let authorEmail: String
    let authorDate: Date
    let decorations: [GitDecoration]
    let subject: String

    var shortSHA: String { String(sha.prefix(7)) }
}

/// 用編號找到的 commit，以及走得到它的 ref。
struct GitCommitMatch: Equatable, Sendable {
    let commit: GitCommit
    /// 依序是 `HEAD`（走得到時）、本機分支、遠端分支、tag；amend 或 rebase 前的舊 commit 可能一個都沒有。
    let containingRefs: [String]

    /// 看起來像 commit 編號：4～40 碼十六進位（git 自己的短 SHA 也是最少 4 碼）。
    static func looksLikeSHA(_ text: String) -> Bool {
        (4...40).contains(text.count) && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

struct GitCommitDetail: Equatable, Sendable {
    let commit: GitCommit
    /// 完整訊息（含標題與內文）。
    let message: String
    /// 和第一個 parent 比較的變更；root commit 和空樹比較。
    let changes: [GitFileChange]
}

struct GitFileChange: Hashable, Sendable {
    enum Status: Hashable, Sendable {
        case added, modified, deleted, renamed, copied, typeChanged, other

        /// 單字母狀態標示，類似 `git status --short`。
        var letter: String {
            switch self {
            case .added: "A"
            case .modified: "M"
            case .deleted: "D"
            case .renamed: "R"
            case .copied: "C"
            case .typeChanged: "T"
            case .other: "?"
            }
        }
    }

    let status: Status
    let path: String
    /// rename／copy 前的路徑。
    let oldPath: String?
}

struct GitDiffLine: Equatable, Sendable {
    enum Kind: Sendable { case fileHeader, hunkHeader, addition, deletion, context }

    let kind: Kind
    let text: String
}

struct GitDiff: Equatable, Sendable {
    let lines: [GitDiffLine]
    let isBinary: Bool
    let isTruncated: Bool
}

struct GitTreeEntry: Hashable, Sendable {
    enum Kind: Sendable { case file, directory, submodule }

    let kind: Kind
    /// 相對於 repo 根目錄的完整路徑。
    let path: String

    var name: String { (path as NSString).lastPathComponent }
}

enum GitFileContent: Equatable, Sendable {
    case text(String)
    case binary
    case tooLarge(bytes: Int)
}

enum GitError: Error, Equatable {
    case notARepository
    case gitNotFound(detail: String)
    case commandFailed(stderr: String)
}
