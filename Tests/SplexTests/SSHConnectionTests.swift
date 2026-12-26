import XCTest
@testable import Splex

@MainActor
final class SSHConnectionTests: XCTestCase {
    private let engine = FakeTerminalEngine()

    private func makeManager(document: WorkspaceDocument = WorkspaceDocument()) -> WorkspaceManager {
        WorkspaceManager(
            document: document,
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/other"].contains($0) }, locateConversation: { _ in nil })
    }

    private func command(_ text: String) throws -> SSHCommand {
        try SSHCommand.parse(text).get()
    }

    private func makeWorkspace(in manager: WorkspaceManager, name: String = "App") throws -> WorkspaceID {
        try manager.createWorkspace(name: name, workingDirectory: "/work/app", linkToProject: false)
    }

    /// 把編碼後的文件改成 JSON 物件，方便模擬舊版或壞掉的檔案。
    private func jsonObject(of document: WorkspaceDocument) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as? [String: Any])
    }

    func testOldDocumentDecodes() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)
        var json = try jsonObject(of: manager.document)
        var workspaces = try XCTUnwrap(json["workspaces"] as? [[String: Any]])
        workspaces[0].removeValue(forKey: "sshConnections")
        json["workspaces"] = workspaces

        let decoded = try JSONDecoder().decode(
            WorkspaceDocument.self, from: JSONSerialization.data(withJSONObject: json))

        XCTAssertNil(decoded.workspaces[0].sshConnections)
        XCTAssertEqual(makeManager(document: decoded).sshConnections(in: workspaceID), [])
    }

    func testBrokenConnectionIsDroppedOthersKept() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)
        _ = try manager.addSSHConnection(name: "甲", command: command("a@one"), to: workspaceID)
        _ = try manager.addSSHConnection(name: "乙", command: command("b@two"), to: workspaceID)
        _ = try manager.addSSHConnection(name: "丙", command: command("c@three"), to: workspaceID)
        var json = try jsonObject(of: manager.document)
        var workspaces = try XCTUnwrap(json["workspaces"] as? [[String: Any]])
        var connections = try XCTUnwrap(workspaces[0]["sshConnections"] as? [[String: Any]])
        connections[1]["command"] = ["arguments": "不是陣列"]
        workspaces[0]["sshConnections"] = connections
        json["workspaces"] = workspaces

        let decoded = try JSONDecoder().decode(
            WorkspaceDocument.self, from: JSONSerialization.data(withJSONObject: json))

        XCTAssertEqual(decoded.workspaces.count, 1)
        XCTAssertEqual(makeManager(document: decoded).sshConnections(in: workspaceID).map(\.name), ["甲", "丙"])
    }

    func testAddUsesDestinationWhenNameBlank() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)

        let id = try manager.addSSHConnection(name: "  ", command: command("-l u host"), to: workspaceID)

        let connection = try XCTUnwrap(manager.sshConnections(in: workspaceID).first)
        XCTAssertEqual(connection.id, id)
        XCTAssertEqual(connection.name, "u@host")
    }

    func testAddRejectsDuplicateArgumentsAndMissingWorkspace() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)
        _ = try manager.addSSHConnection(name: "甲", command: command("u@host -p 2222"), to: workspaceID)

        XCTAssertThrowsError(
            try manager.addSSHConnection(name: "乙", command: command("u@host -p 2222"), to: workspaceID)
        ) { XCTAssertEqual($0 as? SSHConnectionError, .duplicate) }
        XCTAssertThrowsError(
            try manager.addSSHConnection(name: "乙", command: command("u@host"), to: WorkspaceID())
        ) { XCTAssertEqual($0 as? SSHConnectionError, .workspaceNotFound) }
        XCTAssertEqual(manager.sshConnections(in: workspaceID).count, 1)
        XCTAssertEqual(SSHConnectionError.workspaceNotFound.message, "這個 Workspace 已不存在。")
        XCTAssertEqual(SSHConnectionError.duplicate.message, "這個 Workspace 已經有相同參數的連線。")
    }

    func testSameArgumentsAllowedInDifferentWorkspaces() throws {
        let manager = makeManager()
        let first = try makeWorkspace(in: manager, name: "A")
        let second = try makeWorkspace(in: manager, name: "B")

        _ = try manager.addSSHConnection(name: "甲", command: command("u@host"), to: first)
        XCTAssertNoThrow(try manager.addSSHConnection(name: "甲", command: command("u@host"), to: second))
    }

    func testUpdateAllowsKeepingOwnArguments() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)
        let first = try manager.addSSHConnection(name: "甲", command: command("a@one"), to: workspaceID)
        _ = try manager.addSSHConnection(name: "乙", command: command("b@two"), to: workspaceID)

        try manager.updateSSHConnection(first, name: "改名", command: command("a@one"), in: workspaceID)
        XCTAssertEqual(manager.sshConnections(in: workspaceID).first?.name, "改名")

        XCTAssertThrowsError(
            try manager.updateSSHConnection(first, name: "改名", command: command("b@two"), in: workspaceID)
        ) { XCTAssertEqual($0 as? SSHConnectionError, .duplicate) }
        XCTAssertEqual(manager.sshConnections(in: workspaceID).first?.command, try command("a@one"))
    }

    /// 編輯 sheet 開著時從選單刪掉這條連線：按儲存要回報錯誤，不能當成成功。
    func testUpdateOfDeletedConnectionThrows() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)
        let id = try manager.addSSHConnection(name: "甲", command: command("a@one"), to: workspaceID)
        manager.removeSSHConnection(id, in: workspaceID)

        XCTAssertThrowsError(
            try manager.updateSSHConnection(id, name: "改名", command: command("a@one"), in: workspaceID)
        ) { XCTAssertEqual($0 as? SSHConnectionError, .connectionNotFound) }
        XCTAssertEqual(manager.sshConnections(in: workspaceID), [], "不會因為儲存又加回來")
        XCTAssertEqual(SSHConnectionError.connectionNotFound.message, "這個連線已被刪除。")
    }

    func testRemoveDeletesOnlyThatConnection() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)
        let first = try manager.addSSHConnection(name: "甲", command: command("a@one"), to: workspaceID)
        _ = try manager.addSSHConnection(name: "乙", command: command("b@two"), to: workspaceID)

        manager.removeSSHConnection(first, in: workspaceID)

        XCTAssertEqual(manager.sshConnections(in: workspaceID).map(\.name), ["乙"])
    }

    func testConnectionsSurviveRoundTrip() throws {
        let manager = makeManager()
        let workspaceID = try makeWorkspace(in: manager)
        _ = try manager.addSSHConnection(name: "甲", command: command("a@one -p 22"), to: workspaceID)
        _ = try manager.addSSHConnection(name: "乙", command: command("b@two"), to: workspaceID)

        let decoded = try JSONDecoder().decode(
            WorkspaceDocument.self, from: JSONEncoder().encode(manager.document))

        XCTAssertEqual(decoded, manager.document)
        XCTAssertEqual(makeManager(document: decoded).sshConnections(in: workspaceID).count, 2)
    }
}
