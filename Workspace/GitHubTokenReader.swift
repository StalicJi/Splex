import Foundation

/// 透過 `gh auth token` 取得 GitHub token（沿用 gh 的登入）。
struct GitHubTokenReader: GitLabTokenReading {
    static let defaultCandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh"]

    let runner: any ProcessRunning
    let candidates: [String]
    let isUsableExecutable: @Sendable (String) -> Bool

    init(
        runner: any ProcessRunning = ProcessRunner(),
        candidates: [String] = GitHubTokenReader.defaultCandidates,
        isUsableExecutable: @escaping @Sendable (String) -> Bool = GitHubTokenReader.isSafeExecutable
    ) {
        self.runner = runner
        self.candidates = candidates
        self.isUsableExecutable = isUsableExecutable
    }

    func read() async throws(GitLabError) -> String {
        guard let path = candidates.first(where: isUsableExecutable) else { throw .ghNotFound }

        let result: ProcessResult
        do {
            // 只帶 HOME 與固定 PATH，避免 GH_TOKEN、GH_CONFIG_DIR 等環境變數改變 gh 的行為。
            result = try await runner.run(
                URL(fileURLWithPath: path),
                ["auth", "token", "--hostname", "github.com"],
                environment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"],
                timeout: .seconds(5))
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .keychainUnavailable
        }

        let token = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.exitCode == 0, !token.isEmpty { return token }

        // stderr 只用來分類，不顯示給使用者。
        let stderr = result.standardError.lowercased()
        if stderr.contains("keychain") || stderr.contains("security") { throw .keychainUnavailable }
        throw .ghNotLoggedIn
    }

    /// 一般檔案（含指向一般檔案的 symlink）、可執行，且群組與其他人沒有寫入權限。
    /// 目的是不執行可能被其他帳號竄改的程式，因為它能讀到 token。
    static func isSafeExecutable(_ path: String) -> Bool {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: URL(fileURLWithPath: path).resolvingSymlinksInPath().path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let permissions = attributes[.posixPermissions] as? Int
        else { return false }
        return manager.isExecutableFile(atPath: path) && permissions & 0o022 == 0
    }
}
