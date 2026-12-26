import Darwin
import XCTest
@testable import Splex

/// App 怎麼接起控制通道：還原終端機之前就套用控制用的環境變數，啟動服務後還原的終端機都能用自己的 token，
/// 結束時停止服務並移除 socket（spec 5、6.2）。
@MainActor
final class ControlServiceAssemblyTests: XCTestCase {
    private static let helpersPath = "/Applications/Splex.app/Contents/Helpers"
    private static let processPath = "/usr/bin:/bin"

    private var engine = FakeTerminalEngine()
    private var temporaryDirectory: String?
    private var assemblies: [ControlServiceAssembly] = []
    private var controller: MainWindowController?

    override func tearDown() async throws {
        for assembly in assemblies {
            assembly.stop()
            assembly.closeSocket()
        }
        assemblies = []
        controller?.window?.orderOut(nil)
        controller = nil
        if let temporaryDirectory { try? FileManager.default.removeItem(atPath: temporaryDirectory) }
        try await super.tearDown()
    }

    private func makeAssembly(_ preparation: ControlEndpoint.Preparation) -> ControlServiceAssembly {
        let assembly = ControlServiceAssembly(
            preparation: preparation, helpersPath: Self.helpersPath, processPath: Self.processPath)
        assemblies.append(assembly)
        return assembly
    }

    /// 暫存目錄裡真的 bind 好的 socket；回傳 assembly 與 socket 路徑。
    private func makeReadyAssembly() throws -> (ControlServiceAssembly, String) {
        let directory = try ControlSocketTestSupport.makeTemporaryDirectory()
        temporaryDirectory = directory
        let preparation = ControlEndpoint.prepare(directory: URL(fileURLWithPath: directory).appendingPathComponent("control"))
        guard case .ready(let socket) = preparation else {
            XCTFail("暫存目錄應該準備得起來：\(preparation)")
            throw ControlSocketTestSupport.SocketError(operation: "prepare", code: 0)
        }
        return (makeAssembly(preparation), socket.path)
    }

    /// 上次結束時還開著兩個 Workspace 的終端機。
    private func documentFromLastRun() throws -> WorkspaceDocument {
        let previous = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        _ = try previous.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        _ = try previous.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        previous.prepareForTermination()
        return previous.document
    }

    /// AppDelegate 的順序：先有 `sessionEnvironment`，才建 `WorkspaceManager` 並還原終端機。
    private func restoreLastRun(with assembly: ControlServiceAssembly) throws -> WorkspaceManager {
        let manager = WorkspaceManager(
            document: try documentFromLastRun(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil }, sessionEnvironment: assembly.sessionEnvironment)
        manager.restoreSessionsFromLastRun()
        return manager
    }

    func testDelegateWiresEnvironmentBeforeRestoring() throws {
        let (ready, socketPath) = try makeReadyAssembly()
        _ = try restoreLastRun(with: ready)

        XCTAssertEqual(engine.createdSessions.count, 2, "兩個終端機都還原")
        let tokens = engine.createdSessions.compactMap { $0.configuration.environment["SPLEX_SESSION_TOKEN"] }
        XCTAssertEqual(tokens.count, 2, "還原的終端機都有 token")
        XCTAssertEqual(Set(tokens).count, 2, "每個終端機的 token 不同")
        for session in engine.createdSessions {
            let environment = session.configuration.environment
            XCTAssertEqual(environment["SPLEX_SOCKET"], socketPath)
            XCTAssertEqual(environment["SPLEX_CLI"], Self.helpersPath + "/splex")
            XCTAssertEqual(environment["PATH"], Self.helpersPath + ":" + Self.processPath)
        }

        engine = FakeTerminalEngine()
        let unavailable = makeAssembly(.unavailable("同一個 bundle id 的另一個 Splex 正在服務"))
        _ = try restoreLastRun(with: unavailable)

        XCTAssertEqual(engine.createdSessions.count, 2)
        for session in engine.createdSessions {
            let splexKeys = session.configuration.environment.keys.filter { $0.hasPrefix("SPLEX_") }
            XCTAssertEqual(splexKeys, ["SPLEX_CLI"], "不服務時只注入 SPLEX_CLI 與 PATH")
            XCTAssertEqual(session.configuration.environment["PATH"], Self.helpersPath + ":" + Self.processPath)
        }
    }

    /// 還原時發的 token 在服務開始後都還有效（還原途中不能把前一個終端機的 token 清掉）；
    /// 終端機結束後它的 token 立刻失效（spec 5）；結束時先停止服務，最後才移除 socket。
    func testStartServesEveryRestoredTerminalAndQuitRemovesSocket() throws {
        let (assembly, socketPath) = try makeReadyAssembly()
        let workspaces = try restoreLastRun(with: assembly)
        let tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller

        assembly.start(workspaces: workspaces, tasks: tasks, window: controller)

        XCTAssertNotNil(workspaces.afterStatusRefresh, "每輪狀態刷新後檢查等待中的 task wait")
        let tokens = engine.createdSessions.compactMap { $0.configuration.environment["SPLEX_SESSION_TOKEN"] }
        XCTAssertEqual(tokens.count, 2)
        for token in tokens {
            XCTAssertEqual(try send(.taskList, token: token, to: socketPath), .tasks([]), "還原的終端機 token 有效")
        }

        // 還原依 Workspace 的順序進行：第一個建立的終端機屬於第一個 Workspace。
        workspaces.terminateSessions(in: try XCTUnwrap(workspaces.workspaces.first).id)
        guard case .failure(.unauthorized, _) = try send(.taskList, token: tokens[0], to: socketPath) else {
            return XCTFail("結束的終端機 token 應該立刻失效")
        }
        XCTAssertEqual(try send(.taskList, token: tokens[1], to: socketPath), .tasks([]), "其他終端機不受影響")

        assembly.stop()
        // socket 還在 listen（最後才關），連得上但沒有人 accept；主執行緒的 run loop 照常跑，
        // 若 server 還在服務，handler 會回應。
        let late = try exchange(.taskList, token: tokens[1], socketPath: socketPath, receiveTimeout: 1)
        XCTAssertTrue(late.isEmpty, "停止後不再處理請求：\(String(decoding: late, as: UTF8.self))")
        assembly.closeSocket()
        XCTAssertNil(ControlSocketTestSupport.identity(of: socketPath), "結束時移除自己的 socket")
    }

    func testTabListOverSocket() throws {
        let (assembly, socketPath) = try makeReadyAssembly()
        let workspaces = try restoreLastRun(with: assembly)
        let tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        assembly.start(workspaces: workspaces, tasks: tasks, window: controller)
        let token = try XCTUnwrap(engine.createdSessions.first?.configuration.environment["SPLEX_SESSION_TOKEN"])

        XCTAssertEqual(try send(.tabList, token: token, to: socketPath), .tabAgents([]))
    }

    /// 鎖住接線：Assembly 設定的 `afterStatusRefresh` 要呼叫 Tab agent 的等待協調器，關掉的 Tab 才會讓 `tab.wait` 回 gone。
    func testTabWaitReturnsGoneWhenTabClosedAfterStatusRefresh() throws {
        let (assembly, socketPath) = try makeReadyAssembly()
        let workspaces = try restoreLastRun(with: assembly)
        let tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        assembly.start(workspaces: workspaces, tasks: tasks, window: controller)
        let token = try XCTUnwrap(engine.createdSessions.first?.configuration.environment["SPLEX_SESSION_TOKEN"])

        let created = try send(
            .tabNew(TabNewArguments(name: "write-tests", prompt: "寫測試", agentType: .claude)),
            token: token, to: socketPath)
        guard case .tabCreated(let tabCreated) = created else { return XCTFail("應該建立 Tab agent：\(created)") }
        let tabID = tabCreated.tab.id
        let record = try XCTUnwrap(workspaces.tabAgents.first)

        let waitFinished = expectation(description: "tab.wait 回應")
        let result = ResultBox()
        let request = ControlRequest(
            version: ControlProtocol.version, token: token, cwd: "/work/a", command: .tabWait(ids: [tabID], timeout: 60))
        DispatchQueue.global().async {
            result.value = Result {
                let client = try ControlTestClient(path: socketPath, receiveTimeout: 20)
                try client.send(request)
                return client.readToEnd()
            }
            waitFinished.fulfill()
        }
        // 讓等待先登記完成（handler 在主執行緒），再關掉 Tab 並刷新狀態。
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let workspaceID = try XCTUnwrap(workspaces.location(ofTabAgent: record)?.workspaceID)
        let tabIndex = try XCTUnwrap(workspaces.workspace(workspaceID)?.tabIndex(containing: record.paneID))
        let closingTab = try XCTUnwrap(workspaces.workspace(workspaceID)?.tabs[tabIndex].id)
        workspaces.closeTab(closingTab, in: workspaceID)
        workspaces.refreshStatuses()
        wait(for: [waitFinished], timeout: 25)

        let data = try XCTUnwrap(result.value).get()
        let response = try ControlResponse.decode(
            Data(data.dropLast()), for: .tabWait(ids: [tabID], timeout: 60))
        guard case .tabWait(let waited) = response else { return XCTFail("應該是 tab.wait 結果：\(response)") }
        XCTAssertEqual(waited.gone, [tabID])
        XCTAssertFalse(waited.timedOut)
    }

    private func send(_ command: ControlCommand, token: String, to socketPath: String) throws -> ControlResponse {
        try ControlResponse.decode(Data(exchange(command, token: token, socketPath: socketPath).dropLast()), for: command)
    }

    /// handler 在主執行緒，client 要在背景連線、送出與讀取；等待期間主執行緒的 run loop 照常跑。
    /// 回傳讀到的所有位元組（對方關閉或讀取逾時為止）。
    private func exchange(
        _ command: ControlCommand, token: String, socketPath: String, receiveTimeout: TimeInterval = 3
    ) throws -> Data {
        let request = ControlRequest(version: ControlProtocol.version, token: token, cwd: "/work/a", command: command)
        let finished = expectation(description: "讀取結束")
        let result = ResultBox()
        DispatchQueue.global().async {
            result.value = Result {
                let client = try ControlTestClient(path: socketPath, receiveTimeout: receiveTimeout)
                try client.send(request)
                return client.readToEnd()
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: receiveTimeout + 5)
        return try XCTUnwrap(result.value).get()
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<Data, Error>?

        var value: Result<Data, Error>? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }
}
