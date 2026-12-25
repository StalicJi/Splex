import Darwin
import Foundation

/// Linked worktree 與主 repo 共用 info/exclude，規則要以新 worktree 裡的 symlink 為準。
struct WorktreeSetupExcludes {
    let repository: String
    let worktree: String
    private let git = GitCommandRunner()

    func ensureLinkIgnored(_ path: String, step: String) async throws {
        guard try await isIgnored(path, in: repository, checkingIndex: true) else {
            throw WorktreeSetupError(step: step, reason: "來源未被 Git 忽略，請先在主 repo 的 .gitignore 忽略這個路徑。")
        }
        if try await isIgnored(path, in: worktree, checkingIndex: false) { return }
        let rule = try Self.rule(for: path, step: step)
        let result = try await git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: worktree)
        var directory = result.text
        if directory.last == "\n" { directory.removeLast() }
        guard directory.hasPrefix("/") else {
            throw WorktreeSetupError(step: step, reason: "無法取得 Git 的共用目錄。")
        }
        let info = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("info", isDirectory: true)
        let exclude = info.appendingPathComponent("exclude")
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
            try Self.append(rule, to: exclude)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WorktreeSetupError(step: step, reason: "無法寫入共用的 info/exclude：\(error.localizedDescription)")
        }
        guard try await isIgnored(path, in: worktree, checkingIndex: false) else {
            throw WorktreeSetupError(step: step, reason: "寫入共用的 info/exclude 後仍未被 Git 忽略。")
        }
    }

    func requireCopyIgnored(_ path: String, step: String) async throws {
        let untracked = try await git.run(
            ["--literal-pathspecs", "ls-files", "--others", "--exclude-standard", "--", path],
            in: worktree, maxOutputBytes: 1)
        guard untracked.data.isEmpty else {
            throw WorktreeSetupError(step: step, reason: "複製內容在新 worktree 未被 Git 忽略。")
        }
    }

    private func isIgnored(_ path: String, in directory: String, checkingIndex: Bool) async throws -> Bool {
        let indexOption = checkingIndex ? [] : ["--no-index"]
        let result = try await git.run(
            ["check-ignore", "-q"] + indexOption + ["--", "./" + path], in: directory, acceptedExitCodes: [0, 1])
        return result.exitCode == 0
    }

    private static func rule(for path: String, step: String) throws -> Data {
        guard !path.utf8.contains(10), !path.utf8.contains(13) else {
            throw WorktreeSetupError(step: step, reason: "含換行的路徑無法寫入單行 Git 忽略規則。")
        }
        // 路徑需按字面比對。結尾空格須跳脫，Git 才不會將它去掉。
        let trailingSpaces = path.lastIndex(where: { $0 != " " }).map { path.index(after: $0) } ?? path.startIndex
        var rule = "/"
        for index in path.indices {
            let character = path[index]
            if "\\*?[]".contains(character) || (character == " " && index >= trailingSpaces) {
                rule.append("\\")
            }
            rule.append(character)
        }
        return Data(rule.utf8)
    }

    private static func append(_ rule: Data, to exclude: URL) throws {
        let fd = open(exclude.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC, mode_t(0o666))
        guard fd >= 0 else { throw fileError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        // 同一個 Git 共用目錄可能由數個 Splex 程序使用，查重與附加須在同一把鎖內。
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw fileError() }
        let contents = try file.readToEnd() ?? Data()
        let exists = contents.split(separator: 10).contains { line in
            line.elementsEqual(rule) || (line.last == 13 && line.dropLast().elementsEqual(rule))
        }
        guard !exists else { return }
        var addition = Data()
        if let last = contents.last, last != 10 { addition.append(10) }
        addition.append(rule)
        addition.append(10)
        do {
            try file.write(contentsOf: addition)
        } catch {
            // 磁碟寫到一半失敗時，盡量復原本次附加的部分。
            try? file.truncate(atOffset: UInt64(contents.count))
            throw error
        }
    }

    private static func fileError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
