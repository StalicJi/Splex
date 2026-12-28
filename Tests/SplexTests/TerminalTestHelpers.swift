import AppKit
import XCTest
@testable import Splex

/// 真實終端機整合測試共用的輔助函式。
@MainActor
extension XCTestCase {
    func run(_ command: String, in session: GhosttyTerminalSession) {
        session.sendText(command)
        session.sendReturnKey()
    }

    func waitForLine(
        in session: GhosttyTerminalSession,
        timeout: TimeInterval = 10,
        description: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        matching predicate: (String) -> Bool
    ) {
        waitUntil(description, timeout: timeout, file: file, line: line) {
            session.visibleText()
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .contains(where: predicate)
        } onTimeout: {
            "目前畫面內容：\n\(session.visibleText())"
        }
    }

    /// 持續執行主執行緒的 RunLoop，讓 libghostty 的 wakeup → tick 能被處理。
    func waitUntil(
        _ description: String,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: () -> Bool,
        onTimeout: () -> String = { "" }
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        if condition() { return }
        XCTFail("逾時（\(timeout) 秒）：\(description)\n\(onTimeout())", file: file, line: line)
    }
}
