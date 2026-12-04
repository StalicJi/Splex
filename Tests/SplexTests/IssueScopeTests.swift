import XCTest
@testable import Splex

/// 假的探測器：記錄呼叫次數，可設定延遲與每個目錄的回應。
private final class FakeProbe: IssueLocationProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var _originCalls = 0
    private var _sshCalls = 0
    var originResult: OriginLookup = .notRepository
    var hostnameResult: String?
    var delay: Duration?

    var originCalls: Int { lock.lock(); defer { lock.unlock() }; return _originCalls }
    var sshCalls: Int { lock.lock(); defer { lock.unlock() }; return _sshCalls }

    private func countOrigin() { lock.lock(); _originCalls += 1; lock.unlock() }
    private func countSSH() { lock.lock(); _sshCalls += 1; lock.unlock() }

    func origin(of directory: String) async -> OriginLookup {
        countOrigin()
        if let delay { try? await Task.sleep(for: delay) }
        return originResult
    }

    func sshHostname(for host: String) async -> String? {
        countSSH()
        return hostnameResult
    }
}

private final class RecordingRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }

    private func count() { lock.lock(); _calls += 1; lock.unlock() }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async throws -> ProcessResult {
        count()
        return ProcessResult(exitCode: 0, standardOutput: "hostname example.com\n", standardError: "")
    }
}

@MainActor
final class IssueScopeTests: XCTestCase {
    private let location = IssueLocation(directory: "/tmp/repo", isSSHPane: false)
    private let gitHubOn = IssueScopeSettings(gitLabBaseURL: nil, isGitHubEnabled: true)

    private func makeResolver(_ probe: FakeProbe) -> IssueScopeResolver {
        IssueScopeResolver(probe: probe)
    }

    func testNoDirectoryAndSSHPaneRunNothing() async {
        let probe = FakeProbe()
        let resolver = makeResolver(probe)
        let none = await resolver.scope(for: IssueLocation(directory: nil, isSSHPane: false), settings: gitHubOn)
        let ssh = await resolver.scope(for: IssueLocation(directory: "/tmp/repo", isSSHPane: true), settings: gitHubOn)
        XCTAssertEqual(none, .noWorkspace)
        XCTAssertEqual(ssh, .sshPane)
        XCTAssertEqual(probe.originCalls, 0)
        XCTAssertEqual(probe.sshCalls, 0)
    }

    func testLookupResults() async {
        let cases: [(OriginLookup, IssueScope)] = [
            (.notRepository, .notRepository),
            (.noOrigin, .noOrigin),
            (.gitUnavailable, .gitUnavailable),
            (.failed("fatal: detected dubious ownership"), .failed(reason: "fatal: detected dubious ownership")),
        ]
        for (lookup, expected) in cases {
            let probe = FakeProbe()
            probe.originResult = lookup
            let scope = await makeResolver(probe).scope(for: location, settings: gitHubOn)
            XCTAssertEqual(scope, expected)
        }
    }

    func testUnparsableOrigin() async {
        let probe = FakeProbe()
        probe.originResult = .url("/Users/x/repo")
        let scope = await makeResolver(probe).scope(for: location, settings: gitHubOn)
        XCTAssertEqual(scope, .unparsableOrigin("/Users/x/repo"))
    }

    func testGitHubEnabledAndDisabled() async {
        let probe = FakeProbe()
        probe.originResult = .url("https://github.com/StalicJi/Splex.git")
        let resolver = makeResolver(probe)
        let enabled = await resolver.scope(for: location, settings: gitHubOn)
        let disabled = await resolver.scope(
            for: location, settings: IssueScopeSettings(gitLabBaseURL: nil, isGitHubEnabled: false))
        XCTAssertEqual(enabled, .project(.gitHub, path: "StalicJi/Splex"))
        XCTAssertEqual(disabled, .gitHubDisabled(path: "StalicJi/Splex"))
    }

    func testSSHAliasResolvesToGitHub() async {
        let probe = FakeProbe()
        probe.originResult = .url("git@github.com-work:o/r")
        probe.hostnameResult = "github.com"
        let scope = await makeResolver(probe).scope(for: location, settings: gitHubOn)
        XCTAssertEqual(scope, .project(.gitHub, path: "o/r"))
    }

    func testGitLabHostMatch() async {
        let probe = FakeProbe()
        let resolver = makeResolver(probe)
        let settings = IssueScopeSettings(gitLabBaseURL: URL(string: "http://10.0.0.5"), isGitHubEnabled: true)

        probe.originResult = .url("git@10.0.0.5:g/p.git")
        let matched = await resolver.scope(for: location, settings: settings)
        XCTAssertEqual(matched, .project(.gitLab, path: "g/p"))

        probe.originResult = .url("https://gitlab.com/g/p")
        resolver.clearCache(for: location)
        let other = await resolver.scope(for: location, settings: settings)
        XCTAssertEqual(other, .unsupportedHost(host: "gitlab.com", path: "g/p"))

        probe.originResult = .url("git@10.0.0.5:g/p")
        resolver.clearCache(for: location)
        let notConfigured = await resolver.scope(for: location, settings: gitHubOn)
        XCTAssertEqual(notConfigured, .unsupportedHost(host: "10.0.0.5", path: "g/p"))
    }

    func testGitLabAliasResolvedBySSH() async {
        let probe = FakeProbe()
        let resolver = makeResolver(probe)
        let settings = IssueScopeSettings(gitLabBaseURL: URL(string: "http://gitlab.corp"), isGitHubEnabled: true)
        probe.originResult = .url("git@corp-alias:g/p")

        probe.hostnameResult = "gitlab.corp"
        let resolved = await resolver.scope(for: location, settings: settings)
        XCTAssertEqual(resolved, .project(.gitLab, path: "g/p"))

        probe.hostnameResult = nil
        resolver.clearCache(for: location)
        let unresolved = await resolver.scope(for: location, settings: settings)
        XCTAssertEqual(unresolved, .unsupportedHost(host: "corp-alias", path: "g/p"))
    }

    func testGitLabPathPrefixStripped() async {
        let probe = FakeProbe()
        let resolver = makeResolver(probe)
        let settings = IssueScopeSettings(gitLabBaseURL: URL(string: "https://host/gitlab"), isGitHubEnabled: true)

        probe.originResult = .url("https://host/gitlab/g/p.git")
        let https = await resolver.scope(for: location, settings: settings)
        XCTAssertEqual(https, .project(.gitLab, path: "g/p"))

        probe.originResult = .url("git@host:g/p")
        resolver.clearCache(for: location)
        let ssh = await resolver.scope(for: location, settings: settings)
        XCTAssertEqual(ssh, .project(.gitLab, path: "g/p"))
    }

    func testCacheRules() async {
        let probe = FakeProbe()
        probe.originResult = .url("https://github.com/o/r")
        let resolver = makeResolver(probe)

        XCTAssertNil(resolver.cachedScope(for: location, settings: gitHubOn))
        XCTAssertEqual(probe.originCalls, 0)

        _ = await resolver.scope(for: location, settings: gitHubOn)
        _ = await resolver.scope(for: location, settings: gitHubOn)
        XCTAssertEqual(probe.originCalls, 1)
        XCTAssertEqual(resolver.cachedScope(for: location, settings: gitHubOn), .project(.gitHub, path: "o/r"))
        XCTAssertEqual(probe.originCalls, 1)

        resolver.clearCache(for: location)
        XCTAssertNil(resolver.cachedScope(for: location, settings: gitHubOn))
        _ = await resolver.scope(for: location, settings: gitHubOn)
        XCTAssertEqual(probe.originCalls, 2)
    }

    func testRecheckReadsOriginAgainAndUpdatesCache() async {
        let probe = FakeProbe()
        probe.originResult = .url("http://192.168.105.217/group/app.git")
        let resolver = makeResolver(probe)
        let first = await resolver.scope(for: location, settings: gitHubOn)
        XCTAssertEqual(first, .unsupportedHost(host: "192.168.105.217", path: "group/app"))

        probe.originResult = .url("https://github.com/o/r.git")
        let cachedOnly = await resolver.scope(for: location, settings: gitHubOn)
        XCTAssertEqual(cachedOnly, first, "前提：一般判斷仍用快取")
        let rechecked = await resolver.recheckedScope(for: location, settings: gitHubOn)

        XCTAssertEqual(rechecked, .project(.gitHub, path: "o/r"))
        XCTAssertEqual(probe.originCalls, 2)
        XCTAssertEqual(resolver.cachedScope(for: location, settings: gitHubOn), .project(.gitHub, path: "o/r"))
    }

    func testRecheckKeepsCachedResultWhenGitFails() async {
        let probe = FakeProbe()
        probe.originResult = .url("https://github.com/o/r.git")
        let resolver = makeResolver(probe)
        _ = await resolver.scope(for: location, settings: gitHubOn)

        probe.originResult = .failed("逾時")
        let rechecked = await resolver.recheckedScope(for: location, settings: gitHubOn)

        XCTAssertEqual(rechecked, .project(.gitHub, path: "o/r"), "問不到就沿用原本的結果")
        XCTAssertEqual(probe.originCalls, 2)
        XCTAssertEqual(resolver.cachedScope(for: location, settings: gitHubOn), .project(.gitHub, path: "o/r"))
    }

    func testRecheckRunsNothingWithoutDirectoryOrInSSHPane() async {
        let probe = FakeProbe()
        let resolver = makeResolver(probe)
        let none = await resolver.recheckedScope(
            for: IssueLocation(directory: nil, isSSHPane: false), settings: gitHubOn)
        let ssh = await resolver.recheckedScope(
            for: IssueLocation(directory: "/tmp/repo", isSSHPane: true), settings: gitHubOn)
        XCTAssertEqual(none, .noWorkspace)
        XCTAssertEqual(ssh, .sshPane)
        XCTAssertEqual(probe.originCalls, 0)
    }

    func testFailedIsNotCached() async {
        let probe = FakeProbe()
        probe.originResult = .failed("逾時")
        let resolver = makeResolver(probe)
        _ = await resolver.scope(for: location, settings: gitHubOn)
        _ = await resolver.scope(for: location, settings: gitHubOn)
        XCTAssertEqual(probe.originCalls, 2)
        XCTAssertNil(resolver.cachedScope(for: location, settings: gitHubOn))
    }

    func testConcurrentSameDirectoryShareOneQuery() async {
        let probe = FakeProbe()
        probe.originResult = .url("https://github.com/o/r")
        probe.delay = .milliseconds(100)
        let resolver = makeResolver(probe)
        let location = location
        let settings = gitHubOn
        let first = Task { @MainActor in await resolver.scope(for: location, settings: settings) }
        let second = Task { @MainActor in await resolver.scope(for: location, settings: settings) }
        let results = [await first.value, await second.value]
        XCTAssertEqual(results, [.project(.gitHub, path: "o/r"), .project(.gitHub, path: "o/r")])
        XCTAssertEqual(probe.originCalls, 1)
    }

    func testLookupFromGitError() {
        XCTAssertEqual(IssueLocationProbe.lookup(from: .notARepository), .notRepository)
        XCTAssertEqual(IssueLocationProbe.lookup(from: .gitNotFound(detail: "x")), .gitUnavailable)
        XCTAssertEqual(
            IssueLocationProbe.lookup(from: .commandFailed(stderr: "error: No such remote 'origin'")), .noOrigin)
        XCTAssertEqual(
            IssueLocationProbe.lookup(from: .commandFailed(stderr: "fatal: boom\nsecond line")), .failed("fatal: boom"))
    }

    func testHostnameFromSSHConfig() {
        let output = "user git\nhostname GitHub.com\nport 22\n"
        XCTAssertEqual(IssueLocationProbe.hostname(fromSSHConfig: output), "github.com")
        XCTAssertNil(IssueLocationProbe.hostname(fromSSHConfig: "user git\nport 22\n"))
    }

    func testSSHHostnameRejectsOptionLikeHost() async {
        let runner = RecordingRunner()
        let probe = IssueLocationProbe(runner: runner)
        let dashed = await probe.sshHostname(for: "-oProxyCommand=evil")
        let empty = await probe.sshHostname(for: "")
        XCTAssertNil(dashed)
        XCTAssertNil(empty)
        XCTAssertEqual(runner.calls, 0)
    }
}
