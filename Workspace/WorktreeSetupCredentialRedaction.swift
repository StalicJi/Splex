import Foundation

enum WorktreeSetupCredentialRedaction {
    private static let placeholder = "[已遮蔽]"

    private static let privateKey = try! NSRegularExpression(
        pattern: #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----[\s\S]*?(?:-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----|\z)"#)

    private static let assignedValue = try! NSRegularExpression(
        pattern: #"""
        (?:
            \bauthorization["']?\h*:\h*(?:(?:bearer|basic|token|negotiate)\h+)?
            | \bbearer\h+
            | \b(?:password|passwd|(?:(?:access|refresh)[_-]?)?token|(?:client[_-]?)?secret|api[_-]?key)["']?\h*[:=]\h*
        )
        (
            "(?:\\[^\r\n]|[^"\\\r\n])*"
            | '(?:\\[^\r\n]|[^'\\\r\n])*'
            | [^\s'"{},;\[\]]+
        )
        """#,
        options: [.caseInsensitive, .allowCommentsAndWhitespace])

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
        return prefixedToken.stringByReplacingMatches(
            in: withoutAssignments, range: NSRange(withoutAssignments.startIndex..., in: withoutAssignments),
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
