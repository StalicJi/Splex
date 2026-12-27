import XCTest
@testable import Splex

@MainActor
final class DepartmentCenterTests: XCTestCase {
    func testDepartmentValidationAndCapacity() throws {
        let scene = try DepartmentTestScene()
        let center = scene.center
        let first = try scene.add(" EMS ", duty: " 開發 ", agent: .claude)
        XCTAssertEqual(first.name, "EMS")
        XCTAssertEqual(first.duty, "開發")

        func reject(
            _ name: String, duty: String = "開發", workspaceID: WorkspaceID = WorkspaceID(),
            with expected: DepartmentError
        ) {
            let before = center.departments
            XCTAssertThrowsError(try scene.add(name, duty: duty, workspaceID: workspaceID)) { error in
                XCTAssertEqual(error as? DepartmentError, expected)
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
            XCTAssertEqual(center.departments, before)
        }

        reject("資料", workspaceID: first.workspaceID, with: .workspaceAlreadyHasDepartment)
        reject("ems", with: .duplicateName)
        for reserved in ["使用者", "你", " USER "] {
            reject(reserved, with: .reservedName)
        }
        reject("資料", duty: "   ", with: .invalidDuty)
        reject("資料", duty: "開發\n維護", with: .invalidDuty)
        reject("資料", duty: String(repeating: "組", count: 61), with: .invalidDuty)
        reject("資料\n", with: .invalidName)
        reject(String(repeating: "組", count: 21), with: .invalidName)

        let second = try scene.add("SITE")
        XCTAssertEqual(center.departments, [first, second])
        for number in 3...8 { _ = try scene.add("部門 \(number)") }
        reject("第九組", with: .departmentLimitReached)
        XCTAssertEqual(center.departments.count, 8)
    }

    func testDeliveryPrioritizesUserAcrossConversationsAndSerializesEachRecipient() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let firstConversation = try scene.open(ems, site)
        let secondConversation = try scene.open(ems, site)

        let first = try scene.send(firstConversation, from: .department(site.id), to: .department(ems.id))
        scene.now.addTimeInterval(120)
        let second = try scene.send(secondConversation, from: .department(site.id), to: .department(ems.id))
        scene.now.addTimeInterval(60)
        let interruption = try scene.send(secondConversation, from: .user, to: .department(ems.id), kind: .interjection)

        for expected in [interruption, first, second] {
            let delivery = try XCTUnwrap(try scene.center.nextDelivery(for: ems.id))
            XCTAssertEqual(delivery.message.id, expected.id)
            XCTAssertEqual(delivery.message.deliveryState(for: ems.id), .sending)
            XCTAssertNil(try scene.center.nextDelivery(for: ems.id))
            try scene.center.reportDelivery(delivery.address, outcome: .delivered)
            XCTAssertEqual(
                try scene.message(expected.id, in: delivery.address.conversationID).deliveryState(for: ems.id),
                .delivered
            )
        }
        XCTAssertNil(try scene.center.nextDelivery(for: ems.id))
    }

    func testTenthAndTwentiethDepartmentMessagesPauseAndPreventBypass() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center

        for _ in 0..<3 {
            _ = try scene.send(conversation, from: .user, to: .bothDepartments, kind: .assignment)
        }
        for _ in 0..<9 {
            _ = try scene.send(conversation, from: .department(site.id), to: .user)
        }
        XCTAssertEqual(try scene.conversation(conversation).departmentMessageCount, 9)
        let tenth = try scene.send(conversation, from: .department(site.id), to: .department(ems.id))
        XCTAssertEqual(tenth.deliveryState(for: ems.id), .held)
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.messageLimit))
        XCTAssertEqual(try scene.conversation(conversation).messages.count, 13)
        XCTAssertNil(try center.nextDelivery(for: ems.id))

        try center.resumeConversation(conversation)
        XCTAssertEqual(try scene.conversation(conversation).messageLimit, 20)
        XCTAssertEqual(try scene.message(tenth.id, in: conversation).deliveryState(for: ems.id), .waiting)

        for _ in 11..<20 {
            _ = try scene.send(conversation, from: .department(site.id), to: .department(ems.id))
        }
        let twentieth = try scene.send(conversation, from: .department(ems.id), to: .department(site.id))
        XCTAssertEqual(twentieth.deliveryState(for: site.id), .held)
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.messageLimit))
        XCTAssertEqual(try scene.conversation(conversation).departmentMessageCount, 20)
        XCTAssertThrowsError(try scene.open(site, ems, from: .department(site.id))) {
            XCTAssertEqual($0 as? DepartmentError, .conversationAlreadyOpen(conversation))
        }
        XCTAssertNoThrow(try scene.open(site, ems))
    }

    func testConversationAndGlobalPausesKeepHeldMessagesBehindUserInterjections() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let splex = try scene.add("SPLEX")
        let first = try scene.open(ems, site)
        let other = try scene.open(site, splex)
        let center = scene.center

        let outgoing = try scene.send(first, from: .user, to: .department(site.id))
        let inFlight = try XCTUnwrap(try center.nextDelivery(for: site.id))
        XCTAssertEqual(inFlight.message.id, outgoing.id)
        try center.pauseConversation(first)
        XCTAssertEqual(try scene.message(outgoing.id, in: first).deliveryState(for: site.id), .sending)
        try center.reportDelivery(inFlight.address, outcome: .delivered)

        let held = try scene.send(first, from: .department(site.id), to: .department(ems.id))
        XCTAssertEqual(held.deliveryState(for: ems.id), .held)
        XCTAssertThrowsError(try scene.send(first, from: .department(site.id), to: .department(ems.id))) {
            XCTAssertEqual($0 as? DepartmentError, .alreadyHeldDuringPause)
        }
        scene.now.addTimeInterval(1)
        let interjection = try scene.send(first, from: .user, to: .bothDepartments, kind: .interjection)
        let elsewhere = try scene.send(other, from: .department(splex.id), to: .department(site.id))
        let otherDelivery = try XCTUnwrap(try center.nextDelivery(for: site.id))
        XCTAssertEqual(otherDelivery.message.id, elsewhere.id)
        try center.reportDelivery(otherDelivery.address, outcome: .delivered)
        XCTAssertNil(try center.nextDelivery(for: ems.id))
        XCTAssertNil(try center.nextDelivery(for: site.id))

        try center.resumeConversation(first)
        let firstDelivery = try XCTUnwrap(try center.nextDelivery(for: ems.id))
        XCTAssertEqual(firstDelivery.message.id, interjection.id)
        try center.reportDelivery(firstDelivery.address, outcome: .delivered)
        XCTAssertEqual(try scene.message(interjection.id, in: first).deliveryState(for: site.id), .waiting)
        let secondDelivery = try XCTUnwrap(try center.nextDelivery(for: ems.id))
        XCTAssertEqual(secondDelivery.message.id, held.id)
        try center.reportDelivery(secondDelivery.address, outcome: .delivered)

        try center.pauseConversation(first)
        try center.setAllPaused(true)
        let globalHeld = try scene.send(other, from: .department(site.id), to: .department(splex.id))
        _ = try scene.send(other, from: .user, to: .department(splex.id), kind: .interjection)
        XCTAssertEqual(globalHeld.deliveryState(for: splex.id), .held)
        XCTAssertNil(try center.nextDelivery(for: splex.id))
        try center.setAllPaused(false)
        XCTAssertEqual(try scene.conversation(first).state, .paused(.user))
        XCTAssertEqual(try scene.message(globalHeld.id, in: other).deliveryState(for: splex.id), .waiting)
        XCTAssertNotNil(try center.nextDelivery(for: splex.id))
        XCTAssertNil(try center.nextDelivery(for: site.id))
    }

    func testResumingOneConversationDuringGlobalPauseKeepsMessagesHeld() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center

        try center.pauseConversation(conversation)
        let held = try scene.send(conversation, from: .department(site.id), to: .department(ems.id))
        try center.setAllPaused(true)
        try center.resumeConversation(conversation)
        XCTAssertEqual(try scene.conversation(conversation).state, .active)
        XCTAssertEqual(try scene.message(held.id, in: conversation).deliveryState(for: ems.id), .held)
        XCTAssertNil(try center.nextDelivery(for: ems.id))

        try center.setAllPaused(false)
        XCTAssertEqual(try scene.message(held.id, in: conversation).deliveryState(for: ems.id), .waiting)
        XCTAssertEqual(try center.nextDelivery(for: ems.id)?.message.id, held.id)
    }

    func testUserDecisionsAreScopedBySenderAndConversationAndStoppingAddsSystemNotice() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let other = try scene.open(ems, site)
        let center = scene.center

        let question = try scene.send(conversation, from: .department(ems.id), to: .user, kind: .question)
        XCTAssertTrue(question.needsUserDecision)
        XCTAssertEqual(center.pendingDecisionCount(), 1)
        XCTAssertEqual(center.pendingDecisionCount(for: ems.id), 1)
        XCTAssertEqual(center.pendingDecisionCount(for: site.id), 0)
        XCTAssertNil(try center.nextDelivery(for: ems.id))
        XCTAssertNil(try center.nextDelivery(for: site.id))

        _ = try scene.send(conversation, from: .user, to: .department(site.id), kind: .interjection)
        _ = try scene.send(other, from: .user, to: .department(ems.id), kind: .interjection)
        XCTAssertEqual(center.pendingDecisionCount(), 1)
        _ = try scene.send(conversation, from: .user, to: .department(ems.id), kind: .interjection)
        XCTAssertEqual(center.pendingDecisionCount(), 0)
        XCTAssertFalse(try scene.message(question.id, in: conversation).needsUserDecision)

        let another = try scene.send(conversation, from: .department(ems.id), to: .user)
        XCTAssertEqual(center.pendingDecisionCount(for: ems.id), 1)
        try center.markHandled(another.id, in: conversation)
        XCTAssertEqual(center.pendingDecisionCount(), 0)

        try center.recordStoppedWithoutMessage(site.id, in: conversation)
        guard case .system(let notice) = try scene.conversation(conversation).entries.last else {
            return XCTFail("應在往來紀錄加入系統紀錄")
        }
        XCTAssertEqual(notice.body, "SITE 停下來了，沒有傳訊息")
        XCTAssertEqual(try scene.conversation(conversation).departmentMessageCount, 2)

        try center.pauseConversation(conversation)
        let heldQuestion = try scene.send(conversation, from: .department(ems.id), to: .user, kind: .question)
        XCTAssertTrue(heldQuestion.needsUserDecision)
        XCTAssertEqual(center.pendingDecisionCount(for: ems.id), 1)
        XCTAssertThrowsError(try scene.send(conversation, from: .department(ems.id), to: .department(site.id))) {
            XCTAssertEqual($0 as? DepartmentError, .alreadyHeldDuringPause)
        }
    }

    func testUsagePausesAtEightyAndOnlyOverridesUntilReset() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS", agent: .claude)
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center
        let reset = scene.now.addingTimeInterval(300)
        scene.usage[.claude] = DepartmentUsage(usedPercent: 79, resetsAt: reset)

        _ = try scene.send(conversation, from: .department(site.id), to: .department(ems.id))
        let delivery = try XCTUnwrap(try center.nextDelivery(for: ems.id))
        try center.reportDelivery(delivery.address, outcome: .delivered)

        scene.usage[.claude] = DepartmentUsage(usedPercent: 80, resetsAt: reset)
        _ = try scene.send(conversation, from: .user, to: .department(site.id))
        XCTAssertNil(try center.nextDelivery(for: site.id))
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.usage))
        try center.resumeConversation(conversation)
        let resumed = try XCTUnwrap(try center.nextDelivery(for: site.id))
        try center.reportDelivery(resumed.address, outcome: .delivered)

        scene.now = reset.addingTimeInterval(1)
        scene.usage[.claude] = DepartmentUsage(usedPercent: 85, resetsAt: reset)
        _ = try scene.send(conversation, from: .department(ems.id), to: .department(site.id))
        XCTAssertNil(try center.nextDelivery(for: site.id))
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.usage))

        let splex = try scene.add("SPLEX")
        let noUsageLimit = try scene.open(site, splex)
        let allowed = try scene.send(noUsageLimit, from: .department(splex.id), to: .department(site.id))
        XCTAssertEqual(try center.nextDelivery(for: site.id)?.message.id, allowed.id)
        XCTAssertEqual(try scene.conversation(noUsageLimit).state, .active)
    }

    func testUsageOverrideExpiresAtTheExactResetTime() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS", agent: .claude)
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center
        let reset = scene.now.addingTimeInterval(300)
        scene.usage[.claude] = DepartmentUsage(usedPercent: 85, resetsAt: reset)

        _ = try scene.send(conversation, from: .user, to: .department(site.id), kind: .interjection)
        XCTAssertNil(try center.nextDelivery(for: site.id))
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.usage))
        try center.resumeConversation(conversation)

        scene.now = reset
        XCTAssertNil(try center.nextDelivery(for: site.id))
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.usage))
    }

    func testUnconfirmedDeliveryCanBeRetriedOrManuallyConfirmed() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center
        let message = try scene.send(conversation, from: .user, to: .bothDepartments)
        let first = try XCTUnwrap(try center.nextDelivery(for: ems.id))
        try center.reportDelivery(first.address, outcome: .unconfirmed)
        XCTAssertEqual(try scene.message(message.id, in: conversation).deliveryState(for: ems.id), .unconfirmed)
        XCTAssertEqual(try scene.message(message.id, in: conversation).deliveryState(for: site.id), .waiting)
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.unconfirmedDelivery))
        XCTAssertNil(try center.nextDelivery(for: site.id))

        try center.resolveUnconfirmedDelivery(first.address, resolution: .retry)
        XCTAssertEqual(try scene.message(message.id, in: conversation).deliveryState(for: ems.id), .held)
        try center.resumeConversation(conversation)
        let retry = try XCTUnwrap(try center.nextDelivery(for: ems.id))
        XCTAssertEqual(retry.message.id, message.id)
        try center.reportDelivery(retry.address, outcome: .unconfirmed)
        try center.resolveUnconfirmedDelivery(retry.address, resolution: .assumeDelivered)
        XCTAssertEqual(try scene.message(message.id, in: conversation).deliveryState(for: ems.id), .delivered)
        try center.resumeConversation(conversation)
        XCTAssertNil(try center.nextDelivery(for: ems.id))
        XCTAssertEqual(try center.nextDelivery(for: site.id)?.message.id, message.id)
        XCTAssertEqual(try scene.conversation(conversation).messages.count, 1)
    }

    func testLateUnconfirmedDeliveryDoesNotReopenEndedConversation() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site)
        let center = scene.center

        let message = try scene.send(conversation, from: .user, to: .department(site.id))
        let delivery = try XCTUnwrap(try center.nextDelivery(for: site.id))
        try center.endConversation(conversation)
        try center.reportDelivery(delivery.address, outcome: .unconfirmed)
        XCTAssertEqual(try scene.message(message.id, in: conversation).deliveryState(for: site.id), .unconfirmed)
        XCTAssertEqual(try scene.conversation(conversation).state, .ended)
    }

    func testEndingReopeningAndWorkspaceRemovalPreserveHistory() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let conversation = try scene.open(ems, site, from: .department(site.id))
        let center = scene.center
        let pane = PaneID()
        try center.updateDepartment(ems.id, name: "維護", duty: "修正程式")
        try center.setPane(pane, for: ems.id)
        XCTAssertEqual(center.departments.first?.paneID, pane)

        let message = try scene.send(conversation, from: .user, to: .bothDepartments)
        let delivery = try XCTUnwrap(try center.nextDelivery(for: site.id))
        try center.endConversation(conversation)
        XCTAssertEqual(try scene.message(message.id, in: conversation).deliveryState(for: ems.id), .unsent)
        try center.reportDelivery(delivery.address, outcome: .delivered)
        XCTAssertEqual(try scene.message(message.id, in: conversation).deliveryState(for: site.id), .delivered)
        try center.reopenConversation(conversation)
        XCTAssertEqual(try scene.conversation(conversation).state, .paused(.user))
        XCTAssertNil(try center.nextDelivery(for: ems.id))

        try center.workspaceRemoved(ems.workspaceID)
        XCTAssertEqual(center.departments, [site])
        XCTAssertEqual(try scene.conversation(conversation).state, .ended)
        XCTAssertEqual(try scene.conversation(conversation).participants.first?.name, "維護")
        XCTAssertThrowsError(try center.reopenConversation(conversation)) {
            XCTAssertEqual($0 as? DepartmentError, .departmentNotFound)
        }
    }

    func testKeepsFiftyMostRecentlyEndedConversationsAndAllOpenConversations() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let open = try scene.open(ems, site)
        let earliestOpened = try scene.open(ems, site)
        var ended: [DepartmentConversationID] = []
        for _ in 0..<50 {
            let id = try scene.open(ems, site)
            try scene.center.endConversation(id)
            ended.append(id)
        }
        try scene.center.endConversation(earliestOpened)
        XCTAssertEqual(scene.center.conversations.count, 51)
        XCTAssertFalse(scene.center.conversations.contains { $0.id == ended[0] })
        XCTAssertEqual(try scene.conversation(open).state, .active)
        XCTAssertEqual(try scene.conversation(earliestOpened).state, .ended)
    }

    func testTopicMessageAndParticipantValidation() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let other = try scene.add("SPLEX")
        XCTAssertThrowsError(try scene.center.openConversation(topic: " ", between: ems.id, and: site.id)) {
            XCTAssertEqual($0 as? DepartmentError, .invalidTopic)
        }
        XCTAssertThrowsError(try scene.open(ems, ems)) {
            XCTAssertEqual($0 as? DepartmentError, .participantsMustDiffer)
        }
        let conversation = try scene.open(ems, site)
        XCTAssertThrowsError(try scene.send(conversation, from: .department(other.id), to: .user)) {
            XCTAssertEqual($0 as? DepartmentError, .senderNotInConversation)
        }
        XCTAssertThrowsError(try scene.send(conversation, from: .user, to: .department(other.id))) {
            XCTAssertEqual($0 as? DepartmentError, .invalidRecipient)
        }
        XCTAssertThrowsError(try scene.send(conversation, from: .user, to: .bothDepartments, body: "  \n")) {
            XCTAssertEqual($0 as? DepartmentError, .invalidMessageBody)
        }
        let limit = String(repeating: "組", count: 5_461) + "a"
        XCTAssertThrowsError(try scene.send(conversation, from: .user, to: .bothDepartments, body: limit + "b")) {
            XCTAssertEqual($0 as? DepartmentError, .invalidMessageBody)
        }
        let accepted = try scene.send(conversation, from: .user, to: .bothDepartments, body: " \(limit) ")
        XCTAssertEqual(accepted.body, limit)
        XCTAssertEqual(try scene.conversation(conversation).messages.count, 1)
    }
}
