import Darwin
import XCTest
@testable import Splex

/// 重新開啟 App 時自動重新啟動上次還在執行的終端機，並接回 AI CLI 的對話。使用假引擎與假的對話查詢。
@MainActor
final class SessionRestoreTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    /// false 模擬 AI CLI 在前景但讀不到它的對話（狀態檔還沒寫好，或對話還沒有內容）。
    private var locatesConversations = true

    /// 前景有 AI CLI 時回傳固定的對話 ID，模擬 CLI 狀態檔裡的紀錄。
    private func makeManager(document: WorkspaceDocument = WorkspaceDocument()) -> WorkspaceManager {
        WorkspaceManager(
            document: document,
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/a/src"].contains($0) },
            locateConversation: { [unowned self] session in
                guard locatesConversations else { return nil }
                return session.codingAgent.map { AgentConversation(agent: $0, id: "conversation-\($0.rawValue)") }
            })
    }

    /// 模擬關閉 App 再打開：存下結束前的文件，換一個新引擎建立 manager。
    private func relaunch(_ manager: WorkspaceManager) -> WorkspaceManager {
        manager.prepareForTermination()
        let saved = manager.document
        engine = FakeTerminalEngine()
        return makeManager(document: saved)
    }

    func testRelaunchResumesAgentConversationAndRestartsPlainShell() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(pane, placement: .right, in: id)
        let claude = engine.createdSessions[0]
        claude.codingAgent = .claude
        claude.simulateWorkingDirectoryChange("/work/a/src")

        let restored = relaunch(manager)
        XCTAssertTrue(engine.createdSessions.isEmpty, "建立 manager 時還不啟動，等 App 呼叫恢復")
        restored.restoreSessionsFromLastRun()

        XCTAssertEqual(restored.runningSessionCount(in: id), 2, "兩個窗格都重新啟動")
        let resumed = try XCTUnwrap(engine.createdSessions.first { $0.configuration.command != nil })
        let expected = AgentConversation(agent: .claude, id: "conversation-claude").resumeLaunch
        XCTAssertEqual(resumed.configuration.command, expected.command)
        XCTAssertEqual(resumed.configuration.environment[AgentConversation.resumeEnvironmentKey], "conversation-claude")
        XCTAssertEqual(resumed.configuration.workingDirectory, "/work/a/src", "在 AI CLI 原本的目錄接回")
        XCTAssertEqual(engine.createdSessions.filter { $0.configuration.command == nil }.count, 1, "一般窗格開回 Shell")
        XCTAssertFalse(restored.workspace(id)?.sessions.values.contains { $0.restartsOnLaunch == true } ?? true,
                       "恢復後不再標記，下次只看這次結束時的狀態")
        XCTAssertEqual(restored.workspace(id)?.tabs.map(\.layout), manager.workspace(id)?.tabs.map(\.layout),
                       "版面與窗格不變，只有 Session 換新")
    }

    /// App 當掉或被強制結束時沒有經過 prepareForTermination：存檔裡還是執行中，也要重新啟動並接回最近記下的對話。
    func testRelaunchAfterCrashUsesConversationRecordedFromTitleChange() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = engine.createdSessions[0]
        session.codingAgent = .codex
        session.simulateTitleChange("codex")
        XCTAssertEqual(manager.workspace(id)?.sessions.values.first?.agentConversation,
                       AgentConversation(agent: .codex, id: "conversation-codex"), "標題變動時記下對話")

        let crashed = manager.document
        engine = FakeTerminalEngine()
        let restored = makeManager(document: crashed)
        restored.restoreSessionsFromLastRun()

        let resumed = try XCTUnwrap(engine.createdSessions.first)
        XCTAssertEqual(resumed.configuration.environment[AgentConversation.resumeEnvironmentKey], "conversation-codex")
    }

    func testAgentLeftBeforeQuitRestartsPlainShell() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = engine.createdSessions[0]
        session.codingAgent = .copilot
        session.simulateTitleChange("copilot")
        session.codingAgent = nil

        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()

        XCTAssertNil(try XCTUnwrap(engine.createdSessions.first).configuration.command, "結束前已回到 Shell，不接回對話")
    }

    // MARK: - 接回中就結束

    /// 有一段 claude 對話、已重新開啟並開始接回的 App；claude 還沒上線。
    private func makeResumingManager() throws -> (manager: WorkspaceManager, session: FakeTerminalSession) {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions[0].codingAgent = .claude
        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()
        return (restored, try XCTUnwrap(engine.createdSessions.first))
    }

    private func conversationResumedAfterRelaunch(_ manager: WorkspaceManager) throws -> String? {
        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()
        return try XCTUnwrap(engine.createdSessions.first)
            .configuration.environment[AgentConversation.resumeEnvironmentKey]
    }

    func testQuitBeforeAgentStartsKeepsConversation() throws {
        let (manager, _) = try makeResumingManager()

        XCTAssertEqual(try conversationResumedAfterRelaunch(manager), "conversation-claude")
    }

    /// 啟動途中 shell 會改標題；這時查不到對話是因為 agent 還沒上線，App 當掉也要接得回。
    func testTitleChangeBeforeAgentStartsKeepsConversation() throws {
        let (manager, session) = try makeResumingManager()

        session.simulateTitleChange("~/a")

        XCTAssertEqual(manager.workspaces.first?.sessions.values.first?.agentConversation?.id, "conversation-claude")
    }

    /// agent 已上線，但還沒寫好自己的狀態檔。
    func testQuitBeforeAgentRegistersKeepsConversation() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .claude
        locatesConversations = false

        XCTAssertEqual(try conversationResumedAfterRelaunch(manager), "conversation-claude")
    }

    /// 接回失敗（例如對話已刪除）會留在 shell：停在提示字元就不再接回。
    func testResumeThatFellBackToShellIsForgotten() throws {
        let (manager, session) = try makeResumingManager()
        session.isAtShellPrompt = true

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    /// agent 上線過又離開，即使現在在跑別的程式，也不再接回。
    func testAgentThatStartedAndLeftIsForgotten() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .claude
        locatesConversations = false
        session.simulateTitleChange("claude")
        session.codingAgent = nil

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    /// 換成另一個 agent，原本那段不再接回。
    func testDifferentAgentReplacesPendingConversation() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .codex
        locatesConversations = false

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    /// 接回成功之後恢復原本的規則：查不到對話（例如 /clear 之後還沒有內容）就不接回。
    func testConversationClearedAfterResumeIsForgotten() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .claude
        session.simulateTitleChange("claude")
        locatesConversations = false

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    func testSessionsEndedBeforeQuitStayStopped() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        manager.terminateSessions(in: id)
        XCTAssertEqual(manager.runningSessionCount(in: id), 0)
        XCTAssertEqual(manager.workspace(id)?.tabs.count, 1, "窗格還在，只是終端機已結束")

        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()

        XCTAssertTrue(engine.createdSessions.isEmpty, "使用者自己結束的終端機重開後維持已結束")
    }

    func testManualRestartDoesNotResumeConversation() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions[0].codingAgent = .claude
        let restored = relaunch(manager)

        let pane = try XCTUnwrap(restored.workspace(id)?.selectedTab?.activePaneID)
        restored.restartSession(in: pane, workspaceID: id)

        XCTAssertNil(try XCTUnwrap(engine.createdSessions.first).configuration.command, "按「重新啟動」是開一般 Shell")
    }
}

extension SessionRestoreTests {
    func testClaudeDirectoryChangePreservesPaneAndReturnsToShell() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        let session = try original.session(in: pane)
        let process = try await fixture.foregroundClaude(in: fixture.a, session: session, id: "same-id")
        try fixture.writeTranscript("same-id", in: .a)
        session.simulateTitleChange("claude 在 A")
        XCTAssertEqual(original.manager.workspaces.first?.sessions.values.first?.agentConversation?.id, "same-id")

        try await fixture.changeDirectory(of: process, to: fixture.b)
        try fixture.moveTranscript("same-id", from: .a, to: .b)
        let restored = try fixture.relaunch(original)
        let resumed = try restored.session(in: pane)

        for (shell, hook) in [("/bin/zsh", false), ("/bin/bash", false), ("/bin/zsh", true)] {
            for exitCode in [0, 1, 127] {
                try await fixture.checkResume(
                    resumed, id: "same-id", startingIn: fixture.a, claudeDirectory: fixture.b,
                    shell: shell, exitCode: exitCode, chpwd: hook)
            }
        }
    }

    func testClaudeDirectoryAcrossConsecutiveRelaunches() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        let id = "same-id"
        try fixture.writeTranscript(id, in: .b)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: original.session(in: pane), id: id)

        let restoring = try fixture.relaunch(original)
        let beforeReady = try fixture.relaunch(restoring)
        try await fixture.checkResume(beforeReady.session(in: pane), id: id, startingIn: fixture.a,
                                      claudeDirectory: fixture.b, scenario: "claude 還沒上線就重開")

        _ = try await fixture.foregroundClaude(in: fixture.b, session: beforeReady.session(in: pane), id: id)
        let ready = try fixture.relaunch(beforeReady)
        try await fixture.checkResume(ready.session(in: pane), id: id, startingIn: fixture.a,
                                      claudeDirectory: fixture.b, scenario: "claude 在 B 上線後重開")

        let moved = try await fixture.foregroundClaude(in: fixture.b, session: ready.session(in: pane), id: id)
        try await fixture.changeDirectory(of: moved, to: fixture.c)
        try fixture.moveTranscript(id, from: .b, to: .c)
        let atC = try fixture.relaunch(ready)
        try await fixture.checkResume(atC.session(in: pane), id: id, startingIn: fixture.a,
                                      claudeDirectory: fixture.c, scenario: "再次換到 C")

        let back = try await fixture.foregroundClaude(in: fixture.c, session: atC.session(in: pane), id: id)
        try await fixture.changeDirectory(of: back, to: fixture.a)
        try fixture.moveTranscript(id, from: .c, to: .a)
        let atA = try fixture.relaunch(atC)
        try await fixture.checkResume(atA.session(in: pane), id: id, startingIn: fixture.a,
                                      claudeDirectory: fixture.a, legacy: true, scenario: "換回 A")
    }

    func testLeavingClaudeClearsDirectoryAndNewConversationUsesItsOwnDirectory() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        try fixture.writeTranscript("old-id", in: .b)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: original.session(in: pane), id: "old-id")

        let restored = try fixture.relaunch(original)
        let resumed = try restored.session(in: pane)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: resumed, id: "old-id")
        resumed.simulateTitleChange("claude 已上線")
        resumed.codingAgent = nil
        resumed.foregroundProcessID = nil
        resumed.isAtShellPrompt = true

        let afterExit = try fixture.relaunch(restored)
        let shell = try afterExit.session(in: pane)
        fixture.checkPlainShell(shell, startingIn: fixture.a)

        try fixture.writeTranscript("new-id", in: .a)
        _ = try await fixture.foregroundClaude(in: fixture.a, session: shell, id: "new-id")
        let newConversation = try fixture.relaunch(afterExit)
        try await fixture.checkResume(newConversation.session(in: pane), id: "new-id", startingIn: fixture.a,
                                      claudeDirectory: fixture.a, legacy: true, scenario: "同一窗格開新對話")
    }

    func testTranscriptMismatchClearsPreviouslyRecordedClaudeDirectory() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        try fixture.writeTranscript("same-id", in: .b)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: original.session(in: pane), id: "same-id")

        let restored = try fixture.relaunch(original)
        _ = try await fixture.foregroundClaude(in: fixture.c, session: restored.session(in: pane), id: "same-id")
        let mismatched = try fixture.relaunch(restored)
        try await fixture.checkResume(mismatched.session(in: pane), id: "same-id", startingIn: fixture.a,
                                      claudeDirectory: fixture.a, legacy: true, scenario: "同 ID 的紀錄檔與程序目錄對不上")
    }

    func testClaudeRestoresInShellDirectoryWhenTranscriptDoesNotConfirmMove() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let sub = fixture.a.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try fixture.writeTranscript("other-conversation", in: .c)
        for (directory, folder, scenario) in [
            (sub, PaneDirectoryRestoreFixture.ProjectFolder.a, "程序在 A 的子資料夾"),
            (fixture.home, .home, "程序在家目錄"),
            (fixture.b, .uppercaseB, "專案資料夾只有不同大小寫的名稱"),
            (fixture.c, .a, "C 的專案資料夾只有其他對話"),
        ] {
            let original = try fixture.start()
            let pane = try original.activePane()
            let id = UUID().uuidString
            try fixture.writeTranscript(id, in: folder)
            _ = try await fixture.foregroundClaude(in: directory, session: original.session(in: pane), id: id)

            let restored = try fixture.relaunch(original, autosave: false)
            try await fixture.checkResume(restored.session(in: pane), id: id, startingIn: fixture.a,
                                          claudeDirectory: fixture.a, legacy: true, scenario: scenario)
        }
    }

    func testParkedConversationRestoresInPaneAndMissingJobFallsBackToForeground() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        try fixture.writeTranscript("foreground", in: .a)
        try fixture.writeTranscript("parked", in: .a)
        let front = try await fixture.foregroundClaude(in: fixture.a, session: original.session(in: pane), id: "foreground")
        let registrations = try ClaudeHomeFixture(home: fixture.home)
        try registrations.register(pid: front.process.processIdentifier, sessionId: "foreground", status: nil, parkedJobId: "test-job")
        try registrations.register(pid: 4242, sessionId: "parked", status: nil, jobId: "test-job")

        let parked = try fixture.relaunch(original)
        try await fixture.checkResume(parked.session(in: pane), id: "parked", startingIn: fixture.a,
                                      claudeDirectory: fixture.a, legacy: true)

        try registrations.unregister(pid: 4242)
        let restoredClient = try parked.session(in: pane)
        restoredClient.codingAgent = .claude
        restoredClient.foregroundProcessID = front.process.processIdentifier
        let foreground = try fixture.relaunch(parked)
        try await fixture.checkResume(foreground.session(in: pane), id: "foreground", startingIn: fixture.a,
                                      claudeDirectory: fixture.a, legacy: true)
    }

    func testOnlyClaudeWithAnIDUsesStoredDirectory() throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        let sessionID = try XCTUnwrap(original.manager.sessionID(for: pane, in: original.workspaceID))
        original.manager.prepareForTermination()
        var document = original.manager.document
        for (agent, id) in [(CodingAgent.codex, "codex-id"), (.codex, nil), (.copilot, "copilot-id"), (.claude, nil)] {
            var json = ["agent": agent.rawValue, "directory": fixture.b.path]
            json["id"] = id
            let conversation = try JSONDecoder().decode(AgentConversation.self, from: JSONSerialization.data(withJSONObject: json))
            document.workspaces[0].sessions[sessionID]?.agentConversation = conversation
            let restored = try fixture.restore(document)
            let configuration = try restored.session(in: pane).configuration
            let expected = AgentConversation(agent: agent, id: id).resumeLaunch
            XCTAssertEqual(configuration.workingDirectory, fixture.a.path)
            XCTAssertEqual(configuration.command, expected.command)
            XCTAssertEqual(configuration.environment, expected.environment)
        }
    }

    func testUnavailableClaudeDirectoryFallsBackUsingSameSave() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        try fixture.writeTranscript("same-id", in: .b)
        let process = try await fixture.foregroundClaude(in: fixture.b, session: original.session(in: pane), id: "same-id")
        let available = try fixture.relaunch(original, autosave: false)
        process.stop()

        try await fixture.checkResume(available.session(in: pane), id: "same-id", startingIn: fixture.a,
                                      claudeDirectory: fixture.b, scenario: "同一份存檔，B 可進入")

        let fileManager = FileManager.default
        do {
            try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fixture.b.path)
            defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.b.path) }
            let inaccessible = try fixture.relaunch(autosave: false)
            try await fixture.checkResume(inaccessible.session(in: pane), id: "same-id", startingIn: fixture.a,
                                          claudeDirectory: fixture.a, scenario: "B 無進入權限")
        }

        try fileManager.removeItem(at: fixture.b)
        let missing = try fixture.relaunch(autosave: false)
        try await fixture.checkResume(missing.session(in: pane), id: "same-id", startingIn: fixture.a,
                                      claudeDirectory: fixture.a, scenario: "B 已刪除")
        try await fixture.checkResume(missing.session(in: pane), id: "same-id", startingIn: fixture.a,
                                      claudeDirectory: fixture.a, errExit: true, scenario: "B 已刪除且啟用 ERR_EXIT")
    }

    func testClaudeDirectoryAutosavesAfterRestoredSessionChangesTitle() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        let id = "same-id"
        try fixture.writeTranscript(id, in: .a)
        _ = try await fixture.foregroundClaude(in: fixture.a, session: original.session(in: pane), id: id)
        let restored = try fixture.relaunch(original)
        let sessionID = try XCTUnwrap(restored.manager.workspaces.first?.selectedTab?.paneSessions[pane])
        let resumeSave = await fixture.waitForSave(sessionID) { _ in true }
        XCTAssertNotNil(resumeSave, "先等重開時排程的存檔完成")
        XCTAssertEqual(resumeSave?.agentConversation?.id, id)

        try fixture.moveTranscript(id, from: .a, to: .b)
        let resumed = try restored.session(in: pane)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: resumed, id: id)
        resumed.simulateTitleChange("claude 在 B")
        _ = await fixture.waitForSave(sessionID) { $0.lastTitle == "claude 在 B" }

        let reopened = try fixture.relaunch(autosave: false)
        try await fixture.checkResume(reopened.session(in: pane), id: id, startingIn: fixture.a,
                                      claudeDirectory: fixture.b, scenario: "從排程存檔接回")
    }

    func testMissingPaneDirectoryRestoresInWorkspaceAndReturnsThere() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let workspaceDirectory = try XCTUnwrap(original.manager.workspace(original.workspaceID)?.workingDirectory)
        let workspaceURL = URL(fileURLWithPath: workspaceDirectory, isDirectory: true)
        let movedPane = try original.activePane()
        let fixedID = try XCTUnwrap(original.manager.split(movedPane, placement: .right, in: original.workspaceID))
        let tab = try XCTUnwrap(original.manager.workspace(original.workspaceID)?.selectedTab)
        let fixedPane = try XCTUnwrap(tab.paneSessions.first { $0.value == fixedID }?.key)
        let fixedSession = try original.session(in: fixedPane)
        fixedSession.simulateWorkingDirectoryChange(fixture.a.path)
        try fixture.writeTranscript("moved", in: .b)
        try fixture.writeTranscript("fixed", in: .a)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: original.session(in: movedPane), id: "moved")
        let fixedProcess = try await fixture.foregroundClaude(in: fixture.a, session: fixedSession, id: "fixed")

        original.manager.prepareForTermination()
        fixedProcess.stop()
        try FileManager.default.removeItem(at: fixture.a)
        let restored = try fixture.relaunch()

        try await fixture.checkResume(restored.session(in: movedPane), id: "moved", startingIn: workspaceURL,
                                      claudeDirectory: fixture.b, scenario: "A 已刪除，claude 曾換到 B")
        try await fixture.checkResume(restored.session(in: fixedPane), id: "fixed", startingIn: workspaceURL,
                                      claudeDirectory: fixture.w, legacy: true, scenario: "A 已刪除，claude 原本就在 A")
    }

    func testDifferentSpellingsOfSamePaneDirectoryStillResumeThere() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let aliasURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent(fixture.a.deletingLastPathComponent().lastPathComponent)
            .appendingPathComponent(fixture.a.lastPathComponent)
        let original = try fixture.start(reporting: aliasURL)
        let pane = try original.activePane()
        try fixture.writeTranscript("same-path", in: .a)
        _ = try await fixture.foregroundClaude(in: fixture.a, session: original.session(in: pane), id: "same-path")

        let restored = try fixture.relaunch(original)
        try await fixture.checkResume(restored.session(in: pane), id: "same-path", startingIn: aliasURL,
                                      claudeDirectory: fixture.a)
    }

    func testUnreportedShellDirectoryUsesRecordedStartupDirectoryOnExit() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start(workspaceDirectory: fixture.a, reportsDirectory: false)
        let pane = try original.activePane()
        let session = try original.session(in: pane)
        let startupDirectory = try XCTUnwrap(session.configuration.workingDirectory)
        XCTAssertNil(original.manager.workspaces.first?.sessions.values.first?.lastWorkingDirectory)
        try fixture.writeTranscript("same-id", in: .b)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: session, id: "same-id")

        let restored = try fixture.relaunch(original)
        try await fixture.checkResume(restored.session(in: pane), id: "same-id",
                                      startingIn: URL(fileURLWithPath: startupDirectory, isDirectory: true),
                                      claudeDirectory: fixture.b, scenario: "Shell 沒回報手動切到 B")
    }

    func testManualRestartsUseShellDirectoryWithPreviouslyMovedClaude() async throws {
        let fixture = try PaneDirectoryRestoreFixture()
        defer { fixture.remove() }
        let original = try fixture.start()
        let pane = try original.activePane()
        try fixture.writeTranscript("same-id", in: .b)
        _ = try await fixture.foregroundClaude(in: fixture.b, session: original.session(in: pane), id: "same-id")

        let restored = try fixture.relaunch(original, autosave: false)
        restored.manager.terminateSessions(in: restored.workspaceID)
        restored.manager.restartStoppedSessions(in: restored.workspaceID)
        fixture.checkPlainShell(try restored.session(in: pane), startingIn: fixture.a)

        let stopped = try fixture.load(autosave: false)
        stopped.manager.restartSession(in: pane, workspaceID: stopped.workspaceID)
        fixture.checkPlainShell(try stopped.session(in: pane), startingIn: fixture.a)
    }
}

@MainActor
private final class PaneDirectoryRestoreFixture {
    enum ProjectFolder: String {
        case a = "-a"
        case b = "-b----a-b"
        case c = "-c"
        case home = "-home"
        case uppercaseB = "-B----a-b"
    }

    @MainActor
    struct Run {
        let manager: WorkspaceManager
        let workspaceID: WorkspaceID

        func activePane() throws -> PaneID {
            try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.activePaneID)
        }

        func session(in pane: PaneID) throws -> FakeTerminalSession {
            let id = try XCTUnwrap(manager.sessionID(for: pane, in: workspaceID))
            return try XCTUnwrap(manager.liveSession(id) as? FakeTerminalSession)
        }
    }

    /// 由測試啟動的前景程序。收到路徑後換目錄，回報實際位置才讓測試取樣 PID。
    final class ForegroundProcess {
        let process = Process()
        let ready: URL
        private let input = Pipe()

        init(directory: URL, home: URL) throws {
            ready = home.appendingPathComponent("ready-\(UUID())")
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", #"""
                report_directory() {
                    pwd -P > "$1.tmp" && /bin/mv "$1.tmp" "$1"
                }
                report_directory "$1" || exit 1
                while IFS= read -r directory; do
                    cd "$directory" && report_directory "$1" || exit 1
                done
                """#, "splex-test", ready.path]
            process.currentDirectoryURL = directory
            process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func changeDirectory(to directory: URL) throws {
            try FileManager.default.removeItem(at: ready)
            try input.fileHandleForWriting.write(contentsOf: Data("\(directory.path)\n".utf8))
        }

        func stop() {
            guard process.isRunning else { return }
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
    }

    let a: URL
    let b: URL
    let c: URL
    let w: URL
    private let root: URL
    let home: URL
    private let bin: URL
    private let repository: WorkspaceRepository
    private var processes: [ForegroundProcess] = []

    init() throws {
        let parent = URL(fileURLWithPath: try Self.physicalPath("/private/tmp"), isDirectory: true)
        root = parent.appendingPathComponent("splex-restore-\(UUID())", isDirectory: true)
        a = root.appendingPathComponent("a", isDirectory: true)
        b = root.appendingPathComponent("b 專案.a_b", isDirectory: true)
        c = root.appendingPathComponent("c", isDirectory: true)
        w = root.appendingPathComponent("workspace", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        bin = root.appendingPathComponent("bin", isDirectory: true)
        repository = WorkspaceRepository(fileURL: root.appendingPathComponent("workspaces.json"))

        do {
            for directory in [a, b, c, w, home, bin, home.appendingPathComponent(".claude/sessions")] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let fakeClaude = bin.appendingPathComponent("claude")
            try #"""
                #!/bin/sh
                printf 'CLAUDE|%s|%s|%s\n' "$(pwd -P)" "$1" "$2"
                exit "$SPLEX_TEST_CLAUDE_EXIT"
                """#.write(to: fakeClaude, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

            for profile in [".zprofile", ".bash_profile"] {
                try #"export PATH="$SPLEX_TEST_BIN:/usr/bin:/bin""#
                    .write(to: home.appendingPathComponent(profile), atomically: true, encoding: .utf8)
            }
            try #"""
                if [ "$SPLEX_TEST_ERR_EXIT" = 1 ]; then set -e; fi
                if [ "$SPLEX_TEST_CHPWD" = 1 ]; then
                    chpwd() {
                        [[ "$PWD" == "$SPLEX_TEST_THIRD_DIRECTORY" ]] || builtin cd "$SPLEX_TEST_THIRD_DIRECTORY"
                    }
                fi
                """#.write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
            try #"""
                printf 'SHELL|%s|%s|%s\n' "$(pwd -P)" "${SPLEX_RESUME_CONVERSATION-unset}" "${SPLEX_RESUME_DIRECTORY-unset}"
                exit
                """#.write(to: home.appendingPathComponent("shell-input"), atomically: true, encoding: .utf8)
        } catch {
            remove()
            throw error
        }
    }

    func remove() {
        for process in processes { process.stop() }
        try? FileManager.default.removeItem(at: root)
    }

    func start(
        workspaceDirectory: URL? = nil, reporting reportedDirectory: URL? = nil, reportsDirectory: Bool = true
    ) throws -> Run {
        let manager = makeManager(document: WorkspaceDocument(), autosave: true)
        let id = try manager.createWorkspace(name: "測試", workingDirectory: (workspaceDirectory ?? w).path, linkToProject: false)
        let run = Run(manager: manager, workspaceID: id)
        if reportsDirectory {
            try run.session(in: run.activePane()).simulateWorkingDirectoryChange((reportedDirectory ?? a).path)
        }
        return run
    }

    func load(autosave: Bool = true) throws -> Run {
        guard case .loaded(let saved) = repository.load() else {
            throw FixtureError.saveNotLoaded
        }
        let manager = makeManager(document: saved, autosave: autosave)
        return Run(manager: manager, workspaceID: try XCTUnwrap(saved.workspaces.first?.id))
    }

    func relaunch(_ original: Run? = nil, autosave: Bool = true) throws -> Run {
        original?.manager.prepareForTermination()
        let loaded = try load(autosave: autosave)
        loaded.manager.restoreSessionsFromLastRun()
        return loaded
    }

    func restore(_ document: WorkspaceDocument) throws -> Run {
        try repository.save(document)
        return try relaunch(autosave: false)
    }

    private func makeManager(document: WorkspaceDocument, autosave: Bool) -> WorkspaceManager {
        WorkspaceManager(
            document: document,
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: autosave ? WorkspaceAutosaver(repository: repository) : nil,
            locateConversation: WorkspaceManager.foregroundAgentConversation(home: home))
    }

    func foregroundClaude(in directory: URL, session: FakeTerminalSession, id: String) async throws -> ForegroundProcess {
        let child = try ForegroundProcess(directory: directory, home: home)
        processes.append(child)
        try await waitForDirectory(of: child, at: directory)
        let pid = child.process.processIdentifier
        try #"{"pid":\#(pid),"sessionId":"\#(id)"}"#
            .write(to: home.appendingPathComponent(".claude/sessions/\(pid).json"), atomically: true, encoding: .utf8)
        session.codingAgent = .claude
        session.foregroundProcessID = pid
        return child
    }

    func changeDirectory(of child: ForegroundProcess, to directory: URL) async throws {
        try child.changeDirectory(to: directory)
        try await waitForDirectory(of: child, at: directory)
    }

    private func waitForDirectory(of child: ForegroundProcess, at directory: URL) async throws {
        let reported = await waitFor {
            try? String(contentsOf: child.ready, encoding: .utf8)
        }
        XCTAssertEqual(try XCTUnwrap(reported, "測試子程序未回報工作目錄"), "\(directory.path)\n")
    }

    func writeTranscript(_ id: String, in folder: ProjectFolder) throws {
        let file = transcript(id, in: folder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: file, atomically: true, encoding: .utf8)
    }

    func moveTranscript(_ id: String, from source: ProjectFolder, to destination: ProjectFolder) throws {
        let file = transcript(id, in: destination)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: transcript(id, in: source), to: file)
    }

    private func transcript(_ id: String, in folder: ProjectFolder) -> URL {
        home.appendingPathComponent(".claude/projects/-private-tmp-\(root.lastPathComponent)\(folder.rawValue)/\(id).jsonl")
    }

    func waitForSave(_ sessionID: SessionID, matching matches: (SessionMetadata) -> Bool) async -> SessionMetadata? {
        await waitFor {
            guard case .loaded(let saved) = repository.load(),
                  let session = saved.workspaces.first?.sessions[sessionID], matches(session)
            else { return nil }
            return session
        }
    }

    private func waitFor<Value>(_ ready: () -> Value?) async -> Value? {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        repeat {
            if let value = ready() { return value }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return nil }
        } while clock.now < deadline
        return nil
    }

    func checkPlainShell(
        _ session: FakeTerminalSession, startingIn paneDirectory: URL, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(session.configuration.workingDirectory, paneDirectory.path, file: file, line: line)
        XCTAssertNil(session.configuration.command, file: file, line: line)
        XCTAssertTrue(session.configuration.environment.isEmpty, file: file, line: line)
    }

    func checkResume(
        _ session: FakeTerminalSession, id: String, startingIn paneDirectory: URL, claudeDirectory: URL,
        shell: String = "/bin/zsh", exitCode: Int = 0, chpwd: Bool = false, errExit: Bool = false,
        legacy: Bool = false, scenario: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let configuration = session.configuration
        let label = "\(scenario) \(shell) exit=\(exitCode) chpwd=\(chpwd) ERR_EXIT=\(errExit)"
        XCTAssertEqual(configuration.environment["SPLEX_RESUME_CONVERSATION"], id, label, file: file, line: line)
        XCTAssertEqual(configuration.workingDirectory, paneDirectory.path, label, file: file, line: line)
        let command = try XCTUnwrap(configuration.command, label, file: file, line: line)
        if legacy {
            XCTAssertEqual(command,
                           #""${SHELL:-/bin/zsh}" -lic 'claude --resume "$SPLEX_RESUME_CONVERSATION"; unset SPLEX_RESUME_CONVERSATION; exec "${SHELL:-/bin/zsh}" -l'"#,
                           label, file: file, line: line)
            XCTAssertEqual(configuration.environment, ["SPLEX_RESUME_CONVERSATION": id], label, file: file, line: line)
        }

        let environment = configuration.environment.merging([
            "HOME": home.path, "ZDOTDIR": home.path, "PATH": "/usr/bin:/bin", "SHELL": shell, "TERM": "dumb",
            "SPLEX_TEST_BIN": bin.path, "SPLEX_TEST_CLAUDE_EXIT": String(exitCode),
            "SPLEX_TEST_CHPWD": chpwd ? "1" : "0", "SPLEX_TEST_ERR_EXIT": errExit ? "1" : "0",
            "SPLEX_TEST_THIRD_DIRECTORY": c.path,
        ]) { _, testValue in testValue }
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/bash"),
            ["--noprofile", "--norc", "-c", "exec -l \(command) < \"$1\"",
             "splex-test", home.appendingPathComponent("shell-input").path],
            environment: environment, currentDirectory: paneDirectory, timeout: .seconds(10))
        XCTAssertEqual(result.exitCode, 0, "\(label) \(result.standardError)", file: file, line: line)
        XCTAssertFalse(result.standardError.contains("cd:"), "\(label) \(result.standardError)", file: file, line: line)

        let output = result.standardOutput.split(separator: "\n")
        let invocations = output.filter { $0.hasPrefix("CLAUDE|") }
        XCTAssertEqual(invocations.count, 1, "\(label) \(output)", file: file, line: line)
        let invocation = try XCTUnwrap(invocations.first, label, file: file, line: line).split(separator: "|")
        XCTAssertEqual(Array(invocation.dropFirst(2)), ["--resume", Substring(id)], label, file: file, line: line)
        let shellOutput = output.filter { $0.hasPrefix("SHELL|") }.map(String.init)
        let shellDirectory = try Self.physicalPath(paneDirectory.path)
        XCTAssertEqual(shellOutput, ["SHELL|\(shellDirectory)|unset|unset"],
                       label, file: file, line: line)
        XCTAssertEqual(invocation.dropFirst().first.map(String.init), claudeDirectory.path,
                       "claude 工作目錄，\(label)", file: file, line: line)
    }

    private enum FixtureError: Error {
        case saveNotLoaded
    }

    private static func physicalPath(_ path: String) throws -> String {
        let resolved = try XCTUnwrap(realpath(path, nil), path)
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
