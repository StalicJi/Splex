import XCTest
@testable import Splex

final class ProcessRunnerTests: XCTestCase {
    private let runner = ProcessRunner()

    func testReturnsExitCodeAndOutput() async throws {
        let result = try await runner.run(URL(fileURLWithPath: "/bin/echo"), ["hello"], timeout: .seconds(5))

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.standardOutput, "hello\n")
    }

    func testNonZeroExitIsReturnedNotThrown() async throws {
        let result = try await runner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "exit 44"], timeout: .seconds(5))

        XCTAssertEqual(result.exitCode, 44)
    }

    func testTimeoutTerminatesProcess() async {
        let start = ContinuousClock.now
        do {
            _ = try await runner.run(URL(fileURLWithPath: "/bin/sleep"), ["5"], timeout: .milliseconds(200))
            XCTFail("應該逾時")
        } catch {
            XCTAssertEqual(error as? ProcessRunnerError, .timedOut)
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testCancellationTerminatesProcess() async {
        let runner = self.runner
        let start = ContinuousClock.now
        let task = Task {
            try await runner.run(URL(fileURLWithPath: "/bin/sleep"), ["5"], timeout: .seconds(10))
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("應該被取消")
        } catch {
            XCTAssertTrue(error is CancellationError, "實際錯誤：\(error)")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testMissingExecutableIsLaunchFailed() async {
        do {
            _ = try await runner.run(URL(fileURLWithPath: "/nonexistent/tool"), [], timeout: .seconds(5))
            XCTFail("應該啟動失敗")
        } catch let ProcessRunnerError.launchFailed(detail) {
            XCTAssertFalse(detail.isEmpty)
        } catch {
            XCTFail("錯誤種類不對：\(error)")
        }
    }

    func testEnvironmentIsReplacedWhenGiven() async throws {
        let result = try await runner.run(
            URL(fileURLWithPath: "/usr/bin/env"), [],
            environment: ["HOME": "/tmp/h", "PATH": "/usr/bin:/bin"], timeout: .seconds(5))

        let lines = result.standardOutput.split(separator: "\n").map(String.init).sorted()
        XCTAssertEqual(lines, ["HOME=/tmp/h", "PATH=/usr/bin:/bin"])
    }

    func testNilEnvironmentInherits() async throws {
        let result = try await runner.run(
            URL(fileURLWithPath: "/usr/bin/env"), [], environment: nil, timeout: .seconds(5))

        XCTAssertTrue(result.standardOutput.contains("PATH="))
    }
}
