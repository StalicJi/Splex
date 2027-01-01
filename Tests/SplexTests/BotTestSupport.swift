import os
import XCTest
@testable import Splex

final class BotTemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("SplexBotTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func executable(_ file: URL, _ script: String) throws {
        try Data((script + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
}

func botEventually(isolation: isolated (any Actor)? = #isolation, _ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(2)
    repeat {
        if predicate() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    } while ContinuousClock.now < deadline
    return false
}

@MainActor
final class BotFakeRunner: BotTurnRunning {
    private var completion: CheckedContinuation<BotTurnResult, Never>?
    private var onTimeout: (@Sendable () -> Void)?
    private(set) var request: BotTurnRequest?
    private nonisolated let stopRequests = OSAllocatedUnfairLock(initialState: [Bool]())
    private nonisolated let terminationCleanup: DispatchGroup?
    private let onStart: () -> Void

    init(terminationCleanup: DispatchGroup? = nil, onStart: @escaping () -> Void = {}) {
        self.terminationCleanup = terminationCleanup
        self.onStart = onStart
    }

    var stops: [Bool] { stopRequests.withLock { $0 } }

    nonisolated func run(_ request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void) async -> BotTurnResult {
        await perform(request, onTimeout: onTimeout)
    }

    private func perform(_ request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void) async -> BotTurnResult {
        await withCheckedContinuation {
            self.completion = $0
            self.request = request
            self.onTimeout = onTimeout
            onStart()
        }
    }

    nonisolated func stop(force: Bool) {
        stopRequests.withLock { $0.append(force) }
    }

    nonisolated func requestForceStop() -> DispatchGroup? {
        stop(force: true)
        return terminationCleanup
    }

    func timeOut() { onTimeout?() }

    func finish(_ result: BotTurnResult) {
        completion?.resume(returning: result)
        completion = nil
        onTimeout = nil
    }

    func reply(_ reply: String, remember: String = "") throws {
        finish(.completed(try JSONEncoder().encode(BotReply(reply: reply, remember: remember))))
    }
}

@MainActor
final class BotCenterFixture {
    let directory: BotTemporaryDirectory
    let projectID = ProjectID()
    let repository: BotRepository
    private(set) var runners: [BotFakeRunner] = []
    lazy var center = makeCenter()

    init() throws {
        directory = try BotTemporaryDirectory()
        repository = BotRepository(fileURL: directory.url.appendingPathComponent("bots.json"))
    }

    func makeCenter() -> BotCenter {
        BotCenter(repository: repository, projectDirectory: { [weak self] id in
            guard id == self?.projectID else { return nil }
            return self?.directory.url
        }, makeRunner: { [unowned self] in
            let runner = BotFakeRunner()
            runners.append(runner)
            return runner
        })
    }

    func configuration(_ name: String = "小幫手") -> BotConfiguration {
        BotConfiguration(name: name, responsibility: "核對專案資料", agent: .codex, projectID: projectID)
    }

    func createBot(_ name: String = "小幫手") throws -> Bot { try center.create(configuration(name)) }

    func runner(_ index: Int) async throws -> BotFakeRunner {
        let ready = await botEventually { self.runners.indices.contains(index) && self.runners[index].request != nil }
        XCTAssertTrue(ready, "等待假 runner 接到回合")
        guard ready else { throw CocoaError(.fileReadUnknown) }
        return runners[index]
    }

    func message(_ bot: Bot, state: BotMessageState = .completed, content: String = "資料",
                 sender: BotSender = .user) -> BotMessage {
        BotMessage(id: BotMessageID(), botID: bot.id, sender: sender, content: content,
                   time: Date(timeIntervalSince1970: 100), state: state)
    }
}
