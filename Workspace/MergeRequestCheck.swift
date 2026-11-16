import Foundation

/// 任務分支在 GitLab 上的 merge 狀態（與 TaskManager 的本機合併前檢查 `MergeCheck` 不同）。
enum MergeRequestOutcome: Equatable, Sendable {
    case merged
    case open
    case closedUnmerged
    /// 有已 merge 的 MR，但 sha 不是任務送出的那個 commit：GitLab 會在 merge 後刪除來源分支，
    /// 同名分支可能帶著新的未 merge 工作，這種情況不能清理任務。
    case mergedOtherCommit
    case notFound

    static func evaluate(_ requests: [GitLabMergeRequestState], commit: String) -> MergeRequestOutcome {
        // locked 是 merge 進行中，視同還開著。
        let isOpen: (GitLabMergeRequestState) -> Bool = { $0.state == "opened" || $0.state == "locked" }
        if requests.contains(where: { $0.state == "merged" && $0.sha == commit }) { return .merged }
        if requests.contains(where: isOpen) { return .open }
        if requests.contains(where: { $0.state == "merged" }) { return .mergedOtherCommit }
        if requests.contains(where: { $0.state == "closed" }) { return .closedUnmerged }
        return .notFound
    }
}

enum MergeCheckError: Error, Equatable {
    case notGitLabProject
    case unavailable(String)
}

protocol MergeRequestChecking: Sendable {
    func check(branch: String, commit: String, repositoryRoot: String) async throws -> MergeRequestOutcome
}

/// 用 repo 的 origin 判斷 GitLab 專案，再查該任務分支的 merge request。
/// resolver 綁在主執行緒，所以整個 struct 隔離在 MainActor；網路請求本身是 async，不會卡住畫面。
@MainActor
struct GitLabMergeChecker: MergeRequestChecking {
    private let resolver: IssueScopeResolver
    private let tokenReader: any GitLabTokenReading
    private let transport: any GitLabTransport
    private let baseURL: @Sendable () -> URL?

    init(
        resolver: IssueScopeResolver, tokenReader: any GitLabTokenReading,
        transport: any GitLabTransport, baseURL: @escaping @Sendable () -> URL?
    ) {
        self.resolver = resolver
        self.tokenReader = tokenReader
        self.transport = transport
        self.baseURL = baseURL
    }

    func check(branch: String, commit: String, repositoryRoot: String) async throws -> MergeRequestOutcome {
        // 沒設定網址是設定問題，不能和「這個 repo 不是 GitLab 專案」混在一起。
        guard let gitLabURL = baseURL() else {
            throw MergeCheckError.unavailable("尚未在 Splex 設定 GitLab 網址")
        }
        let scope = await resolver.scope(
            for: IssueLocation(directory: repositoryRoot, isSSHPane: false),
            settings: IssueScopeSettings(gitLabBaseURL: gitLabURL, isGitHubEnabled: false))
        guard case .project(.gitLab, let projectPath) = scope else {
            throw MergeCheckError.notGitLabProject
        }
        do {
            let token = try await tokenReader.read()
            let client = GitLabClient(baseURL: gitLabURL, token: token, transport: transport)
            let requests = try await client.mergeRequests(projectPath: projectPath, sourceBranch: branch)
            return MergeRequestOutcome.evaluate(requests, commit: commit)
        } catch let error as GitLabError {
            throw MergeCheckError.unavailable(Self.reason(for: error))
        }
    }

    private static func reason(for error: GitLabError) -> String {
        switch error {
        case .tokenNotFound: return "找不到 GitLab token"
        case .keychainUnavailable: return "無法讀取鑰匙圈裡的 GitLab token"
        case .unauthorized: return "GitLab token 無效或已過期"
        case .forbidden: return "GitLab token 沒有權限查詢 merge request"
        case .unreachable(let host): return "連不上 \(host)"
        case .cancelled: return "查詢已取消"
        default: return "GitLab 查詢失敗（\(error)）"
        }
    }
}
