import Foundation

/// 在終端機窗格裡執行的 AI 程式開發 CLI。
enum CodingAgent: String, CaseIterable, Codable, Sendable {
    case claude
    case codex
    case copilot

    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .copilot: "GitHub Copilot"
        }
    }

    /// 從程序的啟動參數判斷是哪個 AI CLI；不是時回傳 nil。
    ///
    /// 只看實際執行的指令：原生執行檔看 argv[0]（Claude Code 的執行檔名稱是版本號，所以不看執行檔路徑），
    /// 經由 node／bun 執行的 npm 套件看腳本路徑。參數裡出現 claude 等字眼不算。
    static func detect(arguments: [String]) -> CodingAgent? {
        guard let command = arguments.first else { return nil }
        if let agent = Self(rawValue: commandName(command)) {
            return agent
        }
        guard scriptRunners.contains(commandName(command)),
              let script = arguments.dropFirst().first(where: { !$0.hasPrefix("-") })
        else { return nil }
        return Self(rawValue: commandName(script)) ?? agent(inPackagePath: script)
    }

    /// 窗格標題列上顯示的標題：拿掉 AI CLI 自己加在標題前的狀態符號（例如 Claude Code 的 `✳`、工作中的轉圈符號），
    /// 因為標題列已經用 icon 標示正在使用的 AI，再顯示一次會變成兩個圖示。
    ///
    /// 只拿掉「非 ASCII、非文字數字的單一字元＋空白」；ASCII 符號（如 `* notes`）可能是標題本身，保留。
    func headerTitle(from title: String) -> String {
        guard let first = title.first, title.dropFirst().first?.isWhitespace == true, Self.isStatusGlyph(first)
        else { return title }
        let rest = title.dropFirst().drop(while: \.isWhitespace)
        return rest.isEmpty ? title : String(rest)
    }

    /// AI CLI 加在標題前的狀態符號：非 ASCII、不是文字也不是數字的字元（例如 `✳`、`◐`）。
    static func isStatusGlyph(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy {
            !$0.isASCII && !$0.properties.isAlphabetic && $0.properties.numericType == nil
        }
    }

    private static let scriptRunners: Set<String> = ["node", "bun", "deno"]

    private static let packageNames: [String: CodingAgent] = [
        "@anthropic-ai/claude-code": .claude,
        "@openai/codex": .codex,
        "@github/copilot": .copilot,
    ]

    private static func agent(inPackagePath path: String) -> CodingAgent? {
        packageNames.first { path.contains("/node_modules/\($0.key)/") }?.value
    }

    /// 路徑最後一段，去掉 JavaScript 副檔名。
    private static func commandName(_ path: String) -> String {
        var name = (path as NSString).lastPathComponent
        for suffix in [".js", ".mjs", ".cjs"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
        }
        return name
    }
}
