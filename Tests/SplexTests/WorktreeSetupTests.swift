import XCTest
@testable import Splex

@MainActor
final class WorktreeSetupTests: XCTestCase {
    // MARK: - port 分配

    func testNextPortStartsAt4100() {
        XCTAssertEqual(TaskPort.next(excluding: []), 4100)
    }

    func testNextPortSkipsUsed() {
        XCTAssertEqual(TaskPort.next(excluding: [4100, 4110]), 4120)
    }

    func testNextPortReturnsNilWhenExhausted() {
        let all = Set(stride(from: TaskPort.first, through: TaskPort.last, by: TaskPort.stride))
        XCTAssertNil(TaskPort.next(excluding: all))
    }

    // MARK: - 設定驗證

    func testSetupValidation() {
        XCTAssertEqual(WorktreeSetup(command: "  \n").validated(), .failure(.emptyCommand))
        XCTAssertEqual(WorktreeSetup(command: "make", timeoutMinutes: 0).validated(), .failure(.invalidTimeout))
        XCTAssertEqual(WorktreeSetup(command: "make", timeoutMinutes: 31).validated(), .failure(.invalidTimeout))
        XCTAssertEqual(WorktreeSetup(command: " make \n").validated(), .success(WorktreeSetup(command: "make")))
    }

    // MARK: - Codable

    private func projectJSON(mutating change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        let project = ProjectModel(id: ProjectID(), name: "app", rootDirectory: "/work/app", worktreeSetup: WorktreeSetup(command: "npm i"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testProjectWithoutSetupDecodes() throws {
        let data = try projectJSON { $0.removeValue(forKey: "worktreeSetup") }
        XCTAssertNil(try JSONDecoder().decode(ProjectModel.self, from: data).worktreeSetup)
    }

    func testProjectSetupRoundTrips() throws {
        let decoded = try JSONDecoder().decode(ProjectModel.self, from: projectJSON())
        XCTAssertEqual(decoded.worktreeSetup, WorktreeSetup(command: "npm i"))
    }

    func testBrokenSetupDoesNotBreakProject() throws {
        let data = try projectJSON { $0["worktreeSetup"] = "壞掉" }
        let decoded = try JSONDecoder().decode(ProjectModel.self, from: data)
        XCTAssertNil(decoded.worktreeSetup)
        XCTAssertEqual(decoded.name, "app")
        XCTAssertEqual(decoded.rootDirectory, "/work/app")
    }

    private func task(port: Int?) -> TaskModel {
        var task = TaskManagerTests.task(state: .working, path: "/work/app-wt/fix")
        task.port = port
        return task
    }

    func testTaskPortRoundTrips() throws {
        let original = task(port: 4120)
        let decoded = try JSONDecoder().decode(TaskModel.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded.port, 4120)
    }

    func testOldTaskRecordHasNoPort() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(task(port: 4120))) as? [String: Any])
        object.removeValue(forKey: "port")
        let decoded = try JSONDecoder().decode(TaskModel.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.port)
    }

    // MARK: - 儲存

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true })
    }

    func testSaveWorktreeSetupCreatesProject() {
        let workspaces = makeManager()
        let setup = WorktreeSetup(command: "npm i")
        let projectID = workspaces.saveWorktreeSetup(setup, forRepository: "/work/app")
        XCTAssertEqual(workspaces.project(forRepository: "/work/app")?.id, projectID)
        XCTAssertEqual(workspaces.project(forRepository: "/work/app")?.worktreeSetup, setup)

        workspaces.saveWorktreeSetup(nil, forRepository: "/work/app")
        XCTAssertNil(workspaces.project(forRepository: "/work/app")?.worktreeSetup)
    }
}
