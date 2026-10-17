import Foundation

/// diff 檢視器的語法上色：依副檔名決定語言，逐行切出關鍵字、字串、註解、數字、型別。
///
/// 這不是完整的語法分析，只用簡單規則掃過一行，少見寫法偶爾會上錯色；跨行的區塊註解與字串只會上到同一行為止。
/// 範圍用 UTF-16 位移，可以直接套到 NSAttributedString。
enum GitSyntaxLanguage: Sendable, Equatable {
    case swift, typescript, json, markdown, shell, yaml, python, go

    static func forPath(_ path: String) -> GitSyntaxLanguage? {
        switch (path as NSString).pathExtension.lowercased() {
        case "swift": .swift
        case "ts", "tsx", "js", "jsx", "mjs", "cjs": .typescript
        case "json": .json
        case "md", "markdown": .markdown
        case "sh", "bash", "zsh": .shell
        case "yml", "yaml": .yaml
        case "py": .python
        case "go": .go
        default: nil
        }
    }

    fileprivate var lineComment: String? {
        switch self {
        case .swift, .typescript, .go: "//"
        case .shell, .yaml, .python: "#"
        case .json, .markdown: nil
        }
    }

    fileprivate var hasBlockComments: Bool {
        self == .swift || self == .typescript || self == .go
    }

    fileprivate var quotes: Set<UInt16> {
        switch self {
        case .swift, .json: [34]
        case .typescript, .go: [34, 39, 96]
        case .python, .shell, .yaml: [34, 39]
        case .markdown: []
        }
    }

    /// 大寫開頭的識別字當成型別（Swift、TS、Go、Python 的慣例）。
    fileprivate var colorsCapitalizedTypes: Bool {
        self == .swift || self == .typescript || self == .go || self == .python
    }

    fileprivate var keywords: Set<String> {
        switch self {
        case .swift: [
            "import", "class", "struct", "enum", "protocol", "extension", "func", "let", "var", "if", "else", "guard",
            "return", "switch", "case", "default", "for", "in", "while", "repeat", "break", "continue", "throw",
            "throws", "try", "catch", "do", "defer", "async", "await", "private", "fileprivate", "internal", "public",
            "open", "static", "final", "override", "init", "deinit", "self", "Self", "super", "true", "false", "nil",
            "where", "as", "is", "some", "any", "typealias", "lazy", "weak", "unowned", "mutating", "inout", "@MainActor",
        ]
        case .typescript: [
            "import", "export", "from", "default", "function", "const", "let", "var", "if", "else", "return", "switch",
            "case", "for", "of", "in", "while", "do", "break", "continue", "throw", "try", "catch", "finally", "new",
            "class", "extends", "implements", "interface", "type", "enum", "async", "await", "this", "true", "false",
            "null", "undefined", "typeof", "instanceof", "as", "readonly", "public", "private", "protected", "static",
        ]
        case .go: [
            "package", "import", "func", "var", "const", "type", "struct", "interface", "map", "chan", "if", "else",
            "for", "range", "return", "switch", "case", "default", "go", "defer", "select", "break", "continue",
            "true", "false", "nil",
        ]
        case .python: [
            "import", "from", "as", "def", "class", "return", "if", "elif", "else", "for", "in", "while", "try",
            "except", "finally", "raise", "with", "yield", "lambda", "pass", "break", "continue", "and", "or", "not",
            "is", "None", "True", "False", "async", "await", "self",
        ]
        case .shell: [
            "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac", "function",
            "return", "export", "local", "set", "source",
        ]
        case .json, .yaml: ["true", "false", "null"]
        case .markdown: []
        }
    }
}

struct GitSyntaxToken: Equatable, Sendable {
    enum Kind: Sendable { case keyword, string, comment, number, type }

    let kind: Kind
    /// UTF-16 位移。
    let range: Range<Int>
}

enum GitSyntaxHighlighter {
    static func tokens(in line: String, language: GitSyntaxLanguage) -> [GitSyntaxToken] {
        let units = Array(line.utf16)
        if language == .markdown { return markdownTokens(units) }
        var tokens: [GitSyntaxToken] = []
        var index = 0
        if language == .yaml, let key = yamlKey(units) {
            tokens.append(GitSyntaxToken(kind: .type, range: key))
            index = key.upperBound
        }
        let lineComment = language.lineComment.map { Array($0.utf16) }
        let quotes = language.quotes

        while index < units.count {
            let unit = units[index]
            if let lineComment, matches(lineComment, in: units, at: index) {
                tokens.append(GitSyntaxToken(kind: .comment, range: index..<units.count))
                break
            }
            if language.hasBlockComments, matches([47, 42], in: units, at: index) {
                let end = find([42, 47], in: units, from: index + 2).map { $0 + 2 } ?? units.count
                tokens.append(GitSyntaxToken(kind: .comment, range: index..<end))
                index = end
                continue
            }
            if quotes.contains(unit) {
                let end = stringEnd(units, from: index, quote: unit)
                // JSON 與 YAML 的 key（字串後面接冒號）用型別色，和值區分。
                let isKey = (language == .json || language == .yaml) && nextNonSpace(units, from: end) == 58
                tokens.append(GitSyntaxToken(kind: isKey ? .type : .string, range: index..<end))
                index = end
                continue
            }
            if isDigit(unit), index == 0 || !isIdentifier(units[index - 1]),
               language != .yaml || isStandaloneYAMLScalar(units, from: index) {
                var end = index + 1
                while end < units.count, isIdentifier(units[end]) || units[end] == 46 { end += 1 }
                tokens.append(GitSyntaxToken(kind: .number, range: index..<end))
                index = end
                continue
            }
            if isIdentifierStart(unit) {
                var end = index + 1
                while end < units.count, isIdentifier(units[end]) { end += 1 }
                let word = String(decoding: units[index..<end], as: UTF16.self)
                if language.keywords.contains(word) {
                    tokens.append(GitSyntaxToken(kind: .keyword, range: index..<end))
                } else if language.colorsCapitalizedTypes, isUppercase(unit) {
                    tokens.append(GitSyntaxToken(kind: .type, range: index..<end))
                }
                index = end
                continue
            }
            index += 1
        }
        return tokens
    }

    /// YAML 的 key：行首（可以有 `- `）到冒號為止，冒號後面要是空白或行尾，例如 `runs-on:`。
    private static func yamlKey(_ units: [UInt16]) -> Range<Int>? {
        var start = 0
        while start < units.count, units[start] == 32 { start += 1 }
        if matches([45, 32], in: units, at: start) { start += 2 }
        guard start < units.count, units[start] != 35, units[start] != 34, units[start] != 39 else { return nil }
        var end = start
        while end < units.count, units[end] != 58, units[end] != 32 { end += 1 }
        guard end > start, end < units.count, units[end] == 58,
              end + 1 == units.count || units[end + 1] == 32 else { return nil }
        return start..<end
    }

    /// YAML 沒有引號的值（例如 `macos-15`）裡的數字不上色，只有整段都是數字時才算。
    private static func isStandaloneYAMLScalar(_ units: [UInt16], from start: Int) -> Bool {
        let separators: Set<UInt16> = [32, 58, 44, 91, 93]
        guard start == 0 || separators.contains(units[start - 1]) else { return false }
        var end = start
        while end < units.count, isDigit(units[end]) || units[end] == 46 { end += 1 }
        return end == units.count || separators.contains(units[end])
    }

    /// Markdown：標題整行當關鍵字，`行內程式碼` 當字串。
    private static func markdownTokens(_ units: [UInt16]) -> [GitSyntaxToken] {
        if units.first == 35 { return [GitSyntaxToken(kind: .keyword, range: 0..<units.count)] }
        var tokens: [GitSyntaxToken] = []
        var index = 0
        while index < units.count {
            if units[index] == 96, let end = find([96], in: units, from: index + 1) {
                tokens.append(GitSyntaxToken(kind: .string, range: index..<(end + 1)))
                index = end + 1
            } else {
                index += 1
            }
        }
        return tokens
    }

    // MARK: - 字元判斷（只看 ASCII，中文等其他字元不上色）

    private static func stringEnd(_ units: [UInt16], from start: Int, quote: UInt16) -> Int {
        var index = start + 1
        while index < units.count {
            if units[index] == 92 { index += 2; continue }  // 反斜線跳脫
            if units[index] == quote { return index + 1 }
            index += 1
        }
        return units.count
    }

    private static func matches(_ pattern: [UInt16], in units: [UInt16], at index: Int) -> Bool {
        index + pattern.count <= units.count && Array(units[index..<(index + pattern.count)]) == pattern
    }

    private static func find(_ pattern: [UInt16], in units: [UInt16], from start: Int) -> Int? {
        guard start < units.count else { return nil }
        return (start..<units.count).first { matches(pattern, in: units, at: $0) }
    }

    private static func nextNonSpace(_ units: [UInt16], from start: Int) -> UInt16? {
        units[min(start, units.count)...].first { $0 != 32 && $0 != 9 }
    }

    private static func isDigit(_ unit: UInt16) -> Bool { (48...57).contains(unit) }
    private static func isUppercase(_ unit: UInt16) -> Bool { (65...90).contains(unit) }
    private static func isIdentifierStart(_ unit: UInt16) -> Bool {
        isUppercase(unit) || (97...122).contains(unit) || unit == 95 || unit == 64 || unit == 36
    }
    private static func isIdentifier(_ unit: UInt16) -> Bool { isIdentifierStart(unit) || isDigit(unit) }
}
