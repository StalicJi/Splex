import AppKit
import XCTest
@testable import Splex

/// Agent Supervisor 快照：解碼 mod 的格式、略過寫到一半的檔案、依 pid 或目錄找到窗格的 session、Inspector 區塊的內容。
@MainActor
final class SupervisorSnapshotTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SplexSupervisor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    /// 跟 mod 寫出的格式一樣，另外多帶幾個 Splex 用不到的欄位（mod 之後新增欄位也要讀得到）。
    private func snapshotJSON(sessionId: String = "s1", pid: String = "4242", cwd: String = "/w", updatedAt: Double = 1_792_233_300_000,
                              ended: Bool = false, version: Int = 1) -> String {
        """
        {"version":\(version),"sessionId":"\(sessionId)","pid":\(pid),"cwd":"\(cwd)","updatedAt":\(updatedAt),"ended":\(ended),
         "main":{"isRunning":true,"activity":"委派"},
         "agents":[
           {"id":"a2","name":"做前端畫面","status":"BLOCKED","isInferred":false,"activity":"等 API schema","detail":null,
            "failureReason":null,"startedAt":1792233220000,"endedAt":null,"toolCount":1},
           {"id":"a1","name":"定義 API schema","status":"RUNNING","isInferred":false,"activity":"讀取 schema.json","detail":null,
            "failureReason":null,"startedAt":1792233220000,"endedAt":null,"toolCount":3}],
         "tasks":[
           {"id":"T0","title":"盤點 Inspector","status":"completed","owner":"Supervisor","blockedBy":[]},
           {"id":"T1","title":"定義 API schema","status":"in_progress","owner":"定義 API schema","blockedBy":[]},
           {"id":"T2","title":"做前端畫面","status":"pending","owner":"做前端畫面","blockedBy":["T1"]}],
         "progress":{"completed":1,"total":3,"percent":33},
         "waiting":[],
         "attention":[{"subject":"做前端畫面","dependsOn":"定義 API schema","reason":"等 T1","source":"dependency",
                       "certainty":"confirmed","taskId":"T2"}],
         "suggestions":["先完成「定義 API schema」，做前端畫面才能繼續"],
         "events":[{"at":1792233250000,"kind":"waiting","text":"做前端畫面 回報在等：等 API schema"}],
         "futureField":{"x":1}}
        """
    }

    private func write(_ text: String, name: String) throws {
        try text.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    // MARK: - 讀取

    func testReadsSnapshotsAndSkipsPartialOrUnknownVersion() throws {
        try write(snapshotJSON(), name: "s1.json")
        try write(String(snapshotJSON(sessionId: "s2").prefix(80)), name: "s2.json")  // mod 寫到一半
        try write(snapshotJSON(sessionId: "s3", version: 2), name: "s3.json")
        try write("not json", name: "notes.txt")

        let snapshots = SupervisorSnapshotStore(directory: directory).snapshots()
        XCTAssertEqual(snapshots.map(\.sessionId), ["s1"])
        let snapshot = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(snapshot.pid, 4242)
        XCTAssertEqual(snapshot.agents.map(\.status), ["BLOCKED", "RUNNING"])
        XCTAssertEqual(snapshot.progress, SupervisorSnapshot.Progress(completed: 1, total: 3, percent: 33))
        XCTAssertEqual(snapshot.attention.first?.dependsOn, "定義 API schema")
    }

    // MARK: - 比對窗格

    func testMatchPrefersPidThenFallsBackToDirectory() throws {
        let decode = { (json: String) in try JSONDecoder().decode(SupervisorSnapshot.self, from: Data(json.utf8)) }
        let byPid = try decode(snapshotJSON(sessionId: "pid", pid: "100", cwd: "/other", updatedAt: 1_000))
        let sameDirectory = try decode(snapshotJSON(sessionId: "dir", pid: "null", cwd: "/w", updatedAt: 2_000))
        let ended = try decode(snapshotJSON(sessionId: "ended", pid: "null", cwd: "/w", updatedAt: 3_000, ended: true))
        let all = [byPid, sameDirectory, ended]
        let now = Date(timeIntervalSince1970: 10)

        XCTAssertEqual(SupervisorSnapshotStore.match(all, pid: 100, directory: "/w", now: now)?.sessionId, "pid", "pid 對得上優先")
        XCTAssertEqual(SupervisorSnapshotStore.match(all, pid: 999, directory: "/w/", now: now)?.sessionId, "dir",
                       "pid 對不上時用目錄，略過已結束的")
        XCTAssertNil(SupervisorSnapshotStore.match(all, pid: nil, directory: "/elsewhere", now: now))
        let muchLater = Date(timeIntervalSince1970: 10 + SupervisorSnapshotStore.directoryMatchWindow)
        XCTAssertNil(SupervisorSnapshotStore.match(all, pid: nil, directory: "/w", now: muchLater), "太舊的不用目錄比對")
    }

    /// 窗格有 pid 時，別的 Claude Code 的快照（帶著自己的 pid）就算同目錄也不借用；只有 mod 取不到 pid 的快照才用目錄比對。
    func testPaneWithPidOnlyFallsBackToSnapshotsWithoutPid() throws {
        let other = try decodeSnapshot(sessionId: "other", pid: "200", updatedAt: 2_000)
        let now = Date(timeIntervalSince1970: 10)
        XCTAssertNil(SupervisorSnapshotStore.match([other], pid: 100, directory: "/w", now: now), "還沒寫出快照的窗格不借用別人的")

        let withoutPid = try decodeSnapshot(sessionId: "nopid", pid: "null", updatedAt: 1_000)
        XCTAssertEqual(SupervisorSnapshotStore.match([other, withoutPid], pid: 100, directory: "/w", now: now)?.sessionId, "nopid")
    }

    /// 窗格沒有 pid 時用目錄比對，但略過程式已經結束、沒寫到 ended 的快照（例如 Claude Code 被強制結束）。
    func testDirectoryFallbackSkipsSnapshotsOfExitedProcesses() throws {
        let exited = try decodeSnapshot(sessionId: "exited", pid: "300", updatedAt: 3_000)
        let running = try decodeSnapshot(sessionId: "running", pid: "200", updatedAt: 2_000)
        let assigned = SupervisorSnapshotStore.assign(
            [exited, running], to: [(key: "pane", pane: SupervisorPane(pid: nil, directory: "/w"))],
            now: Date(timeIntervalSince1970: 10), isProcessRunning: { $0 == 200 })
        XCTAssertEqual(assigned["pane"]?.sessionId, "running")
    }

    /// 同一份快照只給一個窗格：pid 對到的優先認領，其餘窗格用目錄比對時不能再拿。
    func testAssignGivesEachSnapshotToOnePane() throws {
        let first = try decodeSnapshot(sessionId: "first", pid: "100", updatedAt: 3_000)
        let withoutPid = try decodeSnapshot(sessionId: "nopid", pid: "null", updatedAt: 2_000)
        let panes: [(key: String, pane: SupervisorPane)] = [
            ("noPidPane", SupervisorPane(pid: nil, directory: "/w")),
            ("second", SupervisorPane(pid: 101, directory: "/w")),
            ("first", SupervisorPane(pid: 100, directory: "/w")),
            ("third", SupervisorPane(pid: 102, directory: "/w")),
        ]
        let assigned = SupervisorSnapshotStore.assign(
            [first, withoutPid], to: panes, now: Date(timeIntervalSince1970: 10), isProcessRunning: { _ in true })
        XCTAssertEqual(assigned["first"]?.sessionId, "first", "pid 對到的先認領，不會被排在前面的窗格搶走")
        XCTAssertEqual(assigned["noPidPane"]?.sessionId, "nopid")
        XCTAssertNil(assigned["second"], "沒有 pid 的快照已經給了別的窗格")
        XCTAssertNil(assigned["third"])
    }

    /// mod 直接覆寫快照，讀到寫一半的檔案時沿用上一輪讀到的內容；檔案刪掉時不沿用。
    func testSnapshotsKeepPreviousWhileFileIsBeingWritten() throws {
        let store = SupervisorSnapshotStore(directory: directory)
        try write(snapshotJSON(), name: "s1.json")
        let previous = store.snapshots()
        XCTAssertEqual(previous.map(\.sessionId), ["s1"])

        try write(String(snapshotJSON().prefix(80)), name: "s1.json")
        XCTAssertEqual(store.snapshots(keeping: previous), previous)
        XCTAssertEqual(store.snapshots(), [], "沒有上一輪的內容時略過")

        try FileManager.default.removeItem(at: directory.appendingPathComponent("s1.json"))
        XCTAssertEqual(store.snapshots(keeping: previous), [], "檔案不在了就不沿用")
    }

    private func decodeSnapshot(sessionId: String, pid: String, updatedAt: Double) throws -> SupervisorSnapshot {
        try JSONDecoder().decode(
            SupervisorSnapshot.self, from: Data(snapshotJSON(sessionId: sessionId, pid: pid, updatedAt: updatedAt).utf8))
    }

    // MARK: - Inspector 區塊

    func testSectionShowsAgentsTasksAttentionAndSuggestion() throws {
        let snapshot = try JSONDecoder().decode(SupervisorSnapshot.self, from: Data(snapshotJSON().utf8))
        let section = SupervisorSectionView()
        section.show(.snapshot(snapshot), now: Date(timeIntervalSince1970: 1_792_233_303))
        let texts = texts(in: section)
        for expected in ["SUPERVISOR", "RUN", "閒置 53 秒", "AGENTS", "BLOCK", "做前端畫面", "定義 API schema",
                         "1 / 3 · 33%", "DONE", "等 T1", "做前端畫面 被 定義 API schema 擋住",
                         "先完成「定義 API schema」，做前端畫面才能繼續", "做前端畫面 回報在等：等 API schema"] {
            XCTAssertTrue(texts.contains(expected), "缺少「\(expected)」")
        }
        XCTAssertFalse(texts.contains("TODO"), "等別的任務的 pending 顯示 BLOCK，不是 TODO")
    }

    func testSectionEmptyAndEndedStates() throws {
        let section = SupervisorSectionView()
        section.show(.notClaude, now: Date())
        XCTAssertTrue(texts(in: section).contains("這個窗格沒有執行 Claude Code。"))
        section.show(.noSnapshot, now: Date())
        XCTAssertTrue(texts(in: section).contains("還沒有子代理或任務。"))

        let ended = try JSONDecoder().decode(SupervisorSnapshot.self, from: Data(snapshotJSON(ended: true).utf8))
        section.show(.snapshot(ended), now: Date())
        let texts = texts(in: section)
        XCTAssertTrue(texts.contains("EXIT"))
        XCTAssertTrue(texts.contains { $0.hasPrefix("最後更新") })
        XCTAssertFalse(texts.contains("AGENTS"), "已結束的 session 只顯示標頭")
    }

    /// 標頭顯示多久沒有動作：取主對話、代理與事件中最新的時間；舊格式沒有活動時間時用快照更新時間。
    func testIdleTimeUsesLatestActivity() throws {
        let snapshot = try JSONDecoder().decode(SupervisorSnapshot.self, from: Data(snapshotJSON().utf8))
        XCTAssertEqual(snapshot.lastActionDate, Date(timeIntervalSince1970: 1_792_233_250), "範例只有事件帶時間")
        let withMain = snapshotJSON().replacingOccurrences(
            of: #""activity":"委派"}"#, with: #""activity":"委派","activityAt":1792233290000}"#)
        let active = try JSONDecoder().decode(SupervisorSnapshot.self, from: Data(withMain.utf8))
        XCTAssertEqual(active.lastActionDate, Date(timeIntervalSince1970: 1_792_233_290), "主對話的活動比事件新")
        XCTAssertEqual(SupervisorSectionView.idleText(since: active.lastActionDate, now: Date(timeIntervalSince1970: 1_792_233_291)), "剛剛有動作")
        XCTAssertEqual(SupervisorSectionView.idleText(since: active.lastActionDate, now: Date(timeIntervalSince1970: 1_792_233_320)), "閒置 30 秒")
    }

    // MARK: - 輔助

    private func texts(in root: NSView) -> [String] {
        root.subviews.flatMap { subview in
            ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + texts(in: subview)
        }
    }
}
