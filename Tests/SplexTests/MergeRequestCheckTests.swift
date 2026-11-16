import XCTest
@testable import Splex

final class MergeRequestOutcomeTests: XCTestCase {
    private func request(_ state: String, sha: String?, iid: Int = 1) -> GitLabMergeRequestState {
        GitLabMergeRequestState(iid: iid, state: state, sha: sha)
    }

    func testMergedWithMatchingShaIsMerged() {
        XCTAssertEqual(MergeRequestOutcome.evaluate([request("merged", sha: "abc")], commit: "abc"), .merged)
    }

    func testOpenedIsOpen() {
        XCTAssertEqual(MergeRequestOutcome.evaluate([request("opened", sha: "abc")], commit: "abc"), .open)
    }

    func testLockedCountsAsOpen() {
        XCTAssertEqual(MergeRequestOutcome.evaluate([request("locked", sha: "abc")], commit: "abc"), .open)
    }

    func testMergedWithDifferentShaIsMergedOtherCommit() {
        XCTAssertEqual(MergeRequestOutcome.evaluate([request("merged", sha: "old")], commit: "new"), .mergedOtherCommit)
    }

    func testMergedWithNilShaIsMergedOtherCommit() {
        XCTAssertEqual(MergeRequestOutcome.evaluate([request("merged", sha: nil)], commit: "new"), .mergedOtherCommit)
    }

    func testClosedIsClosedUnmerged() {
        XCTAssertEqual(MergeRequestOutcome.evaluate([request("closed", sha: "abc")], commit: "abc"), .closedUnmerged)
    }

    func testNoRequestsIsNotFound() {
        XCTAssertEqual(MergeRequestOutcome.evaluate([], commit: "abc"), .notFound)
    }

    /// 來源分支在 merge 後會被刪除，同名分支可能帶著新的未 merge 工作；sha 不同不能當成已 merge。
    func testOldMergedRequestWithDifferentShaIsNotMerged() {
        let requests = [request("merged", sha: "old", iid: 1)]
        XCTAssertNotEqual(MergeRequestOutcome.evaluate(requests, commit: "new"), .merged)
    }

    func testMatchingMergedWinsOverOpenedAndClosed() {
        let requests = [request("opened", sha: "x", iid: 3), request("merged", sha: "abc", iid: 2), request("closed", sha: "y")]
        XCTAssertEqual(MergeRequestOutcome.evaluate(requests, commit: "abc"), .merged)
    }

    func testOpenedWinsOverOtherCommitMergedAndClosed() {
        let requests = [request("closed", sha: "a"), request("merged", sha: "old"), request("opened", sha: "b")]
        XCTAssertEqual(MergeRequestOutcome.evaluate(requests, commit: "new"), .open)
    }

    func testMergedOtherCommitWinsOverClosed() {
        let requests = [request("closed", sha: "a"), request("merged", sha: "old")]
        XCTAssertEqual(MergeRequestOutcome.evaluate(requests, commit: "new"), .mergedOtherCommit)
    }
}

@MainActor
final class MergeRequestCheckTests: XCTestCase {
    private let baseURL = URL(string: "https://gitlab.internal")!
    private let root = "/work/repo"

    private func checker(
        origin: OriginLookup, transport: GitLabFakeTransport = GitLabFakeTransport()
    ) -> GitLabMergeChecker {
        let probe = ScopeFakeProbe()
        probe.set(root, origin)
        let configured = baseURL
        return GitLabMergeChecker(
            resolver: IssueScopeResolver(probe: probe),
            tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()),
            transport: transport,
            baseURL: { configured })
    }

    func testNonGitLabRepositoryThrows() async {
        let checker = checker(origin: .url("https://github.com/o/r.git"))
        do {
            _ = try await checker.check(branch: "b", commit: "c", repositoryRoot: root)
            XCTFail("應該丟錯")
        } catch {
            XCTAssertEqual(error as? MergeCheckError, .notGitLabProject)
        }
    }

    func testMergedRequestWithMatchingShaIsMerged() async throws {
        let transport = GitLabFakeTransport()
        transport.set("/api/v4/projects/group/web/merge_requests", .respond(#"[{"iid":1,"state":"merged","sha":"abc"}]"#))
        let checker = checker(origin: .url("https://gitlab.internal/group/web.git"), transport: transport)
        let result = try await checker.check(branch: "b", commit: "abc", repositoryRoot: root)
        XCTAssertEqual(result, .merged)
    }

    func testMissingBaseURLIsUnavailableWithoutAnyLookup() async {
        let transport = GitLabFakeTransport()
        let probe = ScopeFakeProbe()
        probe.set(root, .url("https://gitlab.internal/group/web.git"))
        let checker = GitLabMergeChecker(
            resolver: IssueScopeResolver(probe: probe),
            tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()),
            transport: transport,
            baseURL: { nil })
        do {
            _ = try await checker.check(branch: "b", commit: "c", repositoryRoot: root)
            XCTFail("應該丟錯")
        } catch {
            guard case .unavailable = error as? MergeCheckError else { return XCTFail("錯誤種類不對：\(error)") }
        }
        XCTAssertEqual(probe.startedCount(root), 0, "沒有網址就不必判斷範圍")
        XCTAssertEqual(transport.requestCount("/api/v4/projects/group/web/merge_requests"), 0)
    }

    func testTransportFailureIsUnavailable() async {
        let transport = GitLabFakeTransport()
        transport.set("/api/v4/projects/group/web/merge_requests", .fail(URLError(.notConnectedToInternet)))
        let checker = checker(origin: .url("https://gitlab.internal/group/web.git"), transport: transport)
        do {
            _ = try await checker.check(branch: "b", commit: "c", repositoryRoot: root)
            XCTFail("應該丟錯")
        } catch {
            guard case .unavailable = error as? MergeCheckError else { return XCTFail("錯誤種類不對：\(error)") }
        }
    }
}
