import Foundation

/// 解析過的 git remote：只留比對用的 host 與路徑，不保留帳號密碼。
struct GitRemote: Equatable, Sendable {
    let host: String
    let path: String
    let isSSH: Bool

    /// 支援 `scheme://` 網址與 scp 式（`[user@]host:path`）；本機路徑與 `file://` 回 nil。
    static func parse(_ remote: String) -> GitRemote? {
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://") { return parseURL(text) }
        return parseSCP(text)
    }

    private static func parseURL(_ text: String) -> GitRemote? {
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme != "file",
              let rawHost = components.host else { return nil }
        return make(host: rawHost, path: components.path, isSSH: scheme == "ssh")
    }

    private static func parseSCP(_ text: String) -> GitRemote? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        var hostPart = String(text[..<colon])
        guard !hostPart.contains("/") else { return nil }
        if let at = hostPart.lastIndex(of: "@") {
            hostPart = String(hostPart[hostPart.index(after: at)...])
        }
        return make(host: hostPart, path: String(text[text.index(after: colon)...]), isSSH: true)
    }

    private static func make(host rawHost: String, path rawPath: String, isSSH: Bool) -> GitRemote? {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        guard !host.isEmpty else { return nil }

        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path = String(path.dropLast(4)) }
        guard !path.isEmpty else { return nil }
        return GitRemote(host: host, path: path, isSSH: isSSH)
    }
}
