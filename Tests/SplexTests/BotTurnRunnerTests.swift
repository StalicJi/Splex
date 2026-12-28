import Darwin
import os
import XCTest
@testable import Splex

final class BotTurnRunnerTests: XCTestCase {
    func testSimulatedCLIArgumentsStdinAndExactEnvironment() async throws {
        let fixture = try BotCLIFixture()
        for (agent, permission) in [(TaskAgent.claude, BotPermission.readOnly), (.codex, .readOnly),
                                    (.codex, .workspaceWrite)] {
            let events = agent == .claude ? BotEvents.claude : BotEvents.codex
            try fixture.install(agent, body: """
            use JSON::PP;
            use Encode qw(decode_utf8);
            use Cwd;
            open(my $out, '>', "$ENV{HOME}/record") or die $!;
            my $stdin = do { local $/; <STDIN> };
            my $schema;
            for my $i (0..$#ARGV) {
                next unless $ARGV[$i] eq '--output-schema';
                open(my $schema_file, '<', $ARGV[$i + 1]) or die $!;
                $schema = do { local $/; <$schema_file> };
            }
            print $out encode_json({args => \\@ARGV, environment => \\%ENV,
                                    stdin => decode_utf8($stdin), directory => getcwd(), schema => $schema});
            """ + "\n" + BotCLIFixture.emit(events))
            let request = fixture.request(agent, permission: permission)
            let result = await fixture.runner().run(request, onTimeout: {})
            guard case .completed = result else { return XCTFail("\(result)") }
            let record = try JSONDecoder().decode(Record.self, from: fixture.read("record"))
            let temp = try XCTUnwrap(record.environment["TMPDIR"])
            XCTAssertEqual(record.environment, [
                "HOME": fixture.root.path, "USER": "fixture-user", "TMPDIR": temp,
                "PATH": "\(fixture.root.path):\(fixture.root.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            ])
            XCTAssertEqual(record.stdin, request.prompt)
            let actual = try URL(fileURLWithPath: record.directory).resourceValues(forKeys: [.fileResourceIdentifierKey])
            let expected = try fixture.root.resourceValues(forKeys: [.fileResourceIdentifierKey])
            XCTAssertEqual(try XCTUnwrap(actual.fileResourceIdentifier as? NSObject), expected.fileResourceIdentifier as? NSObject)
            if agent == .claude {
                XCTAssertEqual(record.args, ["-p", "--output-format", "stream-json", "--verbose", "--restricted",
                                             "--tools", "Read,Glob,Grep", "--strict-mcp-config", "--disallowedTools",
                                             "mcp__*", "--no-session-persistence", "--json-schema", request.schema.json])
            } else {
                var expected = ["exec", "--json", "--ephemeral", "--ignore-user-config", "--ignore-rules",
                                "--no-subagents", "--web-search", "disabled"]
                if permission == .readOnly {
                    expected += ["-s", "read-only", "--skip-git-repo-check"]
                } else {
                    expected += ["-s", "workspace-write", "-c", "sandbox_workspace_write.exclude_slash_tmp=true"]
                }
                expected += ["-c", #"approval_policy="never""#, "-c", "mcp_servers={}", "--output-schema",
                             temp + "/schema.json", "-C", fixture.root.path]
                for feature in ["apps", "hooks", "plugins", "browser_use", "browser_use_external", "in_app_browser",
                                "computer_use", "image_generation", "multi_agent", "multi_agent_v2", "memories"] {
                    expected += ["--disable", feature]
                }
                XCTAssertEqual(record.args, expected + ["-"])
                XCTAssertEqual(record.schema, request.schema.json)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: temp))
        }
        let result = await fixture.runner().run(fixture.request(.claude, permission: .workspaceWrite), onTimeout: {})
        guard case .failed(let reason) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(reason.contains("Codex"))
    }

    func testSimulatedCLIPathIgnoresRelativeAndBlankEntries() async throws {
        let fixture = try BotCLIFixture()
        let project = fixture.root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let decoy = project.appendingPathComponent("codex")
        try fixture.directory.executable(decoy, """
        #!/bin/sh
        touch decoy-ran
        exit 1
        """)
        try fixture.install(.codex, body: BotCLIFixture.emit(BotEvents.codex))
        var environment = fixture.environment
        environment.inheritedPath = ".:: :relative:\(fixture.root.path):"
        let paths = try XCTUnwrap(environment.variables()["PATH"]).components(separatedBy: ":")
        XCTAssertEqual(paths.first, fixture.root.path)
        XCTAssertTrue(paths.allSatisfy { $0.hasPrefix("/") })

        let runner = BotTurnRunner(environment: environment, temporaryRoot: fixture.root)
        let request = BotTurnRequest(agent: .codex, directory: project, prompt: "模擬")
        let result = await runner.run(request, onTimeout: {})
        guard case .completed = result else { return XCTFail("預期使用絕對路徑的模擬 CLI") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("decoy-ran").path))
    }

    func testSimulatedCLIRejectsToolsAndMissingClaudeInit() async throws {
        let fixture = try BotCLIFixture()
        let bash = #"{"type":"system","subtype":"init","tools":["Read","Bash"]}"#
        let mcp = #"{"type":"item.started","item":{"type":"mcp_tool_call"}}"#
        let search = #"{"type":"item.completed","item":{"type":"web_search"}}"#
        for (agent, events, forbidden) in [(TaskAgent.claude, [bash], "Bash"), (.claude, [BotEvents.claudeResult], nil),
                                           (.codex, [mcp], "mcp_tool_call"), (.codex, [search], "web_search")] {
            let tail = forbidden == nil ? "" : "sleep 25;"
            try fixture.install(agent, body: BotCLIFixture.emit(events) + "\n" + tail)
            let start = ContinuousClock.now
            let result = await fixture.runner().run(fixture.request(agent), onTimeout: {})
            guard case .failed(let reason) = result else { return XCTFail("\(result)") }
            XCTAssertTrue(reason.contains(forbidden ?? "system/init"), reason)
            XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        }
        try fixture.install(.codex, body: BotCLIFixture.emit(
            [#"{"type":"item.started","item":{"type":"tool_call"}}"#,
             #"{"type":"item.completed","item":{"type":"file_change"}}"#,
             #"{"type":"item.updated","item":{"type":"future_kind"}}"#] + BotEvents.codex))
        let accepted = await fixture.runner().run(fixture.request(.codex), onTimeout: {})
        guard case .completed = accepted else { return XCTFail("\(accepted)") }
    }

    func testSimulatedSuccessfulEventWaitsForProcessAndNonzeroExitWins() async throws {
        let fixture = try BotCLIFixture()
        try fixture.install(.codex, body: BotCLIFixture.emit(BotEvents.codex) + """
        \nselect(undef, undef, undef, 0.2);
        print STDERR "CLI 結束失敗";
        exit 7;
        """)
        let result = await fixture.runner().run(fixture.request(.codex), onTimeout: {})
        guard case .failed(let reason) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(reason.contains("CLI 結束失敗"), reason)
    }

    func testSimulatedCLIStopTimeoutAndPrimaryExitCleanUpGroup() async throws {
        for mode in ["stop", "timeout", "exit", "force"] {
            let fixture = try BotCLIFixture()
            try fixture.install(.codex, body: BotCLIFixture.stubborn + """
            \nprint $record "$$ $child $ENV{TMPDIR}";
            close $record;
            """ + (mode == "exit"
                   ? "\n" + BotCLIFixture.emit(BotEvents.codex)
                   : "\nsleep 25;"))
            let runner = fixture.runner()
            let request = fixture.request(.codex, timeout: mode == "timeout" ? .milliseconds(400) : .seconds(10))
            let timedOut = mode == "timeout" ? expectation(description: "逾時先於收尾") : nil
            let run = Task { await runner.run(request, onTimeout: { timedOut?.fulfill() }) }
            defer { runner.stop(force: true) }
            let record = try await fixture.processRecord()
            let started = ContinuousClock.now
            switch mode {
            case "stop": runner.stop(force: false)
            case "force": runner.stop(force: true)
            case "timeout":
                await fulfillment(of: [try XCTUnwrap(timedOut)], timeout: 3)
                XCTAssertTrue(ProcessGroupSignals.system.hasLiveMembers(record.leader))
            default: break
            }
            let result = await run.value
            switch mode {
            case "stop", "force": XCTAssertEqual(result, .stopped)
            case "timeout":
                guard case .failed(let reason) = result else { return XCTFail("\(result)") }
                XCTAssertTrue(reason.contains("逾時"), reason)
            default:
                guard case .completed = result else { return XCTFail("\(result)") }
            }
            XCTAssertLessThan(started.duration(to: .now), .seconds(6), mode)
            let cleaned = await botEventually {
                !ProcessGroupSignals.system.hasLiveMembers(record.leader) && kill(record.child, 0) == -1
            }
            XCTAssertTrue(cleaned, mode)
            XCTAssertFalse(FileManager.default.fileExists(atPath: record.temporaryDirectory))
        }
    }

    func testSimulatedCodexReconnectContinuesUntilSuccessfulResult() async throws {
        let fixture = try BotCLIFixture()
        let reconnect = #"{"type":"error","message":"Reconnecting... 1/5"}"#
        try fixture.install(.codex, body: BotCLIFixture.emit([reconnect]) +
                            "\nselect(undef, undef, undef, 0.1);\n" + BotCLIFixture.emit(BotEvents.codex))
        let result = await fixture.runner().run(fixture.request(.codex), onTimeout: {})
        guard case .completed(let payload) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(try JSONDecoder().decode(BotReply.self, from: payload).reply, "答案")
    }

    func testSimulatedForceStopReturnsWhileGroupIsStillEnding() async throws {
        let fixture = try BotCLIFixture()
        try fixture.install(.codex, body: BotCLIFixture.stubborn + """
        \nprint $record "$$ $child $ENV{TMPDIR}";
        close $record;
        sleep 25;
        """)
        let deliver = OSAllocatedUnfairLock(initialState: false)
        let signals = ProcessGroupSignals(send: { id, signal in
            if deliver.withLock({ $0 }) { ProcessGroupSignals.system.send(id, signal) }
        }, hasLiveMembers: ProcessGroupSignals.system.hasLiveMembers)
        let runner = BotTurnRunner(environment: fixture.environment, temporaryRoot: fixture.root, group: signals)
        let request = fixture.request(.codex, timeout: .seconds(10))
        let work = Task { await runner.run(request, onTimeout: {}) }
        defer {
            deliver.withLock { $0 = true }
            runner.stop(force: true)
        }
        let record = try await fixture.processRecord()
        // 延後 SIGKILL 模擬核心仍在等待 I/O。保底會放行，讓舊版也能結束測試。
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(3)) {
            deliver.withLock { $0 = true }
        }
        let start = ContinuousClock.now
        runner.stop(force: true)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(2_500))
        XCTAssertTrue(ProcessGroupSignals.system.hasLiveMembers(record.leader))
        deliver.withLock { $0 = true }
        let result = await work.value
        XCTAssertEqual(result, .stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.temporaryDirectory))
    }

    func testSimulatedCLIOutputLimitEndsTheProcessAndKeepsDiagnostic() async throws {
        let fixture = try BotCLIFixture()
        for output in [
            #"print STDERR "CLI 單行\n"; print ("a" x (16 * 1024 * 1024 + 1));"#,
            #"print STDERR "CLI 總量\n"; for (1..65) { print STDERR ("a" x (1024 * 1024)), "\n"; }"#,
        ] {
            try fixture.install(.codex, body: output + "\nsleep 25;")
            let started = ContinuousClock.now
            let result = await fixture.runner().run(fixture.request(.codex), onTimeout: {})
            guard case .failed(let reason) = result else { return XCTFail("\(result)") }
            XCTAssertTrue(reason.contains("超過上限"), reason)
            XCTAssertTrue(reason.contains(output.contains("單行") ? "CLI 單行" : "CLI 總量"), reason)
            XCTAssertLessThan(started.duration(to: .now), .seconds(2))
        }
    }

    func testSimulatedStoppingOneRunnerLetsTheOtherComplete() async throws {
        let first = try BotCLIFixture()
        let second = try BotCLIFixture()
        try first.install(.codex, body: BotCLIFixture.stubborn + """
        \nprint $record "$$ $child $ENV{TMPDIR}";
        close $record;
        sleep 25;
        """)
        try second.install(.codex, body: """
        open(my $record, '>', "$ENV{HOME}/started") or die $!;
        close $record;
        for (1..500) {
            last if -f "$ENV{HOME}/release";
            select(undef, undef, undef, 0.01);
        }
        """ + "\n" + BotCLIFixture.emit(BotEvents.codex))
        let one = first.runner()
        let two = second.runner()
        let firstRequest = first.request(.codex)
        let secondRequest = second.request(.codex)
        let stopping = Task { await one.run(firstRequest, onTimeout: {}) }
        let completing = Task { await two.run(secondRequest, onTimeout: {}) }
        defer {
            one.stop(force: true)
            two.stop(force: true)
        }
        let record = try await first.processRecord()
        let otherStarted = await botEventually { (try? second.read("started")) != nil }
        XCTAssertTrue(otherStarted)
        one.stop(force: true)
        let stopped = await stopping.value
        XCTAssertEqual(stopped, .stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.temporaryDirectory))
        try Data().write(to: second.root.appendingPathComponent("release"))
        let reply = await completing.value
        guard case .completed = reply else { return XCTFail("\(reply)") }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: second.root.path)
            .contains { $0.hasPrefix("SplexBotTurn-") })
    }

    func testSimulatedOverlappingRunsEachKeepTheirOwnLifeline() async throws {
        let first = try launchLifelineProbe()
        defer { first.cleanUp() }
        let second = try launchLifelineProbe()
        defer { second.cleanUp() }
        let one = try await first.fixture.processRecord()
        let two = try await second.fixture.processRecord()
        XCTAssertEqual(one.leader, first.pid)
        XCTAssertEqual(two.leader, second.pid)

        first.io.lifeline.closeWriter()
        let gone = await first.groupIsGone(record: one)
        XCTAssertTrue(gone)
        XCTAssertTrue(ProcessGroupSignals.system.hasLiveMembers(two.leader))
        second.io.lifeline.closeWriter()
        let secondGone = await second.groupIsGone(record: two)
        XCTAssertTrue(secondGone)
    }

    func testSimulatedLifelineHolderDeathClearsBothGroupsIncludingAfterTerm() async throws {
        for duringGrace in [false, true] {
            let first = try launchLifelineProbe()
            defer { first.cleanUp() }
            let second = try launchLifelineProbe()
            defer { second.cleanUp() }
            let one = try await first.fixture.processRecord()
            let two = try await second.fixture.processRecord()

            // 假持有者只保留正式 spawn 使用的兩條生命線寫端，模擬 App 意外退出。
            let holder = try spawnLifelineHolder([first.io.lifeline.writer, second.io.lifeline.writer])
            first.io.lifeline.closeWriter()
            second.io.lifeline.closeWriter()
            if duringGrace {
                ProcessGroupSignals.system.send(one.leader, SIGTERM)
                ProcessGroupSignals.system.send(two.leader, SIGTERM)
                try? await Task.sleep(for: .milliseconds(150))
                XCTAssertTrue(ProcessGroupSignals.system.hasLiveMembers(one.leader))
                XCTAssertTrue(ProcessGroupSignals.system.hasLiveMembers(two.leader))
            }
            XCTAssertEqual(kill(holder, SIGKILL), 0)
            XCTAssertEqual(BotTurnProcess.reap(holder), 128 + SIGKILL)
            let clearedFirst = await first.groupIsGone(record: one)
            let clearedSecond = await second.groupIsGone(record: two)
            XCTAssertTrue(clearedFirst, "第一群組仍有程序，寬限期：\(duringGrace)")
            XCTAssertTrue(clearedSecond, "第二群組仍有程序，寬限期：\(duringGrace)")
        }
    }

    private struct LifelineProbe {
        let pid: pid_t
        let io: BotProcessIO
        let fixture: BotCLIFixture

        func groupIsGone(record: BotCLIFixture.ProcessRecord) async -> Bool {
            await botEventually {
                BotTurnProcess.hasExited(pid) && !ProcessGroupSignals.system.hasLiveMembers(pid) &&
                kill(record.child, 0) == -1
            }
        }

        func cleanUp() {
            ProcessGroupSignals.system.send(pid, SIGKILL)
            _ = BotTurnProcess.reap(pid)
        }
    }

    private func launchLifelineProbe() throws -> LifelineProbe {
        let fixture = try BotCLIFixture()
        try fixture.install(.codex, body: BotCLIFixture.stubborn + """
        \nprint $record "$$ $child $ENV{TMPDIR}";
        close $record;
        sleep 25;
        """)
        let io = try BotProcessIO()
        let flags = fcntl(io.lifeline.writer, F_GETFD)
        XCTAssertNotEqual(flags, -1)
        XCTAssertNotEqual(flags & FD_CLOEXEC, 0)
        let pid = try BotTurnProcess.spawn(arguments: ["codex"],
            environment: fixture.environment.variables(temporaryDirectory: fixture.root), directory: fixture.root, io: io.child)
        io.closeChildEnds()
        io.input.closeWriter()
        return LifelineProbe(pid: pid, io: io, fixture: fixture)
    }

    private func spawnLifelineHolder(_ writers: [Int32]) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        try BotProcessFailure.check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try BotProcessFailure.check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))
        var actions: posix_spawn_file_actions_t?
        try BotProcessFailure.check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (index, fd) in writers.enumerated() {
            try BotProcessFailure.check(posix_spawn_file_actions_adddup2(&actions, fd, 100 + Int32(index)))
        }
        let argv = [strdup("sleep"), strdup("25"), nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        try BotProcessFailure.check(posix_spawn(&pid, "/bin/sleep", &actions, &attributes, argv, [nil]))
        return pid
    }

    private struct Record: Decodable {
        let args: [String]
        let environment: [String: String]
        let stdin: String
        let directory: String
        let schema: String?
    }
}

struct BotCLIFixture {
    let directory: BotTemporaryDirectory
    var root: URL { directory.url }
    var environment: AgentCommandEnvironment {
        .init(home: root, inheritedPath: root.path, user: "fixture-user")
    }

    init() throws { directory = try BotTemporaryDirectory() }

    func install(_ agent: TaskAgent, body: String) throws {
        try directory.executable(root.appendingPathComponent(agent.rawValue), "#!/usr/bin/perl\n$| = 1;\n" + body)
    }

    func request(_ agent: TaskAgent, permission: BotPermission = .readOnly, timeout: Duration = .seconds(8)) -> BotTurnRequest {
        BotTurnRequest(agent: agent, permission: permission, directory: root, prompt: "模擬提示\n", timeout: timeout)
    }

    func runner() -> BotTurnRunner { BotTurnRunner(environment: environment, temporaryRoot: root) }

    func read(_ name: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(name)) }

    static func emit(_ events: [String]) -> String {
        events.map { "print q~\($0)~, qq~\\n~;" }.joined(separator: "\n")
    }
}

extension BotCLIFixture {
    static let stubborn = """
    $SIG{TERM} = 'IGNORE';
    my $child = fork();
    die $! unless defined($child);
    if (!$child) { sleep 25; exit 0; }
    open(my $record, '>', "$ENV{HOME}/pids") or die $!;
    """

    struct ProcessRecord: Sendable {
        let leader: pid_t
        let child: pid_t
        let temporaryDirectory: String
    }

    func processRecord() async throws -> ProcessRecord {
        let ready = await botEventually {
            ((try? read("pids"))?.count ?? 0) > 0
        }
        XCTAssertTrue(ready)
        let fields = try XCTUnwrap(String(data: read("pids"), encoding: .utf8)).split(separator: " ", maxSplits: 2)
        guard fields.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
        return ProcessRecord(leader: try XCTUnwrap(pid_t(fields[0])),
                             child: try XCTUnwrap(pid_t(fields[1])),
                             temporaryDirectory: String(fields[2]))
    }
}
