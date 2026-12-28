import AppKit

@MainActor
final class NewWorkspaceAgents {
    enum Agent: String, CaseIterable {
        case terminal, claude, codex

        var title: String {
            switch self {
            case .terminal: "只開終端機"
            case .claude, .codex: rawValue
            }
        }
    }

    struct Selection: Equatable {
        let agent: Agent
        let model: String?
    }

    static let agentKey = "newWorkspaceAgent"
    static let modelKey = "newWorkspaceAgentModel"
    static let modelEnvironmentKey = "SPLEX_AGENT_MODEL"
    static let disabled = NewWorkspaceAgents(home: nil, defaults: nil)

    private let home: URL?
    private let defaults: UserDefaults?
    private let trustAutomation: ClaudeTrustAutomation?

    init(home: URL?, defaults: UserDefaults?, trustAutomation: ClaudeTrustAutomation? = nil) {
        self.home = home
        self.defaults = defaults
        self.trustAutomation = trustAutomation
    }

    var lastSelection: Selection {
        let agent = defaults?.string(forKey: Self.agentKey).flatMap(Agent.init(rawValue:)) ?? .terminal
        let saved = defaults?.string(forKey: Self.modelKey)
        let model = saved.flatMap { models(for: agent).contains($0) ? $0 : nil }
        return Selection(agent: agent, model: model)
    }

    func remember(_ selection: Selection) {
        defaults?.set(selection.agent.rawValue, forKey: Self.agentKey)
        defaults?.set(selection.model, forKey: Self.modelKey)
    }

    func models(for agent: Agent) -> [String] {
        switch agent {
        case .terminal: []
        case .claude: ["fable", "opus", "sonnet", "haiku"]
        case .codex: codexModels()
        }
    }

    private func codexModels() -> [String] {
        guard let file = home?.appendingPathComponent(".codex/models_cache.json"),
              let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [Any] else { return [] }
        return models.compactMap {
            guard let model = $0 as? [String: Any], model["visibility"] as? String == "list",
                  let slug = model["slug"] as? String,
                  slug.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._:/-]*\z"#, options: .regularExpression) != nil else {
                return nil
            }
            return slug
        }
    }

    func trustTarget(for directory: String, agent: Agent) -> ClaudeTrustTarget? {
        guard agent == .claude, let home else { return nil }
        return ClaudeTrustTarget.resolve(directory: directory, home: home.path)
    }

    func launch(_ selection: Selection, directory: String) -> SessionLaunch? {
        guard selection.agent != .terminal else { return nil }
        var arguments = [selection.agent.rawValue]
        var environment: [String: String] = [:]
        if selection.agent == .codex, let config = home?.appendingPathComponent(".codex/config.toml"),
           CodexFolderTrust.allowsWorkspaceOverride(for: directory, config: config) {
            arguments.append(#"-c "$SPLEX_CODEX_TRUST""#)
            environment[CodexFolderTrust.environmentKey] = CodexFolderTrust.override(for: directory)
        }
        if let model = selection.model {
            arguments.append(#"--model="$SPLEX_AGENT_MODEL""#)
            environment[Self.modelEnvironmentKey] = model
        }
        let command = arguments.joined(separator: " ")
        return SessionLaunch(
            command: #""${SHELL:-/bin/zsh}" -lic '\#(command); unset SPLEX_AGENT_MODEL SPLEX_CODEX_TRUST; exec "${SHELL:-/bin/zsh}" -l'"#,
            environment: environment)
    }

    func startTrust(_ target: ClaudeTrustTarget?, in workspace: WorkspaceID, manager: WorkspaceManager, startedAt: TimeInterval) {
        guard let trustAutomation, let target,
              let tab = manager.workspace(workspace)?.selectedTab,
              let id = tab.paneSessions[tab.activePaneID],
              let session = manager.liveSession(id) else { return }
        trustAutomation.start(id: id, session: session, target: target, startedAt: startedAt) { [weak manager] original in
            manager?.liveSession(id) === original
        }
    }

    var defaultDirectory: String { home?.path ?? NSHomeDirectory() }

    var now: TimeInterval { trustAutomation?.clock() ?? ClaudeTrustAutomation.now() }

    func stopTrust() { trustAutomation?.stop() }
}
