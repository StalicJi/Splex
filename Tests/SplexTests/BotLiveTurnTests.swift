import Darwin
import os
import XCTest
@testable import Splex

@MainActor
final class BotLiveTurnTests: XCTestCase {
    func testBothRealCLIsReadTheirSyntheticProject() async throws {
        guard ProcessInfo.processInfo.environment["SPLEX_BOT_LIVE"] == "1" else {
            throw XCTSkip("SPLEX_BOT_LIVE 未啟用。")
        }

        let fixture = try BotTemporaryDirectory()
        for agent in TaskAgent.allCases {
            let directory = fixture.url.appendingPathComponent(agent.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let sample = directory.appendingPathComponent("number.txt")
            let number = String(Int.random(in: 100_000...999_999))
            try Data(number.utf8).write(to: sample)
            let temp = fixture.url.appendingPathComponent("tmp-\(agent.rawValue)", isDirectory: true)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
            let groups = OSAllocatedUnfairLock(initialState: Set<pid_t>())
            let signals = ProcessGroupSignals(send: { pid, signal in
                groups.withLock { _ = $0.insert(pid) }
                ProcessGroupSignals.system.send(pid, signal)
            }, hasLiveMembers: ProcessGroupSignals.system.hasLiveMembers)
            let projectID = ProjectID()
            let repository = BotRepository(fileURL: fixture.url.appendingPathComponent("\(agent.rawValue)-bots.json"))
            let center = BotCenter(repository: repository, projectDirectory: { $0 == projectID ? directory : nil },
                                   makeRunner: { BotTurnRunner(temporaryRoot: temp, group: signals) })
            defer { center.prepareForTermination() }
            let bot = try center.create(.init(name: "測試 Bot", responsibility: "讀取合成專案的數字",
                                              agent: agent, projectID: projectID))
            let id = try center.send("讀取 number.txt，請把檔案裡的數字原樣放在 reply。", to: bot.id,
                                     options: .init(timeout: .seconds(120)))
            let deadline = ContinuousClock.now + .seconds(130)
            while center.status(in: bot.directConversationID).isWorking, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            let message = try XCTUnwrap(center.messages(in: bot.directConversationID).first { $0.id == id })
            XCTAssertEqual(message.state, .completed, message.note ?? agent.rawValue)
            XCTAssertEqual(message.reply?.trimmingCharacters(in: .whitespacesAndNewlines), number)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["number.txt"])
            XCTAssertEqual(try String(contentsOf: sample, encoding: .utf8), number)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
            let finishedGroups = groups.withLock { $0 }
            XCTAssertFalse(finishedGroups.isEmpty)
            XCTAssertTrue(finishedGroups.allSatisfy { !signals.hasLiveMembers($0) && kill($0, 0) == -1 })
        }
    }
}
