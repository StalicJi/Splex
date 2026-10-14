import Foundation

/// 從目錄往上尋找 Git repository，讀出目前的 branch 名稱。
///
/// 直接讀 `.git/HEAD`，不呼叫 `git` 指令；支援 worktree（`.git` 是指向 gitdir 的檔案）。
/// 會讀檔，請在背景執行。
enum GitBranchReader {
    private static let maximumDepth = 32

    /// 回傳 branch 名稱；detached HEAD 時回傳前 7 碼 commit；不在 Git repository 內時回傳 nil。
    static func branch(at directory: String) -> String? {
        var current = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
        for _ in 0..<maximumDepth {
            if let headURL = headFile(in: current) {
                return branchName(fromHead: headURL)
            }
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { return nil }
            current = parent
        }
        return nil
    }

    private static func headFile(in directory: URL) -> URL? {
        let dotGit = directory.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            return dotGit.appendingPathComponent("HEAD")
        }
        // worktree：.git 檔案內容為 "gitdir: <路徑>"。
        guard let content = try? String(contentsOf: dotGit, encoding: .utf8),
              let gitDirPath = content.split(separator: "\n").first?
                .split(separator: ":", maxSplits: 1).last?
                .trimmingCharacters(in: .whitespaces)
        else { return nil }
        let gitDir = gitDirPath.hasPrefix("/")
            ? URL(fileURLWithPath: gitDirPath)
            : directory.appendingPathComponent(gitDirPath)
        return gitDir.appendingPathComponent("HEAD")
    }

    private static func branchName(fromHead headURL: URL) -> String? {
        guard let head = try? String(contentsOf: headURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !head.isEmpty else { return nil }
        let refPrefix = "ref: refs/heads/"
        if head.hasPrefix(refPrefix) {
            return String(head.dropFirst(refPrefix.count))
        }
        return String(head.prefix(7))
    }
}
