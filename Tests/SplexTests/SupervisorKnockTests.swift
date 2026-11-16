import XCTest
@testable import Splex

/// 驗證敲門判斷的順序與訊息格式。
final class SupervisorKnockTests: XCTestCase {
    private func input(
        paused: Bool = false, folder: Bool = true, agent: AgentPaneStatus = .idle, unsent: Bool = false,
        watching: Bool = false, due: Bool = true, manual: Bool = false
    ) -> KnockInput {
        KnockInput(isPaused: paused, folderExists: folder, agent: agent, hasUnsentInput: unsent,
                   isUserWatching: watching, isDue: due, isManual: manual)
    }

    func testKnocksWhenIdleAndDue() { XCTAssertEqual(SupervisorKnock.decide(input()), .knock) }
    func testPaused() { XCTAssertEqual(SupervisorKnock.decide(input(paused: true)), .skip(.paused)) }
    func testFolderMissing() { XCTAssertEqual(SupervisorKnock.decide(input(folder: false)), .skip(.folderMissing)) }
    func testNotRunning() { XCTAssertEqual(SupervisorKnock.decide(input(agent: .none)), .skip(.notRunning)) }
    func testWaiting() { XCTAssertEqual(SupervisorKnock.decide(input(agent: .waiting("等你授權"))), .skip(.waiting)) }
    func testBusy() { XCTAssertEqual(SupervisorKnock.decide(input(agent: .busy)), .skip(.busy)) }
    func testUnknown() { XCTAssertEqual(SupervisorKnock.decide(input(agent: .unknown)), .skip(.unknown)) }
    func testUnsentInput() { XCTAssertEqual(SupervisorKnock.decide(input(unsent: true)), .skip(.unsentInput)) }
    func testUserWatching() { XCTAssertEqual(SupervisorKnock.decide(input(watching: true)), .skip(.userWatching)) }
    func testNotDue() { XCTAssertEqual(SupervisorKnock.decide(input(due: false)), .skip(.notDue)) }

    func testPausedWinsOverEverything() {
        XCTAssertEqual(
            SupervisorKnock.decide(input(paused: true, folder: false, agent: .busy, unsent: true)), .skip(.paused))
    }

    func testBusyWinsOverUnsentInput() {
        XCTAssertEqual(SupervisorKnock.decide(input(agent: .busy, unsent: true)), .skip(.busy))
    }

    func testManualIgnoresUnsentInputWatchingAndDue() {
        XCTAssertEqual(
            SupervisorKnock.decide(input(unsent: true, watching: true, due: false, manual: true)), .knock)
    }

    func testManualStillSkipsBusy() {
        XCTAssertEqual(SupervisorKnock.decide(input(agent: .busy, manual: true)), .skip(.busy))
    }

    func testMessageFormat() {
        let zone = TimeZone(identifier: "Asia/Taipei")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 9, minute: 5))!
        XCTAssertEqual(SupervisorKnock.message(at: date, timeZone: zone), "執行一輪（Splex 排程 09:05）")
    }
}
