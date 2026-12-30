import Foundation

enum IssueSource: String, Codable, Sendable {
    case gitLab, gitHub

    var displayName: String {
        switch self {
        case .gitLab: return "GitLab"
        case .gitHub: return "GitHub"
        }
    }
}

/// 作用中終端機的位置：目錄（沒有選取 Workspace 時為 nil）與該窗格是否正在 SSH。
struct IssueLocation: Equatable, Sendable {
    let directory: String?
    let isSSHPane: Bool
}

enum IssueScope: Equatable {
    case noWorkspace
    case resolving
    case project(IssueSource, path: String)
    case sshPane
    case notRepository
    case noOrigin
    case gitUnavailable
    case unsupportedHost(host: String, path: String)
    case gitHubDisabled(path: String)
    case unparsableOrigin(String)
    case failed(reason: String)
}

struct IssueScopeSettings: Equatable, Sendable {
    let gitLabBaseURL: URL?
    let isGitHubEnabled: Bool
}

enum OriginLookup: Equatable, Sendable {
    case url(String)
    case notRepository
    case noOrigin
    case gitUnavailable
    case failed(String)
}

protocol IssueLocationProbing: Sendable {
    func origin(of directory: String) async -> OriginLookup
    func sshHostname(for host: String) async -> String?
}

/// 正式版探測器：用 git 讀 origin、用 `ssh -G` 解析 SSH 別名。
struct IssueLocationProbe: IssueLocationProbing {
    private let runner: any ProcessRunning

    init(runner: any ProcessRunning = ProcessRunner()) {
        self.runner = runner
    }

    func origin(of directory: String) async -> OriginLookup {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .notRepository
        }
        return await withTaskGroup(of: OriginLookup.self) { group in
            group.addTask { await Self.queryOrigin(in: directory) }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return .failed("逾時")
            }
            let first = await group.next() ?? .failed("逾時")
            group.cancelAll()
            return first
        }
    }

    private static func queryOrigin(in directory: String) async -> OriginLookup {
        do {
            let output = try await GitCommandRunner().run(["remote", "get-url", "origin"], in: directory)
            let url = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .url(url)
        } catch let error as GitError {
            return lookup(from: error)
        } catch {
            return .failed("逾時")
        }
    }

    func sshHostname(for host: String) async -> String? {
        // 以 - 開頭的 host 會被 ssh 當成選項，一律不執行。
        guard !host.isEmpty, !host.hasPrefix("-") else { return nil }
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        let result = try? await runner.run(
            URL(fileURLWithPath: "/usr/bin/ssh"), ["-G", host], environment: environment, timeout: .seconds(2))
        guard let result, result.exitCode == 0 else { return nil }
        return Self.hostname(fromSSHConfig: result.standardOutput)
    }

    static func lookup(from error: GitError) -> OriginLookup {
        switch error {
        case .notARepository: return .notRepository
        case .gitNotFound: return .gitUnavailable
        case .commandFailed(let stderr):
            if stderr.contains("No such remote") { return .noOrigin }
            return .failed(stderr.components(separatedBy: "\n").first ?? stderr)
        }
    }

    static func hostname(fromSSHConfig output: String) -> String? {
        for line in output.components(separatedBy: "\n") where line.hasPrefix("hostname ") {
            let value = line.dropFirst("hostname ".count).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value.lowercased()
        }
        return nil
    }
}

@MainActor
final class IssueScopeResolver {
    private let probe: any IssueLocationProbing
    /// 只放 `.url`、`.notRepository`、`.noOrigin`；逾時、failed、gitUnavailable 不快取。
    private var originCache: [String: OriginLookup] = [:]
    private var inFlight: [String: Task<OriginLookup, Never>] = [:]
    /// `ssh -G` 解析成功的 hostname，依原 host 存。
    private var hostCache: [String: String] = [:]

    init(probe: any IssueLocationProbing) {
        self.probe = probe
    }

    func scope(for location: IssueLocation, settings: IssueScopeSettings) async -> IssueScope {
        await scope(for: location, settings: settings, usesOriginCache: true)
    }

    /// 不看快取，重新問一次 git 這個目錄的 origin 並更新快取（使用者可能在 Splex 開著時改了 remote）。
    /// 問不到（逾時、git 失敗）時沿用原本快取的結果，不讓一次失敗蓋掉正常的畫面。
    func recheckedScope(for location: IssueLocation, settings: IssueScopeSettings) async -> IssueScope {
        await scope(for: location, settings: settings, usesOriginCache: false)
    }

    /// 交辦前直接核對 origin，連進行中的清單查詢與 SSH 別名快取都不共用。
    func freshScope(for directory: String, settings: IssueScopeSettings) async -> IssueScope {
        await scope(for: probe.origin(of: directory), settings: settings, usesHostCache: false)
    }

    private func scope(
        for location: IssueLocation, settings: IssueScopeSettings, usesOriginCache: Bool
    ) async -> IssueScope {
        if let early = Self.scopeWithoutDirectory(location) { return early }
        guard let directory = location.directory else { return .noWorkspace }
        return await scope(for: originLookup(for: directory, usesCache: usesOriginCache), settings: settings, usesHostCache: true)
    }

    private func scope(for lookup: OriginLookup, settings: IssueScopeSettings, usesHostCache: Bool) async -> IssueScope {
        guard case .url(let url) = lookup else { return Self.scope(for: lookup) }
        guard let remote = GitRemote.parse(url) else { return .unparsableOrigin(url) }
        let host = await resolvedHost(for: remote, usesCache: usesHostCache)
        return Self.scope(for: remote, resolvedHost: host, settings: settings)
    }

    /// 不執行任何程式，只用快取算範圍；沒有足夠的快取回 nil。
    func cachedScope(for location: IssueLocation, settings: IssueScopeSettings) -> IssueScope? {
        if let early = Self.scopeWithoutDirectory(location) { return early }
        guard let directory = location.directory, let lookup = originCache[directory] else { return nil }
        guard case .url(let url) = lookup else { return Self.scope(for: lookup) }
        guard let remote = GitRemote.parse(url) else { return .unparsableOrigin(url) }
        if remote.isSSH {
            guard let host = hostCache[remote.host] else { return nil }
            return Self.scope(for: remote, resolvedHost: host, settings: settings)
        }
        return Self.scope(for: remote, resolvedHost: remote.host, settings: settings)
    }

    func clearCache(for location: IssueLocation) {
        guard let directory = location.directory else { return }
        if case .url(let url) = originCache[directory], let remote = GitRemote.parse(url) {
            hostCache[remote.host] = nil
        }
        originCache[directory] = nil
    }

    static func scope(for remote: GitRemote, resolvedHost: String, settings: IssueScopeSettings) -> IssueScope {
        let host = resolvedHost.lowercased()
        if host == "github.com" || host == "ssh.github.com" {
            return settings.isGitHubEnabled ? .project(.gitHub, path: remote.path) : .gitHubDisabled(path: remote.path)
        }
        if let baseURL = settings.gitLabBaseURL, baseURL.host?.lowercased() == host {
            return .project(.gitLab, path: pathWithoutPrefix(remote, baseURL: baseURL))
        }
        return .unsupportedHost(host: host, path: remote.path)
    }

    /// GitLab 裝在子路徑（`https://host/gitlab`）時，https remote 的 path 會帶著前綴；SSH 的 path 沒有。
    private static func pathWithoutPrefix(_ remote: GitRemote, baseURL: URL) -> String {
        guard !remote.isSSH else { return remote.path }
        let prefix = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !prefix.isEmpty, remote.path.hasPrefix(prefix + "/") else { return remote.path }
        return String(remote.path.dropFirst(prefix.count + 1))
    }

    private static func scopeWithoutDirectory(_ location: IssueLocation) -> IssueScope? {
        if location.directory == nil { return .noWorkspace }
        if location.isSSHPane { return .sshPane }
        return nil
    }

    private static func scope(for lookup: OriginLookup) -> IssueScope {
        switch lookup {
        case .url: return .resolving
        case .notRepository: return .notRepository
        case .noOrigin: return .noOrigin
        case .gitUnavailable: return .gitUnavailable
        case .failed(let reason): return .failed(reason: reason)
        }
    }

    private func originLookup(for directory: String, usesCache: Bool) async -> OriginLookup {
        if usesCache, let cached = originCache[directory] { return cached }
        let task: Task<OriginLookup, Never>
        if let running = inFlight[directory] {
            task = running
        } else {
            let probe = probe
            task = Task { await probe.origin(of: directory) }
            inFlight[directory] = task
        }
        let lookup = await task.value
        inFlight[directory] = nil
        switch lookup {
        case .url, .notRepository, .noOrigin: originCache[directory] = lookup
        case .gitUnavailable, .failed: return originCache[directory] ?? lookup
        }
        return lookup
    }

    private func resolvedHost(for remote: GitRemote, usesCache: Bool) async -> String {
        guard remote.isSSH else { return remote.host }
        if usesCache, let cached = hostCache[remote.host] { return cached }
        guard let resolved = await probe.sshHostname(for: remote.host) else { return remote.host }
        if usesCache { hostCache[remote.host] = resolved }
        return resolved
    }
}
