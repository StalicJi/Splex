import XCTest
@testable import Splex

final class AgentCommandEnvironmentTests: XCTestCase {
    func testSimulatedClaudeDraftPreservesArgumentsAndPassesUser() async throws {
        try await checkDraftCommand(.claude)
    }

    func testSimulatedCodexDraftPreservesArgumentsAndPassesUser() async throws {
        try await checkDraftCommand(.codex)
    }

    private func checkDraftCommand(_ provider: AgentUsageProvider) async throws {
        let fixture = try BotTemporaryDirectory()
        let executable = fixture.url.appendingPathComponent(provider.rawValue)
        try fixture.executable(executable, """
        #!/usr/bin/perl
        use JSON::PP;
        use Encode qw(decode_utf8);
        @ARGV = map { decode_utf8($_) } @ARGV;
        my %record = (args => \\@ARGV, environment => \\%ENV);
        my $json = encode_json(\\%record);
        if ($0 =~ /codex$/) {
            for my $i (0..$#ARGV) {
                next unless $ARGV[$i] eq '--output-last-message';
                open(my $out, '>', $ARGV[$i + 1]) or die $!;
                print $out $json;
            }
        } else {
            print encode_json({result => decode_utf8($json)});
        }
        """)
        let prompt = "模擬擬稿"
        let raw = try await IssueDraftCLI.run(
            provider, prompt: prompt, environment: AgentCommandEnvironment(
                home: fixture.url, inheritedPath: fixture.url.path, user: "fixture-user"))
        let record = try JSONDecoder().decode(Record.self, from: Data(raw.utf8))
        switch provider {
        case .claude:
            XCTAssertEqual(record.args, ["--print", "--safe-mode", "--strict-mcp-config", "--tools", "",
                                         "--no-session-persistence", "--output-format", "json", "--", prompt])
        case .codex:
            let output = try XCTUnwrap(record.args.dropFirst(20).first)
            XCTAssertEqual(URL(fileURLWithPath: output).lastPathComponent, "reply.json")
            XCTAssertEqual(record.args, ["-a", "never", "--disable", "shell_tool", "--disable", "apps",
                                         "--disable", "hooks", "-c", #"web_search="disabled""#,
                                         "-c", "mcp_servers={}", "exec", "--sandbox", "read-only",
                                         "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check",
                                         "--ephemeral", "--output-last-message", output, "--", prompt])
        }
        XCTAssertEqual(record.environment, [
            "HOME": fixture.url.path, "USER": "fixture-user",
            "PATH": "\(fixture.url.path):\(fixture.url.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
        ])
    }

    private struct Record: Decodable {
        let args: [String]
        let environment: [String: String]
    }
}
