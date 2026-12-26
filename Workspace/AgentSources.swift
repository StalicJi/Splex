import Foundation

struct AgentActivitySource: Sendable {
    let claude: ClaudeActivityReader
    let codex: CodexActivityReader

    init(home: URL) {
        self.init(claude: ClaudeActivityReader(home: home), codex: CodexActivityReader(home: home))
    }

    init(claude: ClaudeActivityReader, codex: CodexActivityReader) {
        self.claude = claude
        self.codex = codex
    }
}

struct AgentSources: Sendable {
    let usage: AgentUsageSource
    let activity: AgentActivitySource

    init(home: URL, cliPath: String) {
        self.init(
            usage: AgentUsageSource(home: home, cliPath: cliPath),
            activity: AgentActivitySource(home: home))
    }

    init(usage: AgentUsageSource, activity: AgentActivitySource) {
        self.usage = usage
        self.activity = activity
    }
}
