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

    /// Splex 寫進 `statusLine.command` 的指令（spec 5.1）。
    static let statusLineCommand = #"sh "$HOME/.claude/splex-statusline.sh""#
    private static let scriptFileName = "splex-statusline.sh"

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
    private var scriptURL: URL { claudeFolder.appending(path: Self.scriptFileName) }
    private var snapshotURL: URL { claudeFolder.appending(path: "splex-usage.json") }

    // MARK: - 狀態

    /// 依 spec 第 4 節的順序判斷；快照讀不讀得到由呼叫端傳入。
    func state(hasUsageData: Bool) -> State {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: claudeFolder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .claudeMissing
        }
        if Self.isSplexCommand(currentStatusLineCommand()) {
            // 腳本被刪掉時 claude 的狀態列已經壞了：顯示「重新接上」，按下去走 connect() 補回腳本。
            return FileManager.default.fileExists(atPath: scriptURL.path) ? .connected(hasData: hasUsageData) : .overridden
        }
        if FileManager.default.fileExists(atPath: originalURL.path) { return .overridden }
        return hasUsageData ? .ownStatusLine : .notConnected
    }

    /// `connect()` 實際會做的事，讓確認視窗照實說明。
    enum ConnectPreview: Equatable, Sendable {
        /// settings.json 已經指向 Splex 的腳本，只補回不見的轉接腳本，settings.json 不動。
        case restoreScript
        /// 改寫 settings.json 的 `statusLine`；沒有 settings.json 時不會有備份。
        case modifySettings(hasOriginalStatusLine: Bool, backsUpSettings: Bool)
    }

    func connectPreview() -> ConnectPreview {
        let command = currentStatusLineCommand()
        if Self.isSplexCommand(command) { return .restoreScript }
        return .modifySettings(hasOriginalStatusLine: command != nil,
                               backsUpSettings: FileManager.default.fileExists(atPath: settingsURL.path))
    }

    func currentStatusLineCommand() -> String? {
        guard let settings = try? readSettings() else { return nil }
        return Self.command(of: settings.object["statusLine"])
    }

    // MARK: - 接上與中斷連接

    /// spec 5.1；被別人改掉後再接上（5.3）時，現在的 `statusLine` 成為新的「原本設定」。
    /// 已經是 Splex 的指令時不改 settings.json，只在腳本不見時補回來。
    func connect() throws(ClaudeUsageConnectionError) {
        let settings = try readSettings()
        let originalStatusLine = settings.object["statusLine"]
        if Self.isSplexCommand(Self.command(of: originalStatusLine)) {
            try restoreScriptIfMissing()
            return
        }

        var updated = settings.object
        updated["statusLine"] = Self.connectedStatusLine(replacing: originalStatusLine)
        let recordPermissions = recordPermissions()
        do {
            let updatedSettings = try Self.encodeSettings(updated)
            try Self.replaceFile(
                at: originalURL, with: try Self.originalRecord(originalStatusLine), permissions: recordPermissions)
            if let bytes = settings.bytes { try Self.replaceFile(at: backupURL, with: bytes, permissions: recordPermissions) }
            try Self.replaceFile(at: scriptURL, with: scriptContents(originalStatusLine: originalStatusLine), permissions: 0o755)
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
        let currentStatusLine = settings.object["statusLine"]
        var restoredSettings: [String: Any]?
        if Self.isSplexCommand(Self.command(of: currentStatusLine)) {
            var restored = settings.object
            restored["statusLine"] = try statusLineToRestore(replacing: currentStatusLine)
            restoredSettings = restored
        }
        do {
            if let restoredSettings {
                try Self.replaceFile(at: settingsURL, with: try Self.encodeSettings(restoredSettings))
            }
            for url in [originalURL, scriptURL, snapshotURL] where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
    }

    /// spec 第 6 節：Debug 版與正式版共用同一份腳本，只有腳本記的 CLI 失效時才換成自己的，
    /// 兩個版本才不會輪流改寫。腳本被刪掉、settings.json 卻還指向它時也補回來。
    /// 原始設定檔讀不到就不動，以免把原本的指令弄丟。
    func repairScriptIfNeeded() {
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: cliPath) else { return }
        guard let existingScript = fileManager.contents(atPath: scriptURL.path) else {
            if Self.isSplexCommand(currentStatusLineCommand()) { try? restoreScriptIfMissing() }
            return
        }
        if let recordedCLI = Self.scriptVariable(named: "splex_cli", in: String(decoding: existingScript, as: UTF8.self)),
           fileManager.isExecutableFile(atPath: recordedCLI) {
            return
        }
        guard case .statusLine(let originalStatusLine) = readOriginalRecord() else { return }
        try? Self.replaceFile(at: scriptURL, with: scriptContents(originalStatusLine: originalStatusLine), permissions: 0o755)
    }

    /// settings.json 指向 Splex 的腳本、腳本卻不見了：照原始設定檔補回腳本，settings.json 不動。
    /// 原始設定檔不存在就記成「原本沒有 statusLine」；解不開就不補，以免把原本的指令弄丟。
    private func restoreScriptIfMissing() throws(ClaudeUsageConnectionError) {
        guard !FileManager.default.fileExists(atPath: scriptURL.path) else { return }
        let originalStatusLine: Any?
        let needsRecord: Bool
        switch readOriginalRecord() {
        case .missing:
            originalStatusLine = nil
            needsRecord = true
        case .statusLine(let value):
            originalStatusLine = value
            needsRecord = false
        case .unreadable:
            throw .unreadableOriginalRecord
        }
        do {
            if needsRecord {
                try Self.replaceFile(at: originalURL, with: try Self.originalRecord(nil), permissions: recordPermissions())
            }
            try Self.replaceFile(at: scriptURL, with: scriptContents(originalStatusLine: originalStatusLine), permissions: 0o755)
        } catch {
            if needsRecord { try? FileManager.default.removeItem(at: originalURL) }
            throw .writeFailed(error.localizedDescription)
        }
    }

    /// 中斷連接時要換回的 `statusLine`，nil 代表移除。原始設定檔解不開時，改用腳本記的 `original_command`
    /// 套回目前的 `statusLine`（其他欄位保留）；連腳本也讀不到就丟錯誤，什麼檔案都不改。
    private func statusLineToRestore(replacing current: Any?) throws(ClaudeUsageConnectionError) -> Any? {
        let restored: Any?
        switch readOriginalRecord() {
        case .missing:
            restored = nil
        case .statusLine(let value):
            restored = value
        case .unreadable:
            guard let script = try? String(contentsOf: scriptURL, encoding: .utf8),
                  let originalCommand = Self.scriptVariable(named: "original_command", in: script) else {
                throw .unreadableOriginalRecord
            }
            if originalCommand.isEmpty { return nil }
            var statusLine = current as? [String: Any] ?? [:]
            statusLine["command"] = originalCommand
            restored = statusLine
        }
        // 紀錄若也指向 Splex 腳本，換回去只會留下指向已刪除腳本的指令，乾脆移除。
        return Self.isSplexCommand(Self.command(of: restored)) ? nil : restored
    }

    // MARK: - 轉接腳本

    static func script(cliPath: String, originalCommand: String?) -> String {
        """
        #!/bin/sh
        # 由 Splex 產生，請不要手動修改；中斷連接請到 Splex 設定。
        # Claude Code 每次更新狀態列時執行：先把輸入交給 Splex 記錄用量（背景執行，不拖慢狀態列），
        # 再原封不動交給原本的 statusline，輸出與結束碼都用原本的。
        splex_cli=\(shellQuoted(cliPath))
        original_command=\(shellQuoted(originalCommand ?? ""))

        # 原本的指令若又執行這支腳本，第二層直接結束，避免無限遞迴。
        [ -n "$SPLEX_STATUSLINE_ACTIVE" ] && exit 0
        SPLEX_STATUSLINE_ACTIVE=1
        export SPLEX_STATUSLINE_ACTIVE
        # $(...) 會吃掉結尾的換行：多讀一個 x 再拿掉，原本的 statusline 收到的輸入才會一模一樣。
        input=$(cat; printf x)
        input=${input%x}
        if [ -x "$splex_cli" ]; then
          printf '%s' "$input" | "$splex_cli" usage record-claude >/dev/null 2>&1 &
        fi
        [ -n "$original_command" ] || exit 0
        printf '%s' "$input" | sh -c "$original_command"

        """
    }

    /// 判斷「是不是 Splex 的指令」：除了固定字串，任何執行到 `splex-statusline.sh` 的指令
    /// （例如 `sh ~/.claude/splex-statusline.sh`）也算。這種指令絕不能記成原本的設定，否則腳本會一直呼叫自己。
    private static func isSplexCommand(_ command: String?) -> Bool {
        guard let command else { return false }
        return command == statusLineCommand || command.contains(scriptFileName)
    }

    /// 原本的設定若也指向 Splex 腳本（例如舊的錯誤紀錄），當成沒有原本的指令。
    private func scriptContents(originalStatusLine: Any?) -> Data {
        let command = Self.command(of: originalStatusLine)
        return Data(Self.script(cliPath: cliPath, originalCommand: Self.isSplexCommand(command) ? nil : command).utf8)
    }

    /// 單引號包住，內容裡的 `'` 轉成 `'\''`。
    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// 讀回腳本裡 `name='...'` 那一行的值，是 `shellQuoted` 的反向（值裡可以有換行）；格式不符就回 nil。
    private static func scriptVariable(named name: String, in script: String) -> String? {
        guard let start = script.range(of: "\n\(name)='") else { return nil }
        var value = ""
        var rest = script[start.upperBound...]
        while true {
            guard let closingQuote = rest.firstIndex(of: "'") else { return nil }
            value += rest[..<closingQuote]
            rest = rest[rest.index(after: closingQuote)...]
            guard rest.hasPrefix(#"\''"#) else { break }
            value += "'"
            rest = rest.dropFirst(3)
        }
        return rest.isEmpty || rest.hasPrefix("\n") ? value : nil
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

    /// 原始設定檔的內容。`unreadable`：檔案在，但解不開、最外層不是物件或沒有 `statusLine`。
    private enum OriginalRecord {
        case missing
        /// nil 代表接上前沒有 `statusLine`（檔案存的是 `null`）。
        case statusLine(Any?)
        case unreadable
    }

    private func readOriginalRecord() -> OriginalRecord {
        let data: Data
        do {
            data = try Data(contentsOf: originalURL)
        } catch {
            return (error as NSError).code == NSFileReadNoSuchFileError ? .missing : .unreadable
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let value = object["statusLine"] else { return .unreadable }
        return .statusLine(value is NSNull ? nil : value)
    }

    private static func originalRecord(_ statusLine: Any?) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["statusLine": statusLine ?? NSNull()], options: [.sortedKeys])
    }

    /// 備份檔是 settings.json 的完整複本（可能有 token 等環境變數），原始設定檔也取自它，兩者權限都跟 settings.json 相同；
    /// 沒有 settings.json 時只給自己讀寫。
    private func recordPermissions() -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: settingsURL.resolvingSymlinksInPath().path)
        return ((attributes?[.posixPermissions] as? Int) ?? 0o600) & 0o777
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
            let replaced = try fileManager.replaceItemAt(target, withItemAt: temporary)
            // 目標已經存在時 replaceItemAt 會沿用舊檔的權限，換好後再設一次。
            if let permissions, let replaced {
                try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: replaced.path)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }
}

enum ClaudeUsageConnectionError: Error, Equatable, Sendable {
    /// 不是合法 JSON，或最外層不是物件。
    case unreadableSettings
    /// Splex 記錄原本 statusLine 的檔案解不開，也沒辦法從轉接腳本取回原本的指令；為了不弄丟它，什麼都不改。
    case unreadableOriginalRecord
    /// 附系統錯誤說明；原因不一定是權限（也可能是磁碟已滿等），由系統說明交代。
    case writeFailed(String)

    var message: String {
        switch self {
        case .unreadableSettings:
            "~/.claude/settings.json 的格式無法解析，Splex 沒有修改它。修好後再試一次。"
        case .unreadableOriginalRecord:
            "Splex 記錄你原本 statusline 的 ~/.claude/splex-statusline-original.json 無法解析，為了不弄丟原本的設定，Splex 沒有修改任何檔案。"
                + "如果有 ~/.claude/settings.json.splex-backup，可以從裡面找回原本的 statusLine 手動改回，再刪掉 splex-statusline-original.json。"
        case .writeFailed(let detail):
            "Splex 讀寫 ~/.claude 裡的設定檔時失敗，沒有完成修改。（\(detail)）"
        }
    }
}
