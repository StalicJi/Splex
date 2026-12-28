import AppKit
import Darwin
import XCTest
@testable import Splex

@MainActor
final class WorktreeSetupTests: XCTestCase {
    private let files = FileManager.default
    private let git = TaskGitCLI()
    private var parent: URL!
    private var repository: URL!
    private var shellHome: URL!

    override func setUp() async throws {
        _ = NSApplication.shared
        parent = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("SplexWorktreeSetupTests-\(UUID().uuidString)", isDirectory: true)
        repository = parent.appendingPathComponent("repo", isDirectory: true)
        shellHome = parent.appendingPathComponent("shell", isDirectory: true)
        try files.createDirectory(at: repository, withIntermediateDirectories: true)
        try files.createDirectory(at: shellHome, withIntermediateDirectories: true)
        try await runGit(["init", "-q", "-b", "main"])
        try write("Vendor/\n.env\nCache/\n", at: repository.appendingPathComponent(".gitignore"))
        try write("原始內容", at: repository.appendingPathComponent("tracked.txt"))
        try await runGit(["add", "."])
        try await runGit(["commit", "-qm", "測試用基底"])
    }

    override func tearDown() async throws {
        if let parent { try files.removeItem(at: parent) }
    }

    func testOldWorkspaceDocumentRoundTripsWithoutSetup() throws {
        let project = ProjectModel(id: ProjectID(), name: "Repo", rootDirectory: repository.path)
        let data = try JSONEncoder().encode(WorkspaceDocument(projects: [project]))
        let decoded = try JSONDecoder().decode(WorkspaceDocument.self, from: data)
        XCTAssertEqual(decoded.projects, [project])
        let oldJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        let newJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? NSDictionary)
        XCTAssertEqual(oldJSON, newJSON)
        XCTAssertNil(decoded.projects.first?.worktreeSetup)
    }

    func testMalformedSetupIsIgnoredAndMissingTimeoutDefaults() throws {
        let project = ProjectModel(id: ProjectID(), name: "Repo", rootDirectory: repository.path)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        json["worktreeSetup"] = ["links": 7, "copies": [], "timeout": 300]
        let malformed = try JSONDecoder().decode(ProjectModel.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(malformed, project)
        json["worktreeSetup"] = ["command": "exit 0"]
        let valid = try JSONDecoder().decode(ProjectModel.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(valid.worktreeSetup, WorktreeSetup(command: "exit 0"))
    }

    func testLinksAndCopiesExistBeforeFirstTerminalStarts() async throws {
        let kit = repository.appendingPathComponent("Vendor/Kit")
        let env = repository.appendingPathComponent(".env")
        try write("套件", at: kit.appendingPathComponent("library"))
        try write("EXAMPLE=fixture", at: env)
        try write("快取", at: repository.appendingPathComponent("Cache/nested/item"))
        let fixture = fixture(links: ["Vendor/Kit"], copies: [".env", "Cache"])
        let linkedKit = worktree.appendingPathComponent("Vendor/Kit")
        let copiedEnv = worktree.appendingPathComponent(".env")
        fixture.engine.makeView = {
            XCTAssertEqual(try? self.files.destinationOfSymbolicLink(atPath: linkedKit.path), kit.path)
            XCTAssertEqual(try? Data(contentsOf: copiedEnv), try? Data(contentsOf: env))
            XCTAssertEqual(try? String(contentsOf: self.worktree.appendingPathComponent("Cache/nested/item"),
                                       encoding: .utf8), "快取")
            return NSView()
        }

        _ = try await fixture.tasks.create(draft)
        XCTAssertEqual(fixture.engine.createdSessions.count, 1)
        try Data("EXAMPLE=edited".utf8).write(to: copiedEnv)
        XCTAssertEqual(try String(contentsOf: env, encoding: .utf8), "EXAMPLE=fixture")
    }

    func testDirectoryOnlyIgnoreAddsSharedRuleAndKeepsLinkOutOfIndex() async throws {
        try await configureNodeModules(ignore: "node_modules/\n")
        let exclude = repository.appendingPathComponent(".git/info/exclude")
        let existing = "# 使用者自訂規則，檔尾沒有換行"
        try write(existing, at: exclude)
        let fixture = fixture(links: ["node_modules"])

        do {
            _ = try await fixture.tasks.create(draft)
        } catch {
            return XCTFail("應能建立具有已忽略連結的任務（\(TaskManager.describe(error))）")
        }

        let status = try await git.runner.run(["status", "--porcelain"], in: worktree.path)
        XCTAssertFalse(status.text.contains("node_modules"))
        _ = try await git.runner.run(["add", "-A"], in: worktree.path, isReadOnly: false)
        let index = try await git.runner.run(["ls-files", "--stage", "--", "node_modules"], in: worktree.path)
        XCTAssertTrue(index.data.isEmpty)
        XCTAssertEqual(try String(contentsOf: exclude, encoding: .utf8), "\(existing)\n/node_modules\n")

        var next = draft
        next.name = "Setup Again"
        _ = try await fixture.tasks.create(next)
        XCTAssertEqual(try String(contentsOf: exclude, encoding: .utf8), "\(existing)\n/node_modules\n")
    }

    func testAlreadyIgnoredLinkLeavesSharedExcludeUnchanged() async throws {
        try await configureNodeModules(ignore: "node_modules\n")
        let exclude = repository.appendingPathComponent(".git/info/exclude")
        let original = try Data(contentsOf: exclude)
        let fixture = fixture(links: ["node_modules"])

        _ = try await fixture.tasks.create(draft)

        XCTAssertEqual(try Data(contentsOf: exclude), original)
        let status = try await git.runner.run(["status", "--porcelain"], in: worktree.path)
        XCTAssertFalse(status.text.contains("node_modules"))
    }

    func testUnignoredLinkSourceRollsBackWithoutWritingSharedExclude() async throws {
        try await configureNodeModules(ignore: "")
        let exclude = repository.appendingPathComponent(".git/info/exclude")
        let original = try Data(contentsOf: exclude)

        let reason = try await assertFailureAndRollback(fixture(links: ["node_modules"]))

        XCTAssertTrue(reason.contains("連結「node_modules」失敗"))
        XCTAssertTrue(reason.contains("主 repo"))
        XCTAssertTrue(reason.contains(".gitignore"))
        XCTAssertEqual(try Data(contentsOf: exclude), original)
    }

    func testCopyIgnoredOnlyInSourceRollsBackWithoutWritingSharedExclude() async throws {
        let ignore = repository.appendingPathComponent(".gitignore")
        try write("Vendor/\n", at: ignore)
        try await runGit(["add", ".gitignore"])
        try await runGit(["commit", "-qm", "基底分支無本機設定的忽略規則"])
        try write("Vendor/\n.env\n", at: ignore)
        try write("EXAMPLE=fixture", at: repository.appendingPathComponent(".env"))
        let exclude = repository.appendingPathComponent(".git/info/exclude")
        let original = try Data(contentsOf: exclude)

        let source = try await git.runner.run(["check-ignore", "-q", "--", ".env"], in: repository.path)
        XCTAssertEqual(source.exitCode, 0)
        let reason = try await assertFailureAndRollback(fixture(copies: [".env"]))

        XCTAssertTrue(reason.contains("複製「.env」失敗"))
        XCTAssertTrue(reason.contains("未被 Git 忽略"))
        XCTAssertEqual(try Data(contentsOf: exclude), original)
    }

    func testMissingCommonInfoDirectoryIsCreatedAndLinkRuleIsLiteral() async throws {
        let info = repository.appendingPathComponent(".git/info")
        try files.removeItem(at: info)
        let path = "cache[dev]*? "
        try write(#"/cache\[dev\]\*\?\ /"# + "\n", at: repository.appendingPathComponent(".gitignore"))
        try write("本機依賴", at: repository.appendingPathComponent(path + "/package"))

        _ = try await fixture(links: [path]).tasks.create(draft)

        let exclude = try String(contentsOf: info.appendingPathComponent("exclude"), encoding: .utf8)
        XCTAssertEqual(exclude, #"/cache\[dev\]\*\?\ "# + "\n")
        let status = try await git.runner.run(["status", "--porcelain"], in: worktree.path)
        XCTAssertTrue(status.data.isEmpty)
    }

    func testUnwritableSharedExcludeFailsLinkAndRollsBack() async throws {
        try await configureNodeModules(ignore: "node_modules/\n")
        let exclude = repository.appendingPathComponent(".git/info/exclude")
        try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: exclude.path)

        let reason = try await assertFailureAndRollback(fixture(links: ["node_modules"]))
        XCTAssertTrue(reason.contains("連結「node_modules」失敗"))
        XCTAssertTrue(reason.contains("info/exclude"))
    }

    func testIgnoreNegationOverridesSharedExcludeAndRollsBack() async throws {
        try await configureNodeModules(ignore: "node_modules/\n!/node_modules\n")
        try write("node_modules/\n", at: repository.appendingPathComponent(".gitignore"))

        let reason = try await assertFailureAndRollback(fixture(links: ["node_modules"]))
        XCTAssertTrue(reason.contains("連結「node_modules」失敗"))
        XCTAssertTrue(reason.contains("仍未被 Git 忽略"))
    }

    func testCommandReceivesProjectEnvironmentAndFinishesBeforeFirstTerminalStarts() async throws {
        try write("連結", at: repository.appendingPathComponent("Vendor/Kit"))
        try write("複製", at: repository.appendingPathComponent(".env"))
        let fixture = fixture(links: ["Vendor/Kit"], copies: [".env"], command: #"""
            test -L Vendor/Kit && test -f .env || exit 7
            printf '%s\n' "$SPLEX_SOURCE_ROOT" "$SPLEX_WORKTREE" "$PWD" "$SETUP_FIXTURE" > initialized
            """#)
        let initialized = worktree.appendingPathComponent("initialized")
        fixture.engine.makeView = {
            let text = try? String(contentsOf: initialized, encoding: .utf8)
            XCTAssertEqual(text, [self.repository.path, self.worktree.path, self.worktree.path, "專案值", ""]
                .joined(separator: "\n"))
            return NSView()
        }

        _ = try await fixture.tasks.create(draft, origin: TaskOrigin(
            workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "測試來源"))
        XCTAssertEqual(fixture.engine.createdSessions.count, 1)
    }

    func testCommandFailureShowsLastTwentyStderrLinesAndRollsBack() async throws {
        let fixture = fixture(command: #"""
            for line in {1..25}; do printf 'stderr-%02d\n' "$line" >&2; done
            printf '非錯誤輸出\n'
            exit 23
            """#)
        let reason = try await assertFailureAndRollback(fixture)
        XCTAssertTrue(reason.contains("初始化指令"))
        XCTAssertTrue(reason.contains("23"))
        XCTAssertFalse(reason.contains("stderr-05"))
        XCTAssertTrue(reason.contains("stderr-06"))
        XCTAssertTrue(reason.contains("stderr-25"))
        XCTAssertFalse(reason.contains("非錯誤輸出"))
    }

    func testControlResponseAndCLIKeepSetupStderrPrivate() async throws {
        let fixture = fixture(command: failingCommand(emit: [Self.fakeCredential, Self.stderrMarker]))
        let response = try await requestNewTask(using: fixture)
        guard case let .failure(code, message) = response else {
            return XCTFail("初始化指令失敗應拒絕建立任務")
        }
        let expected = "初始化指令失敗：結束碼 23。\n要看詳細輸出請改從 Splex 的新任務表單建立。"
        XCTAssertEqual(code, .internal)
        XCTAssertTrue(message == expected, "控制回應只包含摘要與表單提示")
        XCTAssertFalse(message.contains(Self.fakeCredential))
        XCTAssertFalse(message.contains(Self.stderrMarker))

        let printed = ControlCommandLine.render(response, json: false)
        XCTAssertEqual(printed.exitCode, 1)
        XCTAssertTrue(printed.stdout.isEmpty)
        XCTAssertTrue(printed.stderr == "splex: \(expected)\n")
        let json = ControlCommandLine.render(response, json: true)
        XCTAssertEqual(json.exitCode, 1)
        XCTAssertFalse(json.stdout.contains(Self.fakeCredential))
        XCTAssertFalse(json.stdout.contains(Self.stderrMarker))
        XCTAssertTrue(fixture.tasks.tasks.isEmpty)
        XCTAssertEqual(fixture.workspaces.workspaces.count, 1, "只留下發出控制請求的 Workspace")
    }

    func testNewTaskSheetShowsOnlyRedactedSetupStderr() throws {
        let fixture = fixture(command: failingCommand(emit: [Self.fakeCredential, Self.stderrMarker]))
        let owner = makeSheetOwner()
        defer { closeSheets(on: owner) }
        NewTaskSheet.present(tasks: fixture.tasks, workspaces: fixture.workspaces, directory: repository.path, window: owner)
        let sheet = try XCTUnwrap(owner.attachedSheet)
        let name = try XCTUnwrap(descendants(NSTextField.self, in: sheet.contentView).first { $0.placeholderString == "任務名稱" })
        name.stringValue = draft.name
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: name)
        let prompt = try XCTUnwrap(descendants(NSTextView.self, in: sheet.contentView).first { !$0.isFieldEditor })
        prompt.string = draft.prompt
        prompt.didChangeText()
        let create = try XCTUnwrap(descendants(NSButton.self, in: sheet.contentView).first { $0.title == "建立" })
        waitUntil("新任務表單可以送出") { create.isEnabled }
        create.performClick(nil)
        waitUntil("新任務表單顯示初始化失敗") {
            self.visibleLabels(in: sheet).contains { $0.hasPrefix("初始化指令失敗") }
        }

        let message = try XCTUnwrap(visibleLabels(in: sheet).first { $0.hasPrefix("初始化指令失敗") })
        XCTAssertTrue(message.contains("結束碼 23。"))
        XCTAssertTrue(message.contains(Self.stderrMarker))
        XCTAssertTrue(message.contains("[已遮蔽]"))
        XCTAssertFalse(message.contains(Self.fakeCredential))
        XCTAssertTrue(fixture.tasks.tasks.isEmpty)
    }

    func testSetupErrorDescriptionContainsOnlyTheSummary() async throws {
        let fixture = fixture(command: failingCommand(emit: [Self.fakeCredential, Self.stderrMarker]))
        do {
            _ = try await fixture.tasks.create(draft)
            XCTFail("初始化指令失敗應回傳錯誤")
        } catch {
            let setupError = try XCTUnwrap(error as? WorktreeSetupError)
            XCTAssertTrue(setupError.errorDescription == "初始化指令失敗：結束碼 23。")
            XCTAssertTrue(TaskManager.describe(error) == "初始化指令失敗：結束碼 23。")
        }
        try await assertRolledBack(fixture)
    }

    func testCommandFailureRedactsCredentialsAndPreservesOtherTextAndLines() async throws {
        let lines = [
            "開始初始化",
            "Authorization: Bearer fake-http-auth, retry",
            "Authorization: Basic ZmFrZTpmYWtl",
            "Authorization: fake-raw-header",
            "回應 bearer fake-standalone-bearer; 請重試",
            "ghp_FAKE_fixture gho_FAKE_fixture github_pat_FAKE_fixture",
            "glpat-FAKE-fixture sk-FAKE-fixture xoxb-FAKE-fixture xoxp-FAKE-fixture",
            #"password="fake password" passwd: 'fake escaped\' password' token = fake-token"#,
            #"{"secret": "fake secret", "API_KEY": "fake key"}"#,
            "-----BEGIN RSA PRIVATE KEY-----",
            "FAKE-KEY-CONTENT",
            "-----END RSA PRIVATE KEY-----",
            "初始化失敗，請檢查設定",
        ]
        let expected = [
            "初始化指令失敗：結束碼 23。",
            "開始初始化",
            "Authorization: Bearer [已遮蔽], retry",
            "Authorization: Basic [已遮蔽]",
            "Authorization: [已遮蔽]",
            "回應 bearer [已遮蔽]; 請重試",
            "[已遮蔽] [已遮蔽] [已遮蔽]",
            "[已遮蔽] [已遮蔽] [已遮蔽] [已遮蔽]",
            #"password="[已遮蔽]" passwd: '[已遮蔽]' token = [已遮蔽]"#,
            #"{"secret": "[已遮蔽]", "API_KEY": "[已遮蔽]"}"#,
            "",
            "",
            "[已遮蔽]",
            "初始化失敗，請檢查設定",
        ]

        let reason = try await assertFailureAndRollback(fixture(command: failingCommand(emit: lines)))

        XCTAssertTrue(reason == expected.joined(separator: "\n"), "應只遮蔽假憑證，保留其餘文字與行數")
        XCTAssertTrue(reason.contains("[已遮蔽]"))
        XCTAssertFalse(reason.localizedCaseInsensitiveContains("fake"), "錯誤不得回傳任何假憑證原值")
    }

    func testRedactsPrivateKeyBeforeSelectingLastTwentyStderrLines() async throws {
        let lines = ["-----BEGIN PRIVATE KEY-----"] + Array(repeating: "FAKE-KEY-ROW", count: 25)
            + ["-----END PRIVATE KEY-----", "保留這一行"]
        let reason = try await assertFailureAndRollback(fixture(command: failingCommand(emit: lines)))
        let expected = ["初始化指令失敗：結束碼 23。"] + Array(repeating: "", count: 18) + ["[已遮蔽]", "保留這一行"]

        XCTAssertTrue(reason == expected.joined(separator: "\n"), "截取尾段前應遮蔽整個私鑰區塊")
        XCTAssertFalse(reason.contains("FAKE-KEY"))
    }

    func testLargeOutputKeepsOnlyBoundedStderrAndReportsLastTwentyLines() async throws {
        let command = #"""
        /usr/bin/head -c 20971520 /dev/zero
        /usr/bin/head -c 3145728 /dev/zero >&2
        printf '\n' >&2
        for line in {1..30}; do printf 'stderr-%02d\n' "$line" >&2; done
        exit 23
        """#
        let result = try await runSetupProcess(command)
        XCTAssertEqual(result.exitCode, 23)
        XCTAssertTrue(result.standardOutput.isEmpty)
        XCTAssertEqual(result.standardError.utf8.count, 64 * 1024)

        let reason = try await assertFailureAndRollback(fixture(command: command))
        let expected = ["初始化指令失敗：結束碼 23。"] + (11...30).map { "stderr-\($0)" }
        XCTAssertEqual(reason, expected.joined(separator: "\n"))
    }

    func testTimeoutRollsBack() async throws {
        let fixture = fixture(command: "/bin/sleep 5; printf '結束'", timeout: 1)
        let start = ContinuousClock.now
        let reason = try await assertFailureAndRollback(fixture)
        XCTAssertTrue(reason.contains("初始化指令"))
        XCTAssertTrue(reason.contains("1 秒"))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(4))
    }

    func testRunningShellWithBackgroundProcessTimesOutAndRollsBack() async throws {
        let fixture = fixture(command: "\(startBackgroundCommand)\nwait", timeout: 2)
        let start = ContinuousClock.now
        let reason = try await assertFailureAndRollback(fixture)

        XCTAssertEqual(reason, "初始化指令失敗：逾時（2 秒）。")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(7))
        try await assertBackgroundProcessExited()
    }

    func testSuccessfulShellExitStopsBackgroundProcessHoldingPipes() async throws {
        let fixture = fixture(command: "\(startBackgroundCommand)\nexit 0", timeout: 6)
        let start = ContinuousClock.now

        do {
            let id = try await fixture.tasks.create(draft)
            XCTAssertNotNil(fixture.tasks.task(id))
            XCTAssertEqual(fixture.engine.createdSessions.count, 1)
        } catch {
            XCTFail("登入 shell 已成功結束，建立任務應成功（\(TaskManager.describe(error))）")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        try await assertBackgroundProcessExited()
    }

    func testDetachedProcessHoldingPipesDoesNotDelayShellCompletion() async throws {
        let pidFile = repository.appendingPathComponent("setup-detached-pid")
        defer {
            // 只清理由這個測試啟動、已另建 session 的程序。
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1, getsid(pid) == pid {
                _ = kill(pid, SIGKILL)
            }
        }
        let command = #"""
        /usr/bin/perl -MPOSIX -e '
            my $session = POSIX::setsid();
            die "setsid" unless defined($session) && $session == $$;
            open(my $file, ">", "setup-detached-pid") or die "pid";
            print $file "$$\n";
            close($file);
            sleep 8;
        ' &
        for attempt in {1..100}; do
            if [ -s setup-detached-pid ]; then exit 0; fi
            /bin/sleep 0.02
        done
        exit 9
        """#
        let start = ContinuousClock.now
        let result = try await runSetupProcess(command)

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let pid = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(getsid(pid), pid, "返回時，仍握著 pipe 的程序應在另一個 session")
    }

    func testTimeoutAboveLimitRollsBackBeforeRunningCommand() async throws {
        let fixture = fixture(command: "printf '已執行' > \"$SPLEX_SOURCE_ROOT/ran-setup\"", timeout: 1_801)
        let reason = try await assertFailureAndRollback(fixture)

        XCTAssertEqual(reason, "初始化指令失敗：逾時必須大於 0 且不超過 1800 秒。")
        XCTAssertFalse(files.fileExists(atPath: repository.appendingPathComponent("ran-setup").path))
    }

    func testMissingLinkSourceRollsBack() async throws {
        let fixture = fixture(links: ["Vendor/missing"])
        let reason = try await assertFailureAndRollback(fixture)
        XCTAssertTrue(reason.contains("連結"))
        XCTAssertTrue(reason.contains("Vendor/missing"))
        XCTAssertTrue(reason.contains("來源"))
    }

    func testExistingDestinationRollsBackWithoutRunningCommand() async throws {
        let fixture = fixture(copies: ["tracked.txt"], command: "exit 23")
        let reason = try await assertFailureAndRollback(fixture)
        XCTAssertTrue(reason.contains("複製"))
        XCTAssertTrue(reason.contains("tracked.txt"))
        XCTAssertTrue(reason.contains("已存在"))
        XCTAssertEqual(try String(contentsOf: repository.appendingPathComponent("tracked.txt"), encoding: .utf8), "原始內容")
    }

    func testCancellationAfterCommandStartsRollsBack() async throws {
        let fixture = fixture(command: #"""
            printf '開始' > started
            /bin/sleep 10; printf '結束'
            """#)
        let creation = Task { try await fixture.tasks.create(draft) }
        let started = worktree.appendingPathComponent("started")
        let deadline = ContinuousClock.now + .seconds(3)
        while !files.fileExists(atPath: started.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(files.fileExists(atPath: started.path))
        let cancelledAt = ContinuousClock.now
        creation.cancel()
        do {
            _ = try await creation.value
            XCTFail("取消後不能建立任務")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertLessThan(ContinuousClock.now - cancelledAt, .seconds(4))
        try await assertRolledBack(fixture)
    }

    func testCancellationStopsRunningShellAndBackgroundProcessHoldingPipes() async throws {
        let fixture = fixture(command: "\(startBackgroundCommand)\nwait")
        let creation = Task { try await fixture.tasks.create(draft) }
        defer { creation.cancel() }
        let pidFile = repository.appendingPathComponent("setup-background-pid")
        let deadline = ContinuousClock.now + .seconds(5)
        while !files.fileExists(atPath: pidFile.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(files.fileExists(atPath: pidFile.path))
        let cancelledAt = ContinuousClock.now
        creation.cancel()

        do {
            _ = try await creation.value
            XCTFail("取消後不能建立任務")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertLessThan(ContinuousClock.now - cancelledAt, .seconds(5))
        try await assertBackgroundProcessExited()
        try await assertRolledBack(fixture)
    }

    func testAbsoluteAndEscapingPathsRollBackEvenWithoutSheetValidation() async throws {
        let outside = parent.appendingPathComponent("outside")
        try write("界外資料", at: outside)
        for path in [outside.path, "../outside", "Vendor/../../outside"] {
            let fixture = fixture(copies: [path])
            let reason = try await assertFailureAndRollback(fixture)
            XCTAssertTrue(reason.contains("複製"))
            XCTAssertTrue(reason.contains("相對路徑"))
            XCTAssertFalse(files.fileExists(atPath: worktree.deletingLastPathComponent()
                .appendingPathComponent("outside").path))
        }
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "界外資料")
    }

    func testCopyRejectsInternalSymlinkParentBeforeWritingAndRollsBack() async throws {
        try await configureInternalSymlinkParent()
        let fixture = fixture(copies: ["tlink/x.secret"])
        let expected = "複製「tlink/x.secret」失敗：目標的上層「tlink」是符號連結，請改列實際路徑。"

        let reason = try await assertFailureAndRollback(fixture)
        XCTAssertEqual(reason, expected)

        // 直接執行同一份設定，才能在回滾刪除 worktree 之前檢查實際目錄。
        let probe = parent.appendingPathComponent("setup-probe", isDirectory: true)
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: probe.path, branch: "task/setup-probe", baseCommit: base)
        let project = try XCTUnwrap(fixture.workspaces.project(forRepository: repository.path))
        let setup = try XCTUnwrap(project.worktreeSetup)
        do {
            try await WorktreeSetupRunner.run(setup, project: project, repositoryRoot: repository.path, worktreePath: probe.path)
            XCTFail("複製前應拒絕 symlink 上層")
        } catch {
            XCTAssertEqual(TaskManager.describe(error), expected)
        }
        XCTAssertEqual(try files.contentsOfDirectory(atPath: probe.appendingPathComponent("tdir").path), ["keep"])
    }

    func testLinkRejectsInternalSymlinkParentAndRollsBack() async throws {
        try await configureInternalSymlinkParent()

        let reason = try await assertFailureAndRollback(fixture(links: ["tlink/x.secret"]))

        XCTAssertEqual(reason, "連結「tlink/x.secret」失敗：目標的上層「tlink」是符號連結，請改列實際路徑。")
    }

    func testCopyUsingRealDirectoryStillRequiresGitIgnore() async throws {
        try await configureInternalSymlinkParent()

        let reason = try await assertFailureAndRollback(fixture(copies: ["tdir/x.secret"]))

        XCTAssertEqual(reason, "複製「tdir/x.secret」失敗：複製內容在新 worktree 未被 Git 忽略。")
    }

    func testDestinationParentSymlinkCannotWriteOutsideWorktree() async throws {
        let outside = parent.appendingPathComponent("outside", isDirectory: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: false)
        let destination = outside.appendingPathComponent("item")
        let redirect = repository.appendingPathComponent("redirect")
        try files.createSymbolicLink(at: redirect, withDestinationURL: outside)
        try await runGit(["add", "redirect"])
        try await runGit(["commit", "-qm", "追蹤指向外部目錄的連結"])
        // 新 worktree 取得 commit 內的連結；主 repo 的同一路徑提供可複製的檔案。
        try files.removeItem(at: redirect)
        try write("原有資料", at: redirect.appendingPathComponent("item"))
        let fixture = fixture(copies: ["redirect/item"])

        let reason = try await assertFailureAndRollback(fixture)
        XCTAssertEqual(reason, "複製「redirect/item」失敗：目標的上層「redirect」是符號連結，請改列實際路徑。")
        XCTAssertFalse(files.fileExists(atPath: destination.path))
        XCTAssertEqual(try String(contentsOf: redirect.appendingPathComponent("item"), encoding: .utf8), "原有資料")
    }

    func testSourceSymlinkOutsideRepositoryCannotBeCopied() async throws {
        let outside = parent.appendingPathComponent("outside")
        try write("界外資料", at: outside)
        try files.createSymbolicLink(at: repository.appendingPathComponent(".env"), withDestinationURL: outside)
        let reason = try await assertFailureAndRollback(fixture(copies: [".env"]))
        XCTAssertTrue(reason.contains("來源必須位於 repository 內"))
    }

    func testSheetSelectsInvalidPathLineAndKeepsSettingsUnsaved() throws {
        let fixture = fixture(registeredProject: false)
        let owner = makeSheetOwner()
        defer { closeSheets(on: owner) }
        let sheet = try presentSheet(for: fixture, on: owner)
        let links = try editor("連結清單", in: sheet)
        let copies = try editor("複製清單", in: sheet)
        links.string = "Vendor/Kit\n../outside"
        try saveButton(in: sheet).performClick(nil)
        XCTAssertTrue(owner.attachedSheet === sheet)
        XCTAssertTrue(visibleLabels(in: sheet).contains { $0.contains("連結清單第 2 列") })
        XCTAssertEqual((links.string as NSString).substring(with: links.selectedRange()), "../outside")
        XCTAssertTrue(fixture.workspaces.projects.isEmpty)

        links.string = "Vendor/Kit"
        copies.string = "/outside"
        try saveButton(in: sheet).performClick(nil)
        XCTAssertTrue(owner.attachedSheet === sheet)
        XCTAssertTrue(visibleLabels(in: sheet).contains { $0.contains("複製清單第 1 列") })
        XCTAssertEqual((copies.string as NSString).substring(with: copies.selectedRange()), "/outside")
        XCTAssertTrue(fixture.workspaces.projects.isEmpty)
    }

    func testSheetSavesAndReloadsProjectSettings() throws {
        let fixture = fixture(registeredProject: false)
        let owner = makeSheetOwner()
        defer { closeSheets(on: owner) }
        let sheet = try presentSheet(for: fixture, on: owner)
        let setup = WorktreeSetup(links: ["Vendor/Kit", "Vendor/Resources"], copies: [".env"],
                                  command: "printf '%s\\n' setup > initialized", timeout: 420)
        try editor("連結清單", in: sheet).string = setup.links.joined(separator: "\n")
        try editor("複製清單", in: sheet).string = ".env"
        try editor("初始化指令", in: sheet).string = try XCTUnwrap(setup.command)
        let timeout = try timeout(in: sheet)
        XCTAssertEqual(timeout.stringValue, "300")
        timeout.stringValue = "1801"
        try saveButton(in: sheet).performClick(nil)
        XCTAssertTrue(owner.attachedSheet === sheet)
        XCTAssertTrue(visibleLabels(in: sheet).contains { $0.contains("1800 秒") })
        XCTAssertTrue(fixture.workspaces.projects.isEmpty)

        timeout.stringValue = "420"
        try saveButton(in: sheet).performClick(nil)
        XCTAssertNil(owner.attachedSheet)
        XCTAssertEqual(fixture.workspaces.project(forRepository: repository.path)?.worktreeSetup, setup)
        let persisted = try JSONDecoder().decode(
            WorkspaceDocument.self, from: JSONEncoder().encode(fixture.workspaces.document))
        XCTAssertEqual(persisted.projects.first?.worktreeSetup, setup)

        let reopened = try presentSheet(for: fixture, on: owner)
        XCTAssertEqual(try editor("連結清單", in: reopened).string, "Vendor/Kit\nVendor/Resources")
        XCTAssertEqual(try editor("複製清單", in: reopened).string, ".env")
        XCTAssertEqual(try editor("初始化指令", in: reopened).string, setup.command)
        XCTAssertEqual(try self.timeout(in: reopened).stringValue, "420")
    }

    func testRendersPopulatedSheetOffscreen() throws {
        let fixture = fixture(
            links: ["Vendor/GhosttyKit.xcframework", "Vendor/GhosttyResources"], copies: [".env"],
            command: "printf '%s\\n' \"$SPLEX_WORKTREE\" > initialized", timeout: 420)
        let sheet = WorktreeSetupSheet(repositoryRoot: repository.path, workspaces: fixture.workspaces, tasks: fixture.tasks)
        let view = try XCTUnwrap(sheet.panel.contentView)
        let backdrop = ScreenshotBackground(frame: view.bounds)
        sheet.panel.appearance = NSAppearance(named: .aqua)
        sheet.panel.contentView = backdrop
        view.frame = backdrop.bounds
        backdrop.addSubview(view)
        backdrop.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
        backdrop.cacheDisplay(in: backdrop.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(bitmap.pixelsWide, 520)
        if let path = ProcessInfo.processInfo.environment["SPLEX_WORKTREE_SETUP_SCREENSHOT"] {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    private func makeSheetOwner() -> NSWindow {
        let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                             styleMask: [.titled], backing: .buffered, defer: true)
        owner.orderFront(nil)
        return owner
    }

    private func closeSheets(on owner: NSWindow) {
        owner.attachedSheet.map(owner.endSheet)
        owner.orderOut(nil)
    }

    private func presentSheet(for fixture: Fixture, on owner: NSWindow) throws -> NSWindow {
        WorktreeSetupSheet.present(repositoryRoot: repository.path, on: owner, workspaces: fixture.workspaces,
                                   tasks: fixture.tasks)
        return try XCTUnwrap(owner.attachedSheet)
    }

    private func editor(_ name: String, in sheet: NSWindow) throws -> NSTextView {
        try XCTUnwrap(descendants(NSTextView.self, in: sheet.contentView).first { $0.accessibilityLabel() == name })
    }

    private func timeout(in sheet: NSWindow) throws -> NSTextField {
        try XCTUnwrap(descendants(NSTextField.self, in: sheet.contentView).first {
            $0.identifier?.rawValue == "worktreeSetupTimeout"
        })
    }

    private func saveButton(in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(NSButton.self, in: sheet.contentView).first { $0.title == "儲存" })
    }

    private func visibleLabels(in sheet: NSWindow) -> [String] {
        descendants(NSTextField.self, in: sheet.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<View: NSView>(_ type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { child in
            [(child as? View)].compactMap { $0 } + descendants(type, in: child)
        }
    }

    private var draft: TaskManager.Draft {
        TaskManager.Draft(repositoryRoot: repository.path, baseBranch: "main", name: "Setup", prompt: "測試初始化")
    }

    private var worktree: URL {
        URL(fileURLWithPath: TaskSlug.worktreePath(for: "setup", repositoryRoot: repository.path), isDirectory: true)
    }

    private var startBackgroundCommand: String {
        #"""
        /bin/sh -c 'trap "" TERM; printf "%s\n" "$$" > "$SPLEX_SOURCE_ROOT/setup-background-pid"; exec /bin/sleep 12' &
        while [ ! -s "$SPLEX_SOURCE_ROOT/setup-background-pid" ]; do /bin/sleep 0.02; done
        """#
    }

    private func runSetupProcess(_ command: String) async throws -> ProcessResult {
        try await WorktreeSetupProcess(
            shell: "/bin/zsh", command: command, environment: ["ZDOTDIR": shellHome.path, "PATH": "/usr/bin:/bin"],
            directory: repository.path, timeout: 15).run()
    }

    private func assertBackgroundProcessExited(file: StaticString = #filePath, line: UInt = #line) async throws {
        let pidFile = repository.appendingPathComponent("setup-background-pid")
        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let pid = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), file: file, line: line)
        guard pid > 0 else { return XCTFail("無效的測試程序 PID", file: file, line: line) }

        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            if kill(pid, 0) == -1, errno == ESRCH { return }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        XCTFail("背景測試程序仍存在", file: file, line: line)
    }

    private struct Fixture {
        let tasks: TaskManager
        let workspaces: WorkspaceManager
        let engine: FakeTerminalEngine
    }

    private static let fakeCredential = "ghp_FAKE0000000000000000000000000000000000"
    private static let stderrMarker = "SETUP_MARKER_LINE"

    private struct NoAuditLog: ControlAuditLog {
        func record(_ entry: ControlAuditEntry) {}
    }

    private func requestNewTask(using fixture: Fixture) async throws -> ControlResponse {
        let workspaces = fixture.workspaces
        let tasks = fixture.tasks
        let requester = try workspaces.createWorkspace(name: "測試主控", workingDirectory: repository.path, linkToProject: false)
        let tab = try XCTUnwrap(workspaces.workspace(requester)?.tabs.first)
        let session = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let registry = SessionTokenRegistry(
            isLive: { workspaces.liveSession($0) != nil }, randomBytes: { Array(repeating: 7, count: $0) })
        let fakeToken = try XCTUnwrap(registry.issue(for: session))
        let state = AgentStopState(agentPaneStatus: { _ in .none }, workspaceStatus: { _ in nil })
        let activity = ProcessActivityHolder()
        let handler = ControlCommandHandler(
            registry: registry, workspaces: workspaces, tasks: tasks,
            summaries: AgentSummaries(workspaces: workspaces, agentState: state, tabPaneStatus: { _ in .none }),
            taskWaits: AgentWaitCoordinator(poll: { _ in nil }, scheduleDeadline: { _, _ in }, activity: activity),
            tabWaits: AgentWaitCoordinator(poll: { _ in nil }, scheduleDeadline: { _, _ in }, activity: activity),
            launcher: TabAgentLauncher(workspaces: workspaces),
            closer: TabAgentCloser(workspaces: workspaces, agentState: state),
            discarder: TaskDiscarder(tasks: tasks, workspaces: workspaces, agentState: state),
            refreshAgents: { $0() }, log: NoAuditLog(), activity: activity)
        let arguments = TaskNewArguments(name: draft.name, prompt: draft.prompt, base: nil, repo: nil)
        return await handler.handle(ControlRequest(
            version: ControlProtocol.version, token: fakeToken, cwd: repository.path, command: .taskNew(arguments)))
    }

    private func fixture(
        links: [String] = [], copies: [String] = [], command: String? = nil,
        timeout: TimeInterval = 300, registeredProject: Bool = true
    ) -> Fixture {
        let project = ProjectModel(
            id: ProjectID(), name: "Repo", rootDirectory: repository.path,
            environment: ["SETUP_FIXTURE": "專案值", "SPLEX_SOURCE_ROOT": "錯誤的預設值",
                          "SPLEX_WORKTREE": "錯誤的預設值", "ZDOTDIR": shellHome.path],
            worktreeSetup: WorktreeSetup(links: links, copies: copies, command: command, timeout: timeout))
        let engine = FakeTerminalEngine()
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(projects: registeredProject ? [project] : []),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, locateConversation: { _ in nil })
        let tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(), save: { _ in })
        return Fixture(tasks: tasks, workspaces: workspaces, engine: engine)
    }

    private func assertFailureAndRollback(
        _ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> String {
        let reason: String
        do {
            _ = try await fixture.tasks.create(draft)
            XCTFail("初始化失敗時不能建立任務", file: file, line: line)
            reason = ""
        } catch {
            reason = (error as? WorktreeSetupError)?.formMessage ?? TaskManager.describe(error)
        }
        try await assertRolledBack(fixture, file: file, line: line)
        return reason
    }

    private func assertRolledBack(_ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) async throws {
        let branchExists = try await git.branchExists("task/setup", repository: repository.path)
        XCTAssertFalse(branchExists, file: file, line: line)
        XCTAssertFalse(files.fileExists(atPath: worktree.path), file: file, line: line)
        XCTAssertTrue(fixture.tasks.tasks.isEmpty, file: file, line: line)
        XCTAssertTrue(fixture.workspaces.workspaces.isEmpty, file: file, line: line)
        XCTAssertTrue(fixture.engine.createdSessions.isEmpty, file: file, line: line)
    }

    private func write(_ text: String, at url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func configureNodeModules(ignore: String) async throws {
        try await runGit(["config", "core.excludesFile", "/dev/null"])
        try write(ignore, at: repository.appendingPathComponent(".gitignore"))
        try write("本機套件", at: repository.appendingPathComponent("node_modules/package"))
        try await runGit(["add", ".gitignore"])
        try await runGit(["commit", "-qm", "設定測試用忽略規則"])
    }

    private func configureInternalSymlinkParent() async throws {
        try await runGit(["config", "core.excludesFile", "/dev/null"])
        try await runGit(["config", "core.symlinks", "true"])
        try write("基底內容", at: repository.appendingPathComponent("tdir/keep"))
        try files.createSymbolicLink(atPath: repository.appendingPathComponent("tlink").path, withDestinationPath: "tdir")
        try await runGit(["add", "tdir/keep", "tlink"])
        try await runGit(["commit", "-qm", "追蹤實際目錄與相對連結"])
        try write("Vendor/\n.env\nCache/\nx.secret\n", at: repository.appendingPathComponent(".gitignore"))
        try write("本機測試資料", at: repository.appendingPathComponent("tdir/x.secret"))
    }

    private func failingCommand(emit lines: [String]) -> String {
        let arguments = lines.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "printf '%s\\n' \(arguments.joined(separator: " ")) >&2\nexit 23"
    }

    private func runGit(_ arguments: [String]) async throws {
        _ = try await git.runner.run(
            ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments, in: repository.path, isReadOnly: false,
            environment: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"])
    }

    private final class ScreenshotBackground: NSView {
        override var isOpaque: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(rect: dirtyRect).fill()
        }
    }
}

extension WorktreeSetupTests {
    func testMasksCompoundEnvironmentNamesURLPasswordsAndFlags() {
        let example = """
        GITHUB_TOKEN=fake-one DB_PASSWORD='fake-two' AWS_SECRET_ACCESS_KEY=fake-three
        https://user:fake-four@example.invalid/path --password fake-five
        GITHUB_TOKEN_COUNT=5 --password-length 8 https://example.invalid:443/path
        """
        XCTAssertEqual(WorktreeSetupCredentialRedaction.redact(example), """
        GITHUB_TOKEN=[已遮蔽] DB_PASSWORD='[已遮蔽]' AWS_SECRET_ACCESS_KEY=[已遮蔽]
        https://user:[已遮蔽]@example.invalid/path --password [已遮蔽]
        GITHUB_TOKEN_COUNT=5 --password-length 8 https://example.invalid:443/path
        """)
    }
}

extension WorktreeSetupTests {
    func testMasksURLPasswordWithEmptyUsername() {
        XCTAssertEqual(WorktreeSetupCredentialRedaction.redact("redis://:fake-cache@example.invalid:6379/0"),
                       "redis://:[已遮蔽]@example.invalid:6379/0")
    }

    func testMasksTruncatedPrivateKeyThroughItsEndMarker() {
        let fakeTail = "fake-key-fragment\nMORE-FAKE-DATA\n-----END OPENSSH PRIVATE KEY-----\n模擬檢查失敗"
        XCTAssertEqual(WorktreeSetupCredentialRedaction.redact(fakeTail), "\n\n[已遮蔽]\n模擬檢查失敗")
        let ordinary = "模擬檢查輸出\n-----END PUBLIC KEY-----\n留下這一行"
        XCTAssertEqual(WorktreeSetupCredentialRedaction.redact(ordinary), ordinary)
    }
}
