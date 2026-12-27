import AppKit
import XCTest
@testable import Splex

@MainActor
final class DepartmentTerminalIntegrationTests: XCTestCase {
    func testTwoBackgroundGhosttyDepartmentsExchangeMessagesWithRealCLI() async throws {
        let directory = try ControlSocketTestSupport.makeTemporaryDirectory()
        let home = URL(fileURLWithPath: directory, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = try ClaudeHomeFixture(home: home)
        let cli = Bundle.main.bundleURL.appending(path: "Contents/Helpers/splex")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: cli.path))
        let control = ControlServiceAssembly(
            preparation: ControlEndpoint.prepare(directory: home.appending(path: "control")),
            helpersPath: cli.deletingLastPathComponent().path, processPath: "/usr/bin:/bin")
        let socket = try XCTUnwrap(control.socketPath)
        let sessions = TerminalSessionManager(engine: GhosttyTerminalEngine(configSource: .files([])))
        defer {
            control.stop()
            sessions.shutdown()
            control.closeSocket()
        }
        let center = try DepartmentCenter(repository: DepartmentRepository(fileURL: home.appending(path: "departments.json")))
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: sessions, autosaver: nil,
            locateConversation: { _ in nil }, sessionEnvironment: control.sessionEnvironment,
            departments: center, departmentSocketPath: socket)

        let sharedEnvironment = ["HOME": home.path, "ZDOTDIR": home.path, "SPLEX_TEST_HOME": home.path]
        let foreground = SessionLaunch(command: "/bin/zsh -f", environment: sharedEnvironment)
        let emsWorkspace = try manager.createWorkspace(
            name: "EMS", workingDirectory: home.path, linkToProject: false, firstLaunch: foreground)
        let siteWorkspace = try manager.createWorkspace(
            name: "SITE", workingDirectory: home.path, linkToProject: false, firstLaunch: foreground, select: false)
        let mockAgent = home.appending(path: "mock-agent.pl")
        try Self.mockAgent.write(to: mockAgent, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: home.appending(path: "claude"), withDestinationURL: URL(fileURLWithPath: "/usr/bin/perl"))
        let ems = try openAgent("EMS", in: emsWorkspace, home: home, mockAgent: mockAgent, manager: manager, center: center)
        let site = try openAgent("SITE", in: siteWorkspace, home: home, mockAgent: mockAgent, manager: manager, center: center)
        let activeTab = try XCTUnwrap(manager.workspace(emsWorkspace)?.selectedTab)
        let activeSessionID = try XCTUnwrap(activeTab.paneSessions[activeTab.activePaneID])
        let activeSession = try XCTUnwrap(manager.liveSession(activeSessionID))

        let tasks = TaskManager(workspaces: manager, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        let issues = makeIssueListDoubles()
        let window = MainWindowController(
            manager: manager, agentSources: AgentSources(usage: AgentUsageHomeFixture.empty,
                activity: AgentActivitySource(home: claude.home)), tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver)
        defer {
            window.stopAgentMonitor()
            window.window?.orderOut(nil)
        }
        control.start(workspaces: manager, tasks: tasks, window: window)
        let nativeWindow = try XCTUnwrap(window.window)
        XCTAssertTrue(nativeWindow.makeFirstResponder(activeSession.focusView))
        let selectedTabs = manager.workspaces.map(\.selectedTabID)
        XCTAssertNotEqual(activeTab.activePaneID, ems.paneID)
        XCTAssertNotEqual(manager.workspace(siteWorkspace)?.selectedTab?.activePaneID, site.paneID)

        try await waitFor(window, description: "兩個背景 agent 登記為閒置", diagnostics: {
            let registrations = try? FileManager.default.contentsOfDirectory(atPath: home.appending(path: ".claude/sessions").path)
            return [ems, site].map { department in
                let id = department.paneID.flatMap { manager.sessionID(for: $0, in: department.workspaceID) }
                let session = id.flatMap { manager.liveSession($0) as? GhosttyTerminalSession }
                return "\(department.name) \(window.departmentPaneStatus(of: department)), "
                    + "agent=\(session?.codingAgent?.rawValue ?? "nil"), 前景 PID=\(session?.foregroundProcessID ?? 0), "
                    + "登記檔=\(registrations?.sorted() ?? []), 終端輸出=\(session?.visibleText().trimmingCharacters(in: .whitespacesAndNewlines) ?? "")"
            }.joined(separator: "\n")
        }) {
            window.departmentPaneStatus(of: ems) == .idle && window.departmentPaneStatus(of: site) == .idle
        }
        let body = "第一行含 \"引號\" 和 $HOME\n第二行：中文"
        try body.write(to: home.appending(path: "outbound"), atomically: true, encoding: .utf8)
        try await waitFor(window, description: "兩則訊息都標記已送達", diagnostics: {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
            return "訊息目的地=\(center.conversations.flatMap(\.messages).map(\.destination)), 暫存檔案=\(files.sorted())"
        }) {
            guard let conversation = center.conversations.first, conversation.messages.count == 2 else { return false }
            return conversation.messages[0].deliveryState(for: site.id) == .delivered
                && conversation.messages[1].deliveryState(for: ems.id) == .delivered
        }

        let conversation = try XCTUnwrap(center.conversations.first)
        XCTAssertEqual(center.conversations.count, 1)
        XCTAssertEqual(conversation.topic, "欄位")
        XCTAssertEqual(conversation.departmentMessageCount, 2)
        XCTAssertEqual(conversation.messages.map(\.sender), [.department(ems.id), .department(site.id)])
        XCTAssertEqual(conversation.messages.map(\.body), [body, "已核對欄位"])
        let received = try String(contentsOf: home.appending(path: "SITE.received"), encoding: .utf8)
        let returned = try String(contentsOf: home.appending(path: "EMS.received"), encoding: .utf8)
        XCTAssertEqual(received.components(separatedBy: "\n").filter { $0.hasPrefix("> ") },
                       ["> 第一行含 \"引號\" 和 $HOME", "> 第二行：中文"])
        XCTAssertTrue(returned.contains("> 已核對欄位"))
        XCTAssertEqual(received.components(separatedBy: "Splex 部門訊息｜寄件人 EMS").count, 2)
        XCTAssertEqual(returned.components(separatedBy: "Splex 部門訊息｜寄件人 SITE").count, 2)
        XCTAssertEqual(try String(contentsOf: home.appending(path: "EMS.exit"), encoding: .utf8), "0")
        XCTAssertEqual(try String(contentsOf: home.appending(path: "SITE.exit"), encoding: .utf8), "0")
        XCTAssertEqual(manager.selectedWorkspace?.id, emsWorkspace)
        XCTAssertEqual(manager.workspaces.map(\.selectedTabID), selectedTabs)
        XCTAssertTrue(nativeWindow.firstResponder === activeSession.focusView)
    }

    private func openAgent(
        _ name: String, in workspace: WorkspaceID, home: URL, mockAgent: URL, manager: WorkspaceManager, center: DepartmentCenter
    ) throws -> Department {
        let launch = SessionLaunch(command: "/bin/zsh -f", environment: [
            "HOME": home.path, "ZDOTDIR": home.path, "SPLEX_TEST_HOME": home.path,
            "SPLEX_TEST_AGENT": mockAgent.path, "SPLEX_TEST_DEPARTMENT": name,
        ])
        let pane = try manager.openBackgroundTab(in: workspace, workingDirectory: home.path, launch: launch, name: name).get()
        let terminal = try XCTUnwrap(manager.liveSession(pane.sessionID) as? GhosttyTerminalSession)
        run("printf 'fixture ready\\n'", in: terminal)
        waitForLine(in: terminal, description: "背景 Shell 已就緒") { $0 == "fixture ready" }
        // 互動 Shell 用 job control 讓替身成為 PTY 的前景程序群組。
        run(#"(exec "$SPLEX_TEST_HOME/claude" "$SPLEX_TEST_AGENT" "$SPLEX_TEST_DEPARTMENT")"#, in: terminal)
        return try center.createDepartment(DepartmentDraft(
            name: name, duty: "驗證送達", workspaceID: workspace, agentType: .claude,
            paneID: pane.pane, openedBySplex: true))
    }

    private func waitFor(
        _ window: MainWindowController, description: String, diagnostics: () -> String, condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < deadline {
            await withCheckedContinuation { continuation in window.refreshAgents { continuation.resume() } }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(80))
        }
        XCTFail("逾時：\(description)\n\(diagnostics())")
        throw CocoaError(.fileReadUnknown)
    }

    private static let mockAgent = #"""
        use strict;
        use warnings;
        use utf8;
        use Encode qw(encode_utf8);
        use JSON::PP qw(encode_json);
        use IO::Select;
        use Time::HiRes qw(time);
        my $name = $ARGV[0];
        my $home = $ENV{SPLEX_TEST_HOME};
        my $registration = "$home/.claude/sessions/$$.json";
        my $outbound = "$home/outbound";
        $| = 1;
        $0 = 'claude';

        sub save {
            my ($path, $bytes) = @_;
            open my $file, '>:raw', "$path.tmp" or die $!;
            print {$file} $bytes;
            close $file;
            rename "$path.tmp", $path or die $!;
        }

        sub status {
            my ($state) = @_;
            my $now = int(time() * 1000);
            save($registration, encode_json({
                pid => $$, sessionId => "mock-$name", cwd => '/w',
                status => $state, statusUpdatedAt => $now, updatedAt => $now
            }));
        }

        sub send_message {
            my ($to, $option, $value, $body) = @_;
            open my $pipe, '|-', $ENV{SPLEX_CLI}, 'dept', 'send', '--to', $to, $option, $value, '--message-file', '-'
                or die $!;
            binmode $pipe;
            print {$pipe} $body;
            close $pipe;
            save("$home/$name.exit", '' . ($? >> 8));
        }

        system('/bin/stty', 'raw', '-echo') == 0 or die 'stty';
        print "\e[?2004h";
        status('idle');
        my $select = IO::Select->new(\*STDIN);
        my $started = 0;
        my $buffer = '';
        my $received = '';
        while (1) {
            if ($name eq 'EMS' && !$started && -f $outbound) {
                $started = 1;
                open my $body, '<:raw', $outbound or die $!;
                local $/;
                send_message('SITE', '--topic', encode_utf8('欄位'), <$body>);
            }
            next unless $select->can_read(0.05);
            my $count = sysread(STDIN, my $chunk, 16384);
            last unless $count;
            $buffer .= $chunk;
            while ($buffer =~ s/\A\e\[200~(.*?)\e\[201~[\r\n]//s) {
                my $prompt = $1;
                $prompt =~ s/\r\n?/\n/g;
                $received .= $prompt;
                save("$home/$name.received", $received);
                status('busy');
                if ($name eq 'SITE' && $prompt =~ /([A-F0-9]{8}(?:-[A-F0-9]{4}){3}-[A-F0-9]{12})/) {
                    send_message('EMS', '--thread', $1, encode_utf8('已核對欄位'));
                }
                select(undef, undef, undef, 0.12);
                status('idle');
            }
        }
        """#
}
