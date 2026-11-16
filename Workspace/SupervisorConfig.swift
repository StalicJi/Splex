import Foundation

/// 主管用來標示需求狀態的四個 GitLab label。
struct SupervisorLabels: Codable, Equatable, Sendable {
    var needsInfo = "needs-info"
    var queued = "queued"
    var review = "review"
    var blocked = "blocked"

    var all: [String] { [needsInfo, queued, review, blocked] }

    fileprivate var trimmed: SupervisorLabels {
        SupervisorLabels(
            needsInfo: needsInfo.trimmedLine, queued: queued.trimmedLine,
            review: review.trimmedLine, blocked: blocked.trimmedLine)
    }
}

extension SupervisorLabels {
    /// 缺哪個 label 或型別不對就用預設名稱，不讓整份 `supervisor.json` 讀不進來。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SupervisorLabels()
        needsInfo = container.lenientValue(forKey: .needsInfo) ?? defaults.needsInfo
        queued = container.lenientValue(forKey: .queued) ?? defaults.queued
        review = container.lenientValue(forKey: .review) ?? defaults.review
        blocked = container.lenientValue(forKey: .blocked) ?? defaults.blocked
    }
}

/// 主管資料夾 `supervisor.json` 的內容；主管 claude 每輪重讀。
///
/// 屬性名稱就是 JSON key，`SupervisorDefaults.rules` 直接引用這些名稱，改名時要一起改規則。
struct SupervisorConfig: Codable, Equatable, Sendable {
    var schemaVersion = 1
    /// GitLab 專案路徑，例如 `group/app`（不含主機）。
    var gitLabProject: String
    /// GitLab 網址（例如 `https://gitlab.example.com`）。主管資料夾不是 git repo，glab 要靠它才知道連哪台主機。
    var gitLabBaseURL: String = ""
    /// 任務所屬 repo 的主工作目錄；主管在自己的資料夾執行，`splex task new --repo` 要用它。
    var repositoryRoot: String = ""
    var allowedAuthors: [String]
    /// 只看帶這個 label 的 issue；空白代表全部。
    var labelFilter: String = ""
    var pollMinutes = 5
    var maxConcurrent = 2
    var labels = SupervisorLabels()
    /// 檢查失敗時把錯誤丟回工作 agent 的次數；用完就標 blocked。
    var checkRetries = 2
    var supervisorAllow: [String]
    var workerAllow: [String]

    static let pollRange = 1...60
    static let concurrencyRange = 1...5
    static let retriesRange = 0...5

    enum Problem: Error, Equatable {
        case noAuthors
        case pollOutOfRange
        case concurrencyOutOfRange
        case retriesOutOfRange
        case emptyLabel
        case duplicateLabels
    }

    /// 儲存前的整理與檢查：作者與兩份允許清單拆行、去空白、去空行、去重；文字欄位去前後空白。
    func validated() -> Result<SupervisorConfig, Problem> {
        var cleaned = self
        cleaned.gitLabProject = gitLabProject.trimmedLine
        cleaned.gitLabBaseURL = gitLabBaseURL.trimmedLine
        cleaned.repositoryRoot = repositoryRoot.trimmedLine
        cleaned.allowedAuthors = Self.normalizedLines(allowedAuthors)
        cleaned.labelFilter = labelFilter.trimmedLine
        cleaned.labels = labels.trimmed
        cleaned.supervisorAllow = Self.normalizedLines(supervisorAllow)
        cleaned.workerAllow = Self.normalizedLines(workerAllow)

        guard !cleaned.allowedAuthors.isEmpty else { return .failure(.noAuthors) }
        guard Self.pollRange.contains(pollMinutes) else { return .failure(.pollOutOfRange) }
        guard Self.concurrencyRange.contains(maxConcurrent) else { return .failure(.concurrencyOutOfRange) }
        guard Self.retriesRange.contains(checkRetries) else { return .failure(.retriesOutOfRange) }
        let labelNames = cleaned.labels.all
        guard !labelNames.contains(where: \.isEmpty) else { return .failure(.emptyLabel) }
        guard Set(labelNames).count == labelNames.count else { return .failure(.duplicateLabels) }
        return .success(cleaned)
    }

    /// 表單的多行文字框可能整段放進一個元素，所以先拆行再整理；保留第一次出現的順序。
    static func normalizedLines(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values
            .flatMap { $0.components(separatedBy: .newlines) }
            .map(\.trimmedLine)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

extension SupervisorConfig {
    /// 逐欄容錯：使用者會從「開啟資料夾」手改這份檔案，缺欄位或型別不對都用預設值，
    /// 單一欄位壞掉不能讓整份讀不進來（讀不進來時主管停擺，只能「重新產生」蓋掉手改內容）。
    /// 三個數值夾回合法範圍：Splex 依 `maxConcurrent` 把關並行上限，手改成 100 不能照放行。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SupervisorConfig(
            gitLabProject: "", allowedAuthors: [], supervisorAllow: SupervisorDefaults.supervisorAllow,
            workerAllow: SupervisorDefaults.workerAllow(checkCommands: []))
        schemaVersion = container.lenientValue(forKey: .schemaVersion) ?? defaults.schemaVersion
        gitLabProject = container.lenientValue(forKey: .gitLabProject) ?? defaults.gitLabProject
        gitLabBaseURL = container.lenientValue(forKey: .gitLabBaseURL) ?? defaults.gitLabBaseURL
        repositoryRoot = container.lenientValue(forKey: .repositoryRoot) ?? defaults.repositoryRoot
        allowedAuthors = container.lenientValue(forKey: .allowedAuthors) ?? defaults.allowedAuthors
        labelFilter = container.lenientValue(forKey: .labelFilter) ?? defaults.labelFilter
        pollMinutes = Self.clamped(container.lenientValue(forKey: .pollMinutes) ?? defaults.pollMinutes, to: Self.pollRange)
        maxConcurrent = Self.clamped(
            container.lenientValue(forKey: .maxConcurrent) ?? defaults.maxConcurrent, to: Self.concurrencyRange)
        labels = container.lenientValue(forKey: .labels) ?? defaults.labels
        checkRetries = Self.clamped(container.lenientValue(forKey: .checkRetries) ?? defaults.checkRetries, to: Self.retriesRange)
        supervisorAllow = container.lenientValue(forKey: .supervisorAllow) ?? defaults.supervisorAllow
        workerAllow = container.lenientValue(forKey: .workerAllow) ?? defaults.workerAllow
    }

    private static func clamped(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

private extension KeyedDecodingContainer {
    /// 缺欄位或型別不對都回 nil，由呼叫端補預設值。
    func lenientValue<Value: Decodable>(forKey key: Key) -> Value? {
        (try? decodeIfPresent(Value.self, forKey: key)) ?? nil
    }
}

/// Project 與它的主管：資料夾、主管 Workspace、是否暫停敲門。存在 `workspaces.json`。
struct SupervisorBinding: Codable, Equatable, Sendable {
    var directory: String
    /// 主管 Workspace；被關掉或還沒建立時為 nil。
    var workspaceID: WorkspaceID?
    var isPaused = false
}

extension SupervisorBinding {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        directory = try container.decode(String.self, forKey: .directory)
        workspaceID = (try? container.decodeIfPresent(WorkspaceID.self, forKey: .workspaceID)) ?? nil
        isPaused = (try? container.decodeIfPresent(Bool.self, forKey: .isPaused)) ?? false
    }
}

private extension String {
    var trimmedLine: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension SupervisorConfig {
    /// 某個 branch 的 MR 清單網址（含已關閉與已合併）；沒有 GitLab 網址或專案時為 nil。
    /// branch 是 query 的值，`/` 要編成 `%2F`；用 `percentEncodedQueryItems` 才不會被再編碼一次。
    func mergeRequestsURL(sourceBranch: String) -> URL? {
        let base = gitLabBaseURL.trimmedLine.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let project = gitLabProject.trimmedLine.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty, !project.isEmpty, var components = URLComponents(string: "\(base)/\(project)/-/merge_requests")
        else { return nil }
        var valueAllowed = CharacterSet.urlQueryAllowed
        valueAllowed.remove(charactersIn: "/&=+#?")
        guard let encodedBranch = sourceBranch.addingPercentEncoding(withAllowedCharacters: valueAllowed) else { return nil }
        components.percentEncodedQueryItems = [
            URLQueryItem(name: "scope", value: "all"),
            URLQueryItem(name: "state", value: "all"),
            URLQueryItem(name: "source_branch", value: encodedBranch),
        ]
        return components.url
    }
}
