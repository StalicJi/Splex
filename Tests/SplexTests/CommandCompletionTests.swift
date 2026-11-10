import XCTest
@testable import Splex

final class CommandCompletionTests: XCTestCase {
    func testOutcomeFromExitCode() {
        XCTAssertEqual([nil, 0].map(CommandOutcome.init(exitCode:)), [.succeeded, .succeeded])
        XCTAssertEqual([130, 143, 145, 146].map(CommandOutcome.init(exitCode:)), Array(repeating: .stoppedByUser, count: 4))
        XCTAssertEqual([1, 2, 65, 137, 255].map(CommandOutcome.init(exitCode:)), Array(repeating: .failed, count: 5))
    }

    func testSummaryAndStatus() {
        let failed = CommandCompletion(result: CommandResult(exitCode: 65, duration: 45.7), commandText: "xcodebuild -scheme Splex test")
        XCTAssertEqual(failed.summary, "指令失敗（結束碼 65，45 秒）：xcodebuild -scheme Splex test")
        XCTAssertEqual(failed.status, .failed)
        let done = CommandCompletion(result: CommandResult(exitCode: 0, duration: 182), commandText: "./Scripts/dev.sh install")
        XCTAssertEqual(done.summary, "指令完成（3 分 2 秒）：./Scripts/dev.sh install")
        XCTAssertEqual(done.status, .waiting)
        XCTAssertEqual(CommandCompletion(result: CommandResult(exitCode: nil, duration: 25), commandText: nil).summary, "指令完成（25 秒）")
        XCTAssertEqual(CommandCompletion(result: CommandResult(exitCode: 1, duration: 25), commandText: nil).summary, "指令失敗（結束碼 1，25 秒）")
    }

    func testCommandTextNormalization() {
        let cases: [([String], String?)] = [
            (["npm run wait", "", "", ""], "npm run wait"),
            (["/bin/bash", "./Scripts/dev.sh", "install"], "./Scripts/dev.sh install"),
            (["/usr/bin/env", "bash", "./long.sh", "install"], "./long.sh install"),
            (["/Library/Developer/CommandLineTools/usr/bin/../Python.app/Contents/MacOS/Python", "nap.py"], "nap.py"),
            (["python3", "-m", "pytest"], "python3 -m pytest"),
            (["sh", "-c", "sleep 12; exit 2"], "sh -c sleep 12; exit 2"),
            (["/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", "-scheme", "Splex", "test"], "xcodebuild -scheme Splex test"),
            (["./Scripts/dev.sh", "test"], "./Scripts/dev.sh test"),
            (["/bin/bash", "-c", "sleep 3\necho done\u{1B}[0m\tok"], "bash -c sleep 3 echo done [0m ok"),
            (["", ""], nil),
        ]
        for (arguments, expected) in cases { XCTAssertEqual(CommandCompletion.commandText(from: arguments), expected, "\(arguments)") }
    }

    func testHugeArgumentListBecomesOneShortLine() {
        let text = CommandCompletion.commandText(from: ["xargs", "rm"] + (0..<10_000).map { "file-\($0)\nnext" })
        XCTAssertEqual(text?.count, 80)
        XCTAssertEqual(text?.last, "…")
        XCTAssertFalse(text?.contains("\n") ?? true)
    }

    func testTruncationKeepsWholeCharacters() {
        let text = CommandCompletion.commandText(from: ["echo", String(repeating: "測試🙂", count: 60)])
        XCTAssertEqual(text?.count, 80)
        XCTAssertEqual(text?.hasSuffix("…"), true)
        XCTAssertEqual(text?.dropLast().allSatisfy { "echo 測試🙂".contains($0) }, true)
    }
}
