import XCTest
@testable import Splex

@MainActor
final class DepartmentPersistenceTests: XCTestCase {
    func testRestartPausesOnlyActiveConversationsWithUnfinishedDeliveries() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let unfinished = try scene.open(ems, site)
        let finished = try scene.open(ems, site)
        let center = scene.center

        let completed = try scene.send(finished, from: .user, to: .department(ems.id))
        let done = try XCTUnwrap(try center.nextDelivery(for: ems.id))
        XCTAssertEqual(done.message.id, completed.id)
        try center.reportDelivery(done.address, outcome: .delivered)

        let sending = try scene.send(unfinished, from: .user, to: .department(ems.id))
        XCTAssertEqual(try center.nextDelivery(for: ems.id)?.message.id, sending.id)
        let queued = try scene.send(unfinished, from: .department(site.id), to: .department(ems.id))

        let reloaded = try scene.reload()
        let interrupted = try scene.conversation(unfinished, in: reloaded)
        XCTAssertEqual(interrupted.state, .paused(.reopenedApp))
        XCTAssertEqual(interrupted.messages.first?.deliveryState(for: ems.id), .unconfirmed)
        XCTAssertEqual(interrupted.messages.last?.id, queued.id)
        XCTAssertEqual(interrupted.messages.last?.deliveryState(for: ems.id), .waiting)
        XCTAssertNil(try reloaded.nextDelivery(for: ems.id))
        XCTAssertEqual(try scene.conversation(finished, in: reloaded).state, .active)
        XCTAssertEqual(try scene.reload().conversations, reloaded.conversations)
    }

    func testRestartPausesActiveConversationWithOnlyUnconfirmedDelivery() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center

        let message = try scene.send(conversation, from: .user, to: .department(site.id))
        let delivery = try XCTUnwrap(try center.nextDelivery(for: site.id))
        try center.reportDelivery(delivery.address, outcome: .unconfirmed)
        try center.resumeConversation(conversation)
        let active = try scene.conversation(conversation)
        XCTAssertEqual(active.state, .active)
        XCTAssertEqual(active.messages.map(\.id), [message.id])
        XCTAssertEqual(active.messages.first?.deliveryState(for: site.id), .unconfirmed)

        let reloaded = try scene.reload()
        XCTAssertEqual(try scene.conversation(conversation, in: reloaded).state, .paused(.reopenedApp))
        XCTAssertNil(try reloaded.nextDelivery(for: site.id))
    }

    func testResumingWithExpiredUsageSkipsSameReadingAcrossRestartUntilResetChanges() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS", agent: .claude)
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center
        let expiredReset = scene.now.addingTimeInterval(-60)
        let newReset = scene.now.addingTimeInterval(300)
        scene.usage[.claude] = DepartmentUsage(usedPercent: 85, resetsAt: expiredReset)

        let first = try scene.send(conversation, from: .user, to: .department(site.id), kind: .interjection)
        XCTAssertNil(try center.nextDelivery(for: site.id))
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.usage))
        try center.resumeConversation(conversation)
        let resumed = try XCTUnwrap(try center.nextDelivery(for: site.id))
        XCTAssertEqual(resumed.message.id, first.id)
        try center.reportDelivery(resumed.address, outcome: .delivered)

        let reloaded = try scene.reload()
        let second = try reloaded.send(in: conversation, from: .user, to: .department(site.id),
                                       kind: .interjection, body: "重開後的插話")
        let afterRestart = try XCTUnwrap(try reloaded.nextDelivery(for: site.id))
        XCTAssertEqual(afterRestart.message.id, second.id)
        try reloaded.reportDelivery(afterRestart.address, outcome: .delivered)

        scene.usage[.claude] = DepartmentUsage(usedPercent: 80, resetsAt: newReset)
        _ = try reloaded.send(in: conversation, from: .user, to: .department(site.id),
                              kind: .interjection, body: "新時段的插話")
        XCTAssertNil(try reloaded.nextDelivery(for: site.id))
        XCTAssertEqual(try scene.conversation(conversation, in: reloaded).state, .paused(.usage))
    }

    func testRoundTripDropsBadDepartmentAndBacksUpCorruptFile() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS", agent: .claude)
        let site = try scene.add("SITE")
        let splex = try scene.add("SPLEX")
        let affected = try scene.open(ems, site)
        let unaffected = try scene.open(site, splex)
        let center = scene.center

        try center.pauseConversation(affected)
        let held = try scene.send(affected, from: .department(site.id), to: .department(ems.id))
        _ = try scene.send(unaffected, from: .department(splex.id), to: .user)
        try center.recordStoppedWithoutMessage(ems.id, in: affected)
        try center.setAllPaused(true)
        let reloaded = try scene.reload()
        XCTAssertEqual(reloaded.departments, center.departments)
        XCTAssertEqual(reloaded.conversations, center.conversations)
        XCTAssertTrue(reloaded.isAllPaused)

        let data = try Data(contentsOf: scene.repository.fileURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var departments = try XCTUnwrap(json["departments"] as? [[String: Any]])
        departments[0]["agentType"] = "future-agent"
        json["departments"] = departments
        try JSONSerialization.data(withJSONObject: json).write(to: scene.repository.fileURL)

        let partial = try scene.reload()
        XCTAssertEqual(partial.departments, [site, splex])
        let closed = try scene.conversation(affected, in: partial)
        XCTAssertEqual(closed.state, .ended)
        XCTAssertEqual(closed.participants.first?.name, ems.name)
        XCTAssertEqual(closed.messages.first?.id, held.id)
        XCTAssertEqual(closed.messages.first?.deliveryState(for: ems.id), .unsent)
        XCTAssertEqual(try scene.conversation(unaffected, in: partial), try scene.conversation(unaffected))

        let corrupt = Data("無法解碼".utf8)
        try corrupt.write(to: scene.repository.fileURL)
        let recovered = try scene.reload()
        XCTAssertTrue(recovered.departments.isEmpty)
        XCTAssertTrue(recovered.conversations.isEmpty)
        XCTAssertFalse(recovered.isAllPaused)
        let backups = try FileManager.default.contentsOfDirectory(
            at: scene.repository.fileURL.deletingLastPathComponent(), includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("departments.unreadable-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), corrupt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scene.repository.fileURL.path))
    }

    func testFailedSaveDoesNotPublishOrReserveDelivery() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let pending = try scene.send(conversation, from: .user, to: .department(site.id))
        let fileURL = scene.repository.fileURL
        let contents = try Data(contentsOf: fileURL)
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)

        XCTAssertThrowsError(try scene.center.nextDelivery(for: site.id))
        XCTAssertEqual(try scene.message(pending.id, in: conversation).deliveryState(for: site.id), .waiting)

        try FileManager.default.removeItem(at: fileURL)
        try contents.write(to: fileURL)
        XCTAssertEqual(try scene.center.nextDelivery(for: site.id)?.message.id, pending.id)
    }
}

@MainActor
final class DepartmentTestScene {
    let repository: DepartmentRepository
    private let clock = DepartmentTestClock()
    let center: DepartmentCenter

    var now: Date {
        get { clock.now }
        set { clock.now = newValue }
    }

    var usage: [TaskAgent: DepartmentUsage] {
        get { clock.usage }
        set { clock.usage = newValue }
    }

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DepartmentTests-\(UUID())", isDirectory: true)
        repository = DepartmentRepository(fileURL: directory.appendingPathComponent("departments.json"))
        center = try DepartmentCenter(repository: repository, now: { [clock] in clock.now },
                                      usage: { [clock] in clock.usage[$0] })
    }

    deinit {
        try? FileManager.default.removeItem(at: repository.fileURL.deletingLastPathComponent())
    }

    func reload() throws -> DepartmentCenter {
        try DepartmentCenter(repository: repository, now: { [clock] in clock.now },
                             usage: { [clock] in clock.usage[$0] })
    }

    func add(
        _ name: String, duty: String = "開發", workspaceID: WorkspaceID = WorkspaceID(), agent: TaskAgent = .codex
    ) throws -> Department {
        try center.createDepartment(DepartmentDraft(name: name, duty: duty, workspaceID: workspaceID, agentType: agent))
    }

    func open(_ first: Department, _ second: Department, from sender: DepartmentSender = .user)
        throws -> DepartmentConversationID {
        try center.openConversation(topic: "往來紀錄", between: first.id, and: second.id, openedBy: sender)
    }

    func send(
        _ id: DepartmentConversationID, from sender: DepartmentSender, to recipient: DepartmentRecipient,
        kind: DepartmentMessageKind = .reply, body: String = "測試訊息"
    ) throws -> DepartmentMessage {
        try center.send(in: id, from: sender, to: recipient, kind: kind, body: body)
    }

    func conversation(
        _ id: DepartmentConversationID, in center: DepartmentCenter? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> DepartmentConversation {
        try XCTUnwrap((center ?? self.center).conversations.first { $0.id == id }, file: file, line: line)
    }

    func message(
        _ id: DepartmentMessageID, in conversationID: DepartmentConversationID,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> DepartmentMessage {
        try XCTUnwrap(try conversation(conversationID).messages.first { $0.id == id }, file: file, line: line)
    }
}

@MainActor
private final class DepartmentTestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000.125)
    var usage: [TaskAgent: DepartmentUsage] = [:]
}
