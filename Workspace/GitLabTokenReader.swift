import Foundation

protocol GitLabTokenReading: Sendable {
    func read() async throws(GitLabError) -> String
}

/// 從 macOS Keychain 讀取 GitLab token（服務名稱 `gitlab-token`）。
struct GitLabTokenReader: GitLabTokenReading {
    private static let itemNotFoundExitCode: Int32 = 44

    let runner: any ProcessRunning
    let account: String

    init(runner: any ProcessRunning = ProcessRunner(), account: String = NSUserName()) {
        self.runner = runner
        self.account = account
    }

    func read() async throws(GitLabError) -> String {
        let result: ProcessResult
        do {
            result = try await runner.run(
                URL(fileURLWithPath: "/usr/bin/security"),
                ["find-generic-password", "-a", account, "-s", "gitlab-token", "-w"],
                timeout: .seconds(5))
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .keychainUnavailable
        }

        switch result.exitCode {
        case 0:
            let token = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty { throw .tokenNotFound }
            return token
        case Self.itemNotFoundExitCode:
            throw .tokenNotFound
        default:
            throw .keychainUnavailable
        }
    }
}
