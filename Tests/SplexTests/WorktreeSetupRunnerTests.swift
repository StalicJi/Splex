import XCTest
@testable import Splex

final class WorktreeSetupRunnerTests: XCTestCase {
    private let shell = ShellInvocation(executable: "/bin/sh", argumentsBeforeCommand: ["-c"])
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorktreeSetupRunnerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: temporaryRoot)
    }

    private func makeWorktree(named name: String = "wt") throws -> URL {
        let url = temporaryRoot.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testRunsInWorktreeWithSpaceAndQuote() async throws {
        let worktree = try makeWorktree(named: "a b'c")
        let runner = WorktreeSetupRunner(shell: shell)

        let outcome = await runner.run(WorktreeSetup(command: "pwd > out.txt"), worktree: worktree.path, environment: [:])

        XCTAssertEqual(outcome, .succeeded)
        let written = try String(contentsOf: worktree.appendingPathComponent("out.txt"), encoding: .utf8)
        let expected = worktree.resolvingSymlinksInPath().path
        XCTAssertEqual(URL(fileURLWithPath: written.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().path, expected)
    }

    func testPassesEnvironment() async throws {
        let worktree = try makeWorktree()
        let runner = WorktreeSetupRunner(shell: shell)

        let outcome = await runner.run(
            WorktreeSetup(command: "echo $SPLEX_TASK_PORT > p"), worktree: worktree.path,
            environment: ["SPLEX_TASK_PORT": "4100"])

        XCTAssertEqual(outcome, .succeeded)
        let written = try String(contentsOf: worktree.appendingPathComponent("p"), encoding: .utf8)
        XCTAssertEqual(written.trimmingCharacters(in: .whitespacesAndNewlines), "4100")
    }

    func testNonZeroExitReturnsFailedWithTail() async throws {
        let worktree = try makeWorktree()
        let runner = WorktreeSetupRunner(shell: shell)

        let outcome = await runner.run(WorktreeSetup(command: "echo boom; exit 3"), worktree: worktree.path, environment: [:])

        XCTAssertEqual(outcome, .failed(exitCode: 3, outputTail: "boom"))
    }

    func testTimeoutKillsProcess() async throws {
        let worktree = try makeWorktree()
        let runner = WorktreeSetupRunner(shell: shell, timeoutOverride: .milliseconds(300))
        let start = ContinuousClock.now

        let outcome = await runner.run(WorktreeSetup(command: "sleep 5"), worktree: worktree.path, environment: [:])

        guard case .timedOut = outcome else { return XCTFail("應該逾時，實際為 \(outcome)") }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
    }

    func testMissingWorktreeCouldNotStart() async {
        let runner = WorktreeSetupRunner(shell: shell)
        let missing = temporaryRoot.appendingPathComponent("不存在").path

        let outcome = await runner.run(WorktreeSetup(command: "true"), worktree: missing, environment: [:])

        guard case .couldNotStart = outcome else { return XCTFail("應該無法啟動，實際為 \(outcome)") }
    }
}
