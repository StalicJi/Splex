import XCTest
@testable import Splex

final class TabAgentModelTests: XCTestCase {
    private func makeRecord(name: String = "write-tests", agent: TaskAgent = .claude) -> TabAgentModel {
        TabAgentModel(
            id: TabAgentID(), paneID: PaneID(), name: name, agentType: agent, workingDirectory: "/work/a",
            origin: TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "A"),
            createdAt: Date(timeIntervalSince1970: 100))
    }

    private func makeWorkspace() -> WorkspaceModel {
        WorkspaceModel(
            id: WorkspaceID(), name: "A", projectID: nil, workingDirectory: "/work/a",
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }

    func testLaunchPromptAppendsParagraphWithName() {
        let prompt = TabAgentBrief.launchPrompt(description: "補測試", name: "write-tests")
        XCTAssertEqual(
            prompt,
            "補測試\n\n（Splex）你是 Tab agent「write-tests」，由同一個目錄裡的另一個 agent 開啟；這個目錄可能同時有其他 agent 在改檔案。描述另有指示時以描述為準。")
    }

    func testTabAgentRoundTrips() throws {
        let record = makeRecord(agent: .codex)
        let data = try JSONEncoder().encode(record)
        XCTAssertTrue(try XCTUnwrap(String(data: data, encoding: .utf8)).contains("\"agentType\":\"codex\""))
        XCTAssertEqual(try JSONDecoder().decode(TabAgentModel.self, from: data), record)
    }

    func testDocumentWithoutTabAgentsDecodes() throws {
        let data = try JSONEncoder().encode(WorkspaceDocument(workspaces: [makeWorkspace()]))
        let decoded = try JSONDecoder().decode(WorkspaceDocument.self, from: data)
        XCTAssertNil(decoded.tabAgents)
        XCTAssertEqual(decoded.workspaces.count, 1)
    }

    func testBrokenTabAgentDropsOnlyThatRecord() throws {
        var document = WorkspaceDocument(workspaces: [makeWorkspace()])
        document.tabAgents = LossyArray([makeRecord(name: "good"), makeRecord(name: "bad")])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as? [String: Any])
        var records = try XCTUnwrap(json["tabAgents"] as? [[String: Any]])
        records[1]["agentType"] = "copilot"
        json["tabAgents"] = records

        let decoded = try JSONDecoder().decode(
            WorkspaceDocument.self, from: JSONSerialization.data(withJSONObject: json))

        XCTAssertEqual(decoded.workspaces.count, 1)
        XCTAssertEqual(decoded.tabAgents?.elements.map(\.name), ["good"])
    }
}
