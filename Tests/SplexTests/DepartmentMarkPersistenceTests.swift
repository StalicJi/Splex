import XCTest
@testable import Splex

@MainActor
final class DepartmentMarkPersistenceTests: XCTestCase {
    func testAssignsLowestFreeMarkAndKeepsItAcrossRenameAndRestart() throws {
        let scene = try DepartmentTestScene()
        for number in 1...8 {
            _ = try scene.add("部門\(number)")
            XCTAssertEqual(try departmentRecords(scene).map { $0["markNumber"] as? Int },
                           (1...number).map { Optional($0) })
        }
        let original = scene.center.departments
        try scene.center.updateDepartment(original[2].id, name: "改名", duty: "新職責")
        try scene.center.setPane(PaneID(), for: original[2].id)
        try scene.center.removeDepartment(original[1].id)
        _ = try scene.add("新部門")
        let expected = [1, 3, 4, 5, 6, 7, 8, 2].map { Optional($0) }
        XCTAssertEqual(try departmentRecords(scene).map { $0["markNumber"] as? Int }, expected)
        XCTAssertEqual(try scene.reload().departments, scene.center.departments)
        XCTAssertEqual(try departmentRecords(scene).map { $0["markNumber"] as? Int }, expected)
    }

    func testLoadsLegacyDepartmentsAndConversationWithoutDroppingHistory() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let splex = try scene.add("SPLEX")
        let retired = try scene.add("舊部門")
        let active = try scene.open(ems, site)
        let ended = try scene.open(splex, retired)
        let first = try scene.send(active, from: .department(ems.id), to: .user, body: "進行中對話")
        let last = try scene.send(ended, from: .department(retired.id), to: .user, body: "已移除部門的訊息")
        try scene.center.removeDepartment(retired.id)
        try editJSON(scene) { json in
            json["departments"] = try withoutMarks(json["departments"])
            var conversations = try records(json["conversations"])
            for index in conversations.indices {
                conversations[index]["participants"] = try withoutMarks(conversations[index]["participants"])
            }
            json["conversations"] = conversations
        }

        let loaded = try scene.reload()
        XCTAssertEqual(loaded.departments.map(\.id), [ems.id, site.id, splex.id])
        XCTAssertEqual(try scene.conversation(active, in: loaded).messages, [first])
        XCTAssertEqual(try scene.conversation(ended, in: loaded).messages, [last])
        XCTAssertEqual(try scene.conversation(ended, in: loaded).participants.map(\.name), ["SPLEX", "舊部門"])
        XCTAssertEqual(try departmentRecords(scene).map { $0["markNumber"] as? Int }, [1, 2, 3])
        let participants = try records(readJSON(scene)["conversations"]).map { try records($0["participants"]) }
        XCTAssertEqual(participants.map { $0.map { $0["markNumber"] as? Int } }, [[1, 2], [3, nil]])
        let reloaded = try scene.reload()
        XCTAssertEqual(reloaded.departments, loaded.departments)
        XCTAssertEqual(reloaded.conversations, loaded.conversations)
    }

    func testRepairsDuplicateAndOutOfRangeMarksWithoutChangingValidAssignments() throws {
        let scene = try DepartmentTestScene()
        let departments = try (1...5).map { try scene.add("部門\($0)") }
        let conversation = try scene.open(departments[1], departments[3])
        try editJSON(scene) { json in
            var departments = try records(json["departments"])
            for (index, number) in [2, 2, 0, 9, 1].enumerated() {
                departments[index]["markNumber"] = number
            }
            json["departments"] = departments
            var conversations = try records(json["conversations"])
            var participants = try records(conversations[0]["participants"])
            participants[0]["markNumber"] = -1
            participants[1]["markNumber"] = 9
            conversations[0]["participants"] = participants
            json["conversations"] = conversations
        }

        let loaded = try scene.reload()
        XCTAssertEqual(loaded.departments.map(\.id), departments.map(\.id))
        XCTAssertEqual(try scene.conversation(conversation, in: loaded).participants.map(\.id),
                       [departments[1].id, departments[3].id])
        XCTAssertEqual(try departmentRecords(scene).map { $0["markNumber"] as? Int }, [2, 3, 4, 5, 1])
        let thread = try XCTUnwrap(try records(readJSON(scene)["conversations"]).first)
        XCTAssertEqual(try records(thread["participants"]).map { $0["markNumber"] as? Int }, [3, 5])
        XCTAssertEqual(try scene.reload().departments, loaded.departments)
        XCTAssertEqual(try scene.reload().conversations, loaded.conversations)
    }

    func testSynchronizesLivingParticipantsAfterRepairAcrossActiveAndEndedConversations() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let retired = try scene.add("舊部門")
        let active = try scene.open(ems, site)
        let ended = try scene.open(site, retired)
        try scene.center.removeDepartment(retired.id)
        try editJSON(scene) { json in
            var departments = try records(json["departments"])
            departments[1]["markNumber"] = 1
            json["departments"] = departments
            var conversations = try records(json["conversations"])
            for index in conversations.indices {
                var participants = try records(conversations[index]["participants"])
                let siteIndex = try XCTUnwrap(participants.firstIndex { $0["name"] as? String == "SITE" })
                participants[siteIndex]["markNumber"] = 1
                conversations[index]["participants"] = participants
            }
            json["conversations"] = conversations
        }

        let loaded = try scene.reload()
        XCTAssertEqual(loaded.departments.map(\.markNumber), [1, 2])
        XCTAssertEqual(try scene.conversation(active, in: loaded).participants.map(\.markNumber), [1, 2])
        XCTAssertEqual(try scene.conversation(ended, in: loaded).participants.map(\.markNumber), [2, 3])
        XCTAssertEqual(try scene.reload().conversations, loaded.conversations)
    }

    func testInvalidMarkTypesPreserveDepartmentConversationAndMessages() throws {
        let scene = try DepartmentTestScene()
        let ems = try scene.add("EMS")
        let site = try scene.add("SITE")
        let retired = try scene.add("舊部門")
        let active = try scene.open(ems, site)
        let ended = try scene.open(site, retired)
        let first = try scene.send(active, from: .department(ems.id), to: .user)
        let last = try scene.send(ended, from: .department(retired.id), to: .user)
        try scene.center.removeDepartment(retired.id)
        try editJSON(scene) { json in
            var departments = try records(json["departments"])
            departments[0]["markNumber"] = 2.5
            departments[1]["markNumber"] = "2"
            json["departments"] = departments
            var conversations = try records(json["conversations"])
            for index in conversations.indices {
                var participants = try records(conversations[index]["participants"])
                participants[0]["markNumber"] = "1"
                participants[1]["markNumber"] = 2.5
                conversations[index]["participants"] = participants
            }
            json["conversations"] = conversations
        }

        let loaded = try scene.reload()
        XCTAssertEqual(loaded.departments.map(\.id), [ems.id, site.id])
        XCTAssertEqual(loaded.departments.map(\.markNumber), [1, 2])
        let loadedActive = try scene.conversation(active, in: loaded)
        let loadedEnded = try scene.conversation(ended, in: loaded)
        XCTAssertEqual(loadedActive.messages, [first])
        XCTAssertEqual(loadedActive.participants.map(\.markNumber), [1, 2])
        XCTAssertEqual(loadedEnded.messages, [last])
        XCTAssertEqual(loadedEnded.participants.map(\.markNumber), [2, nil])
        XCTAssertEqual(try scene.reload().conversations, loaded.conversations)
    }

    private func records(_ value: Any?) throws -> [[String: Any]] {
        try XCTUnwrap(value as? [[String: Any]])
    }

    private func withoutMarks(_ value: Any?) throws -> [[String: Any]] {
        try records(value).map { $0.filter { $0.key != "markNumber" } }
    }

    private func departmentRecords(_ scene: DepartmentTestScene) throws -> [[String: Any]] {
        try records(readJSON(scene)["departments"])
    }

    private func readJSON(_ scene: DepartmentTestScene) throws -> [String: Any] {
        let data = try Data(contentsOf: scene.repository.fileURL)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func editJSON(_ scene: DepartmentTestScene, edit: (inout [String: Any]) throws -> Void) throws {
        var json = try readJSON(scene)
        try edit(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: scene.repository.fileURL)
    }
}
