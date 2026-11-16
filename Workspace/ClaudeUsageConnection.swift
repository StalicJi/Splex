import Foundation

/// 讓 Claude Code 的 statusline 把用量交給 Splex：改寫與還原使用者層級的 `~/.claude/settings.json`，
/// 並產生轉接腳本 `~/.claude/splex-statusline.sh`（spec 第 4、5、6 節）。
/// 這是使用者的全域設定，任何讀不懂或寫不進去的情況都寧可不改。
struct ClaudeUsageConnection: Sendable {
    enum State: Equatable, Sendable {
        case claudeMissing
        case connected(hasData: Bool)
        case overridden
        case ownStatusLine
        case notConnected
    }

    /// 判斷「是不是 Splex 接上的」就是比對這個字串（spec 5.1）。
    static let statusLineCommand = #"sh "$HOME/.claude/splex-statusline.sh""#

    static let standard = ClaudeUsageConnection(
        home: FileManager.default.homeDirectoryForCurrentUser,
        cliPath: Bundle.main.bundleURL.appending(path: "Contents/Helpers/splex").path)

    private let home: URL
    private let cliPath: String

    init(home: URL, cliPath: String) {
        self.home = home
        self.cliPath = cliPath
    }

    // MARK: - 路徑

    private var claudeFolder: URL { home.appending(path: ".claude", directoryHint: .isDirectory) }
    private var settingsURL: URL { claudeFolder.appending(path: "settings.json") }
    private var backupURL: URL { claudeFolder.appending(path: "settings.json.splex-backup") }
    /// 接上前的 `statusLine`，同時是「Splex 接上過」的紀錄。
    private var originalURL: URL { claudeFolder.appending(path: "splex-statusline-original.json") }
    private var scriptURL: URL { claudeFolder.appending(path: "splex-statusline.sh") }
    private var snapshotURL: URL { claudeFolder.appending(path: "splex-usage.json") }

    // MARK: - 狀態

    /// 依 spec 第 4 節的順序判斷；快照讀不讀得到由呼叫端傳入。
    func state(hasUsageData: Bool) -> State {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: claudeFolder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .claudeMissing
        }
        if currentStatusLineCommand() == Self.statusLineCommand { return .connected(hasData: hasUsageData) }
        if FileManager.default.fileExists(atPath: originalURL.path) { return .overridden }
        return hasUsageData ? .ownStatusLine : .notConnected
    }

    func currentStatusLineCommand() -> String? {
        guard let settings = try? readSettings() else { return nil }
        return Self.command(of: settings.object["statusLine"])
    }

    // MARK: - 接上與中斷連接

    /// spec 5.1；被別人改掉後再接上（5.3）時，現在的 `statusLine` 成為新的「原本設定」。
    func connect() throws(ClaudeUsageConnectionError) {
        let settings = try readSettings()
        let originalStatusLine = settings.object["statusLine"]
        if Self.command(of: originalStatusLine) == Self.statusLineCommand { return }

        var updated = settings.object
        updated["statusLine"] = Self.connectedStatusLine(replacing: originalStatusLine)
        let script = Self.script(cliPath: cliPath, originalCommand: Self.command(of: originalStatusLine))
        do {
            let originalRecord = try JSONSerialization.data(
                withJSONObject: ["statusLine": originalStatusLine ?? NSNull()], options: [.sortedKeys])
            let updatedSettings = try Self.encodeSettings(updated)
            try Self.replaceFile(at: originalURL, with: originalRecord)
            if let bytes = settings.bytes { try Self.replaceFile(at: backupURL, with: bytes) }
            try Self.replaceFile(at: scriptURL, with: Data(script.utf8), permissions: 0o755)
            try Self.replaceFile(at: settingsURL, with: updatedSettings)
        } catch {
            // settings.json 是最後才寫的，走到這裡代表它沒被改；拿掉接上紀錄與腳本，狀態回到「沒接上」。
            try? FileManager.default.removeItem(at: originalURL)
            try? FileManager.default.removeItem(at: scriptURL)
            throw .writeFailed(error.localizedDescription)
        }
    }

    /// spec 5.2：`statusLine` 已經不是 Splex 的就不動 `settings.json`，只刪 Splex 自己的檔案；備份檔保留。
    func disconnect() throws(ClaudeUsageConnectionError) {
        let settings = try readSettings()
        do {
            if Self.command(of: settings.object["statusLine"]) == Self.statusLineCommand {
                var restored = settings.object
                restored["statusLine"] = originalStatusLine()
                try Self.replaceFile(at: settingsURL, with: try Self.encodeSettings(restored))
            }
            for url in [originalURL, scriptURL, snapshotURL] where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
    }

    /// spec 第 6 節：Debug 版與正式版共用同一份腳本，只有腳本記的 CLI 失效時才換成自己的，
    /// 兩個版本才不會輪流改寫。原始設定檔讀不到就不動，以免把原本的指令弄丟。
    func repairScriptIfNeeded() {
        let fileManager = FileManager.default
        guard let scriptData = fileManager.contents(atPath: scriptURL.path) else { return }
        if let recordedCLI = Self.scriptCLIPath(in: String(decoding: scriptData, as: UTF8.self)),
           fileManager.isExecutableFile(atPath: recordedCLI) {
            return
        }
        guard fileManager.isExecutableFile(atPath: cliPath),
              let record = try? Self.readJSONObject(at: originalURL),
              let originalStatusLine = record["statusLine"] else { return }

        let script = Self.script(cliPath: cliPath, originalCommand: Self.command(of: originalStatusLine))
        try? Self.replaceFile(at: scriptURL, with: Data(script.utf8), permissions: 0o755)
    }

    // MARK: - 轉接腳本

    static func script(cliPath: String, originalCommand: String?) -> String {
        """
        #!/bin/sh
        # 由 Splex 產生，請不要手動修改；中斷連接請到 Splex 設定。
        # Claude Code 每次更新狀態列時執行：先把輸入交給 Splex 記錄用量（背景執行，不拖慢狀態列），
        # 再原封不動交給原本的 statusline，輸出與結束碼都用原本的。
        \(cliLinePrefix)\(shellQuoted(cliPath))
        original_command=\(shellQuoted(originalCommand ?? ""))

        input=$(cat)
        if [ -x "$splex_cli" ]; then
          printf '%s' "$input" | "$splex_cli" usage record-claude >/dev/null 2>&1 &
        fi
        [ -n "$original_command" ] || exit 0
        printf '%s' "$input" | sh -c "$original_command"

        """
    }

    private static let cliLinePrefix = "splex_cli="

    /// 單引號包住，內容裡的 `'` 轉成 `'\''`。
    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `shellQuoted` 的反向；格式不符就回 nil（當成 CLI 路徑失效）。
    private static func scriptCLIPath(in script: String) -> String? {
        guard let line = script.split(separator: "\n").first(where: { $0.hasPrefix(cliLinePrefix) }) else { return nil }
        let quoted = line.dropFirst(cliLinePrefix.count)
        guard quoted.count >= 2, quoted.hasPrefix("'"), quoted.hasSuffix("'") else { return nil }
        return String(quoted.dropFirst().dropLast()).replacingOccurrences(of: #"'\''"#, with: "'")
    }

    // MARK: - settings.json

    /// `bytes` 是讀到的原始內容（備份用）；檔案不存在時是 nil，`object` 當成 `{}`。
    private struct Settings {
        var bytes: Data?
        var object: [String: Any]
    }

    private func readSettings() throws(ClaudeUsageConnectionError) -> Settings {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: settingsURL)
        } catch {
            if (error as NSError).code == NSFileReadNoSuchFileError { return Settings(bytes: nil, object: [:]) }
            throw .writeFailed(error.localizedDescription)
        }
        guard let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else {
            throw .unreadableSettings
        }
        return Settings(bytes: bytes, object: object)
    }

    /// 原始設定檔存的 `statusLine`；存的是 `null` 或檔案讀不到都回 nil（移除 `statusLine`），
    /// 不讓 settings.json 留著指向已刪除腳本的指令。
    private func originalStatusLine() -> Any? {
        let value = (try? Self.readJSONObject(at: originalURL))?["statusLine"]
        return value is NSNull ? nil : value
    }

    private static func readJSONObject(at url: URL) throws -> [String: Any]? {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    }

    private static func command(of statusLine: Any?) -> String? {
        (statusLine as? [String: Any])?["command"] as? String
    }

    /// 保留 `padding`、`refreshInterval` 等其他欄位，只換 `type` 與 `command`。
    private static func connectedStatusLine(replacing original: Any?) -> [String: Any] {
        var statusLine = original as? [String: Any] ?? [:]
        statusLine["type"] = "command"
        statusLine["command"] = statusLineCommand
        return statusLine
    }

    private static func encodeSettings(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// 先寫在真正檔案旁的暫存檔再換名：symlink（例如指向 dotfiles）會留著，改的是它指向的檔案。
    private static func replaceFile(at url: URL, with data: Data, permissions: Int? = nil) throws {
        let fileManager = FileManager.default
        let target = url.resolvingSymlinksInPath()
        let temporary = target.deletingLastPathComponent()
            .appending(path: ".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary)
            if let permissions {
                try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            }
            _ = try fileManager.replaceItemAt(target, withItemAt: temporary)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }
}

enum ClaudeUsageConnectionError: Error, Equatable, Sendable {
    /// 不是合法 JSON，或最外層不是物件。
    case unreadableSettings
    /// 附系統錯誤說明。
    case writeFailed(String)

    var message: String {
        switch self {
        case .unreadableSettings:
            "~/.claude/settings.json 的格式無法解析，Splex 沒有修改它。修好後再試一次。"
        case .writeFailed(let detail):
            "Splex 讀寫 ~/.claude 裡的設定檔時失敗，沒有完成修改。確認檔案權限後再試一次。（\(detail)）"
        }
    }
}
