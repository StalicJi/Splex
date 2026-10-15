import Foundation

/// 一個 Git worktree（包含主要工作目錄）。
struct GitWorktree: Equatable, Sendable {
    let path: String
    /// detached HEAD 時為 nil。
    let branch: String?

    var displayName: String {
        branch ?? "\((path as NSString).lastPathComponent)（detached）"
    }

    /// 解析 `git worktree list --porcelain`：每個 worktree 一段，以空行分隔。bare repository 沒有工作目錄，略過。
    static func parse(porcelain output: String) -> [GitWorktree] {
        output.components(separatedBy: "\n\n").compactMap { block in
            var path: String?
            var branch: String?
            var isBare = false
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") {
                    path = String(line.dropFirst("worktree ".count))
                } else if line.hasPrefix("branch ") {
                    branch = String(line.dropFirst("branch ".count))
                        .replacingOccurrences(of: "refs/heads/", with: "", options: .anchored)
                } else if line == "bare" {
                    isBare = true
                }
            }
            guard let path, !isBare else { return nil }
            return GitWorktree(path: path, branch: branch)
        }
    }

    /// 執行 `git worktree list`。目錄不在 Git repository 內或 git 無法執行時回傳空陣列。
    /// 會啟動子程序，請在背景執行。
    static func list(at directory: String) -> [GitWorktree] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory, "worktree", "list", "--porcelain"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return []
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return parse(porcelain: String(decoding: data, as: UTF8.self))
    }
}
