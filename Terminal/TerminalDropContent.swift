import AppKit

/// 拖放到終端機的內容轉成要輸入的文字，與 Ghostty macOS App 的行為一致：
/// - 檔案：輸入跳脫後的路徑，多個檔案以空白分隔（例如 Claude Code 會把圖片路徑當成附件）。
/// - 網址、文字：直接輸入。
///
/// 只產生文字，不會加上 Return；送進終端機後由使用者決定是否執行。
enum TerminalDropContent {
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string]

    /// 在 shell 中有特殊意義、需要在前面加反斜線的字元。
    private static let shellSpecialCharacters = Set(#"\ ()[]{}<>"'`!#$&;|*?~"# + "\t")

    /// 依檔案 → 網址 → 文字的順序取第一種可用的內容；都沒有時回傳 nil。
    static func text(from pasteboard: NSPasteboard) -> String? {
        if let text = objectText(from: pasteboard) { return text }
        if let string = pasteboard.string(forType: .string), !string.isEmpty { return string }
        return nil
    }

    static func objectText(from pasteboard: NSPasteboard) -> String? {
        let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !fileURLs.isEmpty {
            return fileURLs.map { shellEscaped($0.path) }.joined(separator: " ")
        }
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first {
            return url.absoluteString
        }
        return nil
    }

    static func shellEscaped(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if shellSpecialCharacters.contains(character) {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }
}
