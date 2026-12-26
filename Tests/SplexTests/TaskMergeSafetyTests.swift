import XCTest
@testable import Splex

/// 合併期間（commit 訊息 sheet 開著時）agent 或別的 session 仍在動 git，合併、取消與清理都不能弄丟它們的內容。
/// 用真的 git repo 走 `TaskManager`，因為弄丟內容的是 git 指令本身的行為。
@MainActor
final class TaskMergeSafetyTests: XCTestCase {
    private var parent: URL!
    private var repository: URL!
    private var worktree: URL!
    private var saved = TaskDocument()
    private var workspaces: WorkspaceManager!
    private var manager: TaskManager!
    private var id: TaskID!

    override func setUp() async throws {
        parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexTaskMergeSafetyTests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        repository = parent.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try run("init", "-q", "-b", "main")
        try run("config", "user.name", "Test")
        try run("config", "user.email", "test@example.com")
        try run("config", "commit.gpgsign", "false")
        for name in ["a.txt", "b.txt", "[b].txt"] { try write(name, "base\n") }
        try run("add", "-A")
        try run("commit", "-qm", "first")

        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            locateConversation: { _ in nil })
        manager = makeManager(document: TaskDocument())
        id = try await manager.create(TaskManager.Draft(
            repositoryRoot: repository.path, baseBranch: "main", name: "Fix Login", prompt: "把登入修好"))
        worktree = URL(fileURLWithPath: try XCTUnwrap(manager.task(id)).worktreePath)
        // 任務改一個檔、新增一個檔、刪一個檔名當成 pathspec 會比對到 b.txt 的檔。
        try write("a.txt", "task\n", in: worktree)
        try write("new.txt", "task\n", in: worktree)
        try run("rm", "-q", ":(literal)[b].txt", in: worktree)
        manager.startReview(id)
    }

    override func tearDown() async throws {
        manager = nil
        workspaces = nil
        try? FileManager.default.removeItem(at: parent)
    }

    private func makeManager(document: TaskDocument) -> TaskManager {
        TaskManager(
            workspaces: workspaces, git: TaskGitCLI(), document: document,
            save: { [unowned self] in saved = $0 },
            directoryExists: { FileManager.default.fileExists(atPath: $0) }, now: { Date() }, flush: {})
    }

    // MARK: - 合併期間 agent 的 commit

    func testMergeWithoutLateChangesCleansUpCompletely() async throws {
        _ = try await manager.beginMerge(id)

        try await manager.finishMerge(id, message: "m")

        XCTAssertNil(manager.task(id))
        XCTAssertFalse(exists(worktree))
        XCTAssertEqual(try output("branch", "--list", "task/*"), "")
        XCTAssertEqual(try output("show", "main:new.txt"), "task\n")
    }

    func testCommitMadeByAgentDuringMergeIsKept() async throws {
        _ = try await manager.beginMerge(id)
        try commitInWorktree("late.txt")

        try await manager.finishMerge(id, message: "m")

        guard case .cleanupFailed(.removeWorktree, let message)? = manager.task(id)?.state else {
            return XCTFail("要停在移除 worktree 之前，現在是 \(String(describing: manager.task(id)?.state))")
        }
        XCTAssertTrue(message.contains("task/fix-login"), message)
        XCTAssertEqual(try output("show", "task/fix-login:late.txt"), "late\n")
        XCTAssertTrue(exists(worktree))
    }

    /// 說明過一次之後，使用者按重試代表確認不需要，這時才清理。
    func testRetryAfterLateCommitNoticeCleansUp() async throws {
        _ = try await manager.beginMerge(id)
        try commitInWorktree("late.txt")
        try await manager.finishMerge(id, message: "m")
        XCTAssertNotNil(manager.task(id), "前提：先停下來說明")

        await manager.retryCleanup(id)

        XCTAssertNil(manager.task(id))
        XCTAssertFalse(exists(worktree))
        XCTAssertEqual(try output("branch", "--list", "task/*"), "")
    }

    /// 沒有 branch 指著的 commit，移除 worktree 之後就找不回來。
    func testCommitOnDetachedHeadDuringMergeIsKept() async throws {
        _ = try await manager.beginMerge(id)
        try run("checkout", "-q", "--detach", in: worktree)
        try commitInWorktree("late.txt")

        try await manager.finishMerge(id, message: "m")

        guard case .cleanupFailed(.removeWorktree, _)? = manager.task(id)?.state else {
            return XCTFail("要停在移除 worktree 之前，現在是 \(String(describing: manager.task(id)?.state))")
        }
        XCTAssertEqual(try output("show", "HEAD:late.txt", in: worktree), "late\n")
    }

    /// 清理先因別的原因停下、App 重開過，這之間的 commit 一樣要保住（合併到哪個 commit 要存進紀錄）。
    func testLateCommitIsKeptAfterRelaunch() async throws {
        _ = try await manager.beginMerge(id)
        try run("worktree", "lock", worktree.path)  // 鎖住的 worktree 用一個 --force 移不掉
        try await manager.finishMerge(id, message: "m")
        guard case .cleanupFailed(.removeWorktree, _)? = manager.task(id)?.state else {
            return XCTFail("前提：清理停在移除 worktree")
        }
        try run("worktree", "unlock", worktree.path)
        try commitInWorktree("late.txt")

        let encoded = try JSONEncoder().encode(saved)
        manager = makeManager(document: try JSONDecoder().decode(TaskDocument.self, from: encoded))
        await manager.retryCleanup(id)

        XCTAssertNotNil(manager.task(id), "還沒收好的 commit 要先讓使用者知道")
        XCTAssertEqual(try output("branch", "--list", "--format=%(refname:short)", "task/*"), "task/fix-login\n")
        XCTAssertEqual(try output("show", "task/fix-login:late.txt"), "late\n")
    }

    // MARK: - 合併期間別的 session 暫存的修改

    func testCancelMergeKeepsChangesStagedByOthers() async throws {
        _ = try await manager.beginMerge(id)
        try stageOthersChanges()

        try await manager.cancelMerge(id)

        try assertOnlyOthersChangesRemain()
    }

    func testCommitFailureKeepsChangesStagedByOthers() async throws {
        let hook = repository.appendingPathComponent(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho rejected >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        _ = try await manager.beginMerge(id)
        try stageOthersChanges()

        await assertThrows { try await self.manager.finishMerge(self.id, message: "m") }

        try assertOnlyOthersChangesRemain()
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
    }

    /// 沒有別人的修改時，取消要完整回到合併前，也不留下 git 的 squash 訊息檔（會變成下一次 commit 的預設訊息）。
    func testCancelMergeRestoresEverythingTheSquashTouched() async throws {
        _ = try await manager.beginMerge(id)

        try await manager.cancelMerge(id)

        XCTAssertEqual(try output("status", "--porcelain"), "")
        XCTAssertEqual(try read("a.txt"), "base\n")
        XCTAssertEqual(try read("[b].txt"), "base\n")
        XCTAssertFalse(exists(repository.appendingPathComponent(".git/SQUASH_MSG")))
    }

    /// 別人在合併放進來的同一個檔案上又改了：分不出哪些是誰的，整個不動並回報。
    func testCancelMergeRefusesWhenOthersStagedOnTopOfSquash() async throws {
        _ = try await manager.beginMerge(id)
        try write("a.txt", "task\nothers\n")
        try run("add", "a.txt")
        let before = try output("status", "--porcelain")

        await assertThrows { try await self.manager.cancelMerge(self.id) }

        XCTAssertEqual(try read("a.txt"), "task\nothers\n")
        XCTAssertEqual(try output("status", "--porcelain"), before, "不能只還原一半")
    }

    func testCancelMergeRefusesWhenOthersEditedOnTopOfSquash() async throws {
        _ = try await manager.beginMerge(id)
        try write("new.txt", "task\nothers\n")
        let before = try output("status", "--porcelain")

        await assertThrows { try await self.manager.cancelMerge(self.id) }

        XCTAssertEqual(try read("new.txt"), "task\nothers\n")
        XCTAssertEqual(try output("status", "--porcelain"), before, "不能只還原一半")
    }

    /// 檢查通過之後、squash 之前別人暫存了修改：快轉的 squash 不會擋，會混在一起，所以要先停下來。
    func testBeginMergeRefusesWhenOthersStagedJustBefore() async throws {
        try stageOthersChanges()

        await assertThrows { _ = try await self.manager.beginMerge(self.id) }

        try assertOnlyOthersChangesRemain()
        XCTAssertFalse(manager.isBusy(id))
    }

    // MARK: - 輔助

    private func commitInWorktree(_ name: String) throws {
        try write(name, "late\n", in: worktree)
        try run("add", name, in: worktree)
        try run("commit", "-qm", "late commit by agent", in: worktree)
    }

    private func stageOthersChanges() throws {
        try write("b.txt", "others\n")
        try write("c.txt", "others\n")
        try run("add", "b.txt", "c.txt")
    }

    private func assertOnlyOthersChangesRemain(line: UInt = #line) throws {
        XCTAssertEqual(try output("status", "--porcelain"), "M  b.txt\nA  c.txt\n", line: line)
        XCTAssertEqual(try? read("b.txt"), "others\n", line: line)
        XCTAssertEqual(try? read("c.txt"), "others\n", line: line)
        XCTAssertEqual(try? read("a.txt"), "base\n", line: line)
    }

    private func assertThrows(line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("應拋錯", line: line)
        } catch {}
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: repository.appendingPathComponent(name), encoding: .utf8)
    }

    private func write(_ name: String, _ content: String, in directory: URL? = nil) throws {
        try content.write(to: (directory ?? repository).appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func run(_ arguments: String..., in directory: URL? = nil) throws {
        _ = try execute(arguments, in: directory ?? repository)
    }

    private func output(_ arguments: String..., in directory: URL? = nil) throws -> String {
        try execute(arguments, in: directory ?? repository)
    }

    private func execute(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "git", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " "))：\(text)"])
        }
        return text
    }
}
