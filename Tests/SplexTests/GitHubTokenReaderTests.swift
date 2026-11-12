import XCTest
@testable import Splex

private final class RecordingRunner: ProcessRunning, @unchecked Sendable {
    var outcome: Result<ProcessResult, any Error>
    private(set) var calls: [(executable: URL, arguments: [String], environment: [String: String]?)] = []

    init(_ outcome: Result<ProcessResult, any Error>) { self.outcome = outcome }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration) async throws -> ProcessResult {
        calls.append((executable, arguments, environment))
        return try outcome.get()
    }
}

final class GitHubTokenReaderTests: XCTestCase {
    private func result(_ code: Int32, out: String = "", err: String = "") -> Result<ProcessResult, any Error> {
        .success(ProcessResult(exitCode: code, standardOutput: out, standardError: err))
    }

    private func reader(_ runner: RecordingRunner, usable: @escaping @Sendable (String) -> Bool = { _ in true }) -> GitHubTokenReader {
        GitHubTokenReader(runner: runner, candidates: ["/a/gh", "/b/gh"], isUsableExecutable: usable)
    }

    private func readError(_ runner: RecordingRunner, usable: @escaping @Sendable (String) -> Bool = { _ in true }) async -> GitLabError? {
        do {
            _ = try await reader(runner, usable: usable).read()
            return nil
        } catch {
            return error
        }
    }

    func testRunsWithHostnameAndMinimalEnvironment() async throws {
        let runner = RecordingRunner(result(0, out: "test-token-not-real\n"))
        _ = try await reader(runner).read()
        let call = try XCTUnwrap(runner.calls.first)
        XCTAssertEqual(call.arguments, ["auth", "token", "--hostname", "github.com"])
        XCTAssertEqual(Set(try XCTUnwrap(call.environment).keys), ["HOME", "PATH"])
        XCTAssertEqual(call.environment?["PATH"], "/usr/bin:/bin")
    }

    func testPicksFirstUsableCandidate() async throws {
        let runner = RecordingRunner(result(0, out: "test-token-not-real"))
        _ = try await reader(runner, usable: { $0 == "/b/gh" }).read()
        XCTAssertEqual(runner.calls.first?.executable.path, "/b/gh")
    }

    func testNoCandidate() async {
        let runner = RecordingRunner(result(0, out: "test-token-not-real"))
        let error = await readError(runner, usable: { _ in false })
        XCTAssertEqual(error, .ghNotFound)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testTrimsToken() async throws {
        let runner = RecordingRunner(result(0, out: "gho_x\n"))
        let token = try await reader(runner).read()
        XCTAssertEqual(token, "gho_x")
    }

    func testKeychainErrorIsKeychainUnavailable() async {
        let runner = RecordingRunner(result(1, err: "error: failed to read keychain"))
        let error = await readError(runner)
        XCTAssertEqual(error, .keychainUnavailable)
    }

    func testNotLoggedIn() async {
        var runner = RecordingRunner(result(1, err: "no oauth token"))
        var error = await readError(runner)
        XCTAssertEqual(error, .ghNotLoggedIn)

        runner = RecordingRunner(result(0, out: "  \n"))
        error = await readError(runner)
        XCTAssertEqual(error, .ghNotLoggedIn)
    }

    func testTimeout() async {
        let runner = RecordingRunner(.failure(ProcessRunnerError.timedOut))
        let error = await readError(runner)
        XCTAssertEqual(error, .keychainUnavailable)
    }

    func testIsSafeExecutable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SplexTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("gh")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data()))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        XCTAssertTrue(GitHubTokenReader.isSafeExecutable(file.path))

        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: file.path)
        XCTAssertFalse(GitHubTokenReader.isSafeExecutable(file.path))

        XCTAssertFalse(GitHubTokenReader.isSafeExecutable(directory.path))
    }
}
