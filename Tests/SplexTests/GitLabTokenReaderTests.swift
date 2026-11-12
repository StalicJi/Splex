import XCTest
@testable import Splex

private final class FakeRunner: ProcessRunning, @unchecked Sendable {
    var outcome: Result<ProcessResult, any Error>
    private(set) var calls: [(executable: URL, arguments: [String], timeout: Duration)] = []

    init(_ outcome: Result<ProcessResult, any Error>) { self.outcome = outcome }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async throws -> ProcessResult {
        calls.append((executable, arguments, timeout))
        return try outcome.get()
    }
}

final class GitLabTokenReaderTests: XCTestCase {
    private func result(_ code: Int32, _ output: String = "") -> Result<ProcessResult, any Error> {
        .success(ProcessResult(exitCode: code, standardOutput: output, standardError: ""))
    }

    private func readError(_ runner: FakeRunner) async -> GitLabError? {
        do {
            _ = try await GitLabTokenReader(runner: runner, account: "tester").read()
            return nil
        } catch {
            return error
        }
    }

    func testRunsSecurityWithExpectedArguments() async throws {
        let runner = FakeRunner(result(0, "test-token-not-real\n"))
        _ = try await GitLabTokenReader(runner: runner, account: "tester").read()
        let call = try XCTUnwrap(runner.calls.first)
        XCTAssertEqual(call.executable.path, "/usr/bin/security")
        XCTAssertEqual(call.arguments, ["find-generic-password", "-a", "tester", "-s", "gitlab-token", "-w"])
        XCTAssertEqual(call.timeout, .seconds(5))
    }

    func testTrimsToken() async throws {
        let runner = FakeRunner(result(0, "abc\n"))
        let token = try await GitLabTokenReader(runner: runner, account: "tester").read()
        XCTAssertEqual(token, "abc")
    }

    func testEmptyOutputIsTokenNotFound() async {
        let error = await readError(FakeRunner(result(0, "\n")))
        XCTAssertEqual(error, .tokenNotFound)
    }

    func testExit44IsTokenNotFound() async {
        let error = await readError(FakeRunner(result(44)))
        XCTAssertEqual(error, .tokenNotFound)
    }

    func testOtherFailuresAreKeychainUnavailable() async {
        let outcomes: [Result<ProcessResult, any Error>] = [
            result(51),
            .failure(ProcessRunnerError.timedOut),
            .failure(ProcessRunnerError.launchFailed("no such file")),
        ]
        for outcome in outcomes {
            let error = await readError(FakeRunner(outcome))
            XCTAssertEqual(error, .keychainUnavailable)
        }
    }

    func testCancellationIsCancelled() async {
        let error = await readError(FakeRunner(.failure(CancellationError())))
        XCTAssertEqual(error, .cancelled)
    }
}
