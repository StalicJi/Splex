import Foundation

struct AgentCommandEnvironment: Sendable {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var inheritedPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
    var user = NSUserName()

    func variables(temporaryDirectory: URL? = nil) -> [String: String] {
        let nodeRoot = home.appendingPathComponent(".nvm/versions/node")
        let nodePaths = ((try? FileManager.default.contentsOfDirectory(atPath: nodeRoot.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { nodeRoot.appendingPathComponent($0).appendingPathComponent("bin").path }
        let paths = inheritedPath.components(separatedBy: ":") + [home.appendingPathComponent(".local/bin").path,
                     "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] + nodePaths
        var result = ["HOME": home.path, "PATH": paths.filter { $0.hasPrefix("/") }.joined(separator: ":"), "USER": user]
        result["TMPDIR"] = temporaryDirectory?.path
        return result
    }
}
