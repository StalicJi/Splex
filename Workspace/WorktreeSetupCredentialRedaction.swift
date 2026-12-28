import Foundation

enum WorktreeSetupCredentialRedaction {
    private static let placeholder = "[已遮蔽]"

    private static let keyStart = #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----"#
    private static let keyEnd = #"-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----"#
    // 輸出尾段可能已截掉開頭。只看到結尾時，從保留文字的開頭遮到該標記。
    private static let privateKey = try! NSRegularExpression(
        pattern: #"\A(?:(?!\#(keyStart))[\s\S])*?\#(keyEnd)|\#(keyStart)[\s\S]*?(?:\#(keyEnd)|\z)"#)

    private static let assignedValue = try! NSRegularExpression(
        pattern: #"""
        (?:
            \bauthorization["']?\h*:\h*(?:(?:bearer|basic|token|negotiate)\h+)?
            | \bbearer\h+
            | \b(?:[a-z0-9]+_)*(?:password|passwd|(?:(?:access|refresh)[-]?)?token|(?:client[-]?)?secret(?:_access_key)?|api[_-]?key)["']?\h*[:=]\h*
            | (?<![\w-])--(?:password|passwd)(?:\h+|=)
        )
        (
            "(?:\\[^\r\n]|[^"\\\r\n])*"
            | '(?:\\[^\r\n]|[^'\\\r\n])*'
            | [^\s'"{},;\[\]]+
        )
        """#,
        options: [.caseInsensitive, .allowCommentsAndWhitespace])

    private static let urlPassword = try! NSRegularExpression(
        pattern: #"(?i)\b[a-z][a-z0-9+.-]*://[^\s:/@]*:([^\s/@]+)@"#)

    private static let prefixedToken = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:gh[po]_|github_pat_|glpat-|sk-|xox[bp]-)[A-Za-z0-9_-]+"#,
        options: .caseInsensitive)

    static func redact(_ text: String) -> String {
        // 保留原有換行，把標記放在區塊末行，取最後 20 行時仍會看到已遮蔽。
        let withoutKeys = replacing(text, matching: privateKey) { block in
            block.filter(\.isNewline) + placeholder
        }
        let withoutAssignments = replacing(withoutKeys, matching: assignedValue, group: 1) { value in
            if let quote = value.first, quote == "\"" || quote == "'" {
                return String(quote) + placeholder + String(quote)
            }
            return placeholder
        }
        let withoutURLPasswords = replacing(withoutAssignments, matching: urlPassword, group: 1) { _ in placeholder }
        return prefixedToken.stringByReplacingMatches(
            in: withoutURLPasswords, range: NSRange(withoutURLPasswords.startIndex..., in: withoutURLPasswords),
            withTemplate: placeholder)
    }

    private static func replacing(
        _ text: String, matching expression: NSRegularExpression, group: Int = 0, with replacement: (String) -> String
    ) -> String {
        let result = NSMutableString(string: text)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            let range = match.range(at: group)
            result.replaceCharacters(in: range, with: replacement(result.substring(with: range)))
        }
        return result as String
    }
}
