import Foundation

/// 單一 repo 的主管資料夾（`~/SplexSupervisors/<repo>/`）：負責寫出與讀回主管 claude 要用的檔案。
struct SupervisorFolder: Equatable {
    let url: URL

    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("SplexSupervisors")
    }

    /// 先試 `<repo>`，被佔用就依序試 `<repo>-2`、`<repo>-3`…。`exists` 由呼叫端注入，方便測試。
    static func choose(in root: URL, repositoryName: String, exists: (URL) -> Bool) -> SupervisorFolder {
        var candidate = root.appendingPathComponent(repositoryName)
        var suffix = 2
        while exists(candidate) {
            candidate = root.appendingPathComponent("\(repositoryName)-\(suffix)")
            suffix += 1
        }
        return SupervisorFolder(url: candidate)
    }

    var isPresent: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    var workerSettingsPath: String { url.appendingPathComponent("worker-settings.json").path }

    /// 寫出所有由 Splex 維護的檔案；`needs/` 與 `state.json` 是主管的工作資料，已存在就不動。
    func write(config: SupervisorConfig, rules: String) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: url.appendingPathComponent("needs"), withIntermediateDirectories: true)

        try writeText(Self.claudeMarkdown, to: "CLAUDE.md")
        try writeText(rules, to: "RULES.md")
        try writeData(Self.encode(config), to: "supervisor.json")
        try writeData(Self.encode(SettingsFile(permissions: .init(
            allow: config.supervisorAllow, deny: SupervisorDefaults.supervisorDeny,
            additionalDirectories: config.repositoryRoot.isEmpty ? nil : [config.repositoryRoot]))),
            to: ".claude/settings.json")
        try writeData(Self.encode(SettingsFile(permissions: .init(allow: config.workerAllow, deny: SupervisorDefaults.workerDeny))),
                      to: "worker-settings.json")

        if !fileManager.fileExists(atPath: url.appendingPathComponent("state.json").path) {
            try writeText("{\"schemaVersion\":1}", to: "state.json")
        }
    }

    func readConfig() throws -> SupervisorConfig {
        try JSONDecoder().decode(SupervisorConfig.self, from: Data(contentsOf: url.appendingPathComponent("supervisor.json")))
    }

    func readRules() throws -> String {
        try String(contentsOf: url.appendingPathComponent("RULES.md"), encoding: .utf8)
    }

    /// 主管的 `.claude/settings.json` 只在主管 claude 啟動時讀取，所以「允許清單」或「repo 目錄
    /// （additionalDirectories）」變了都得重啟主管；其他欄位主管每輪重讀 `supervisor.json` 即可。
    func supervisorAllowChanged(from old: SupervisorConfig, to new: SupervisorConfig) -> Bool {
        old.supervisorAllow != new.supervisorAllow || old.repositoryRoot != new.repositoryRoot
    }

    // MARK: - 內部

    private struct SettingsFile: Encodable {
        struct Permissions: Encodable {
            var allow: [String]
            /// 固定的安全底線（`SupervisorDefaults`），不出現在表單。
            var deny: [String]
            var additionalDirectories: [String]?
        }
        var permissions: Permissions
    }

    private static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        return try encoder.encode(value)
    }

    private func writeData(_ data: Data, to path: String) throws {
        try data.write(to: url.appendingPathComponent(path), options: .atomic)
    }

    private func writeText(_ text: String, to path: String) throws {
        try text.write(to: url.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    private static let claudeMarkdown = """
    # Splex 主管

    這個資料夾由 Splex 管理。每次收到「執行一輪」時：

    1. 先用 Read 重新讀 `RULES.md`（工作規則）與 `supervisor.json`（設定值），以最新內容為準。
    2. 照 `RULES.md` 的「每輪流程」做完一輪，最後簡短說明這輪做了什麼。

    不要修改 `CLAUDE.md`、`RULES.md`、`supervisor.json` 與 `.claude/`；這些由 Splex 的「編輯主管」維護。

    """
}
