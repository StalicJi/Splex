import Foundation

/// 環境變數與多行文字（`KEY=VALUE`，類似 .env 檔）之間的轉換，供設定畫面編輯使用。
///
/// 規則：
/// - 空行與 `#` 開頭的行忽略；行首可以有 `export `。
/// - 名稱只能是英文字母、數字與底線，且不能以數字開頭（POSIX Shell 可使用的名稱）。
/// - 值保留原樣（包含 `=`），前後成對的 `"` 或 `'` 會移除；同一個名稱出現兩次視為錯誤。
enum EnvironmentText {
    enum ParseError: LocalizedError, Equatable {
        case missingEqualsSign(line: Int)
        case invalidName(String, line: Int)
        case duplicateName(String, line: Int)

        var errorDescription: String? {
            switch self {
            case .missingEqualsSign(let line):
                "第 \(line) 行缺少「=」，格式應為 NAME=value。"
            case .invalidName(let name, let line):
                "第 \(line) 行的名稱「\(name)」不合法：只能使用英文字母、數字與底線，且不能以數字開頭。"
            case .duplicateName(let name, let line):
                "第 \(line) 行的「\(name)」重複定義。"
            }
        }
    }

    static func parse(_ text: String) throws -> [String: String] {
        var environment: [String: String] = [:]
        for (index, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let lineNumber = index + 1
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") {
                line = String(line.dropFirst("export ".count))
            }
            guard let separator = line.firstIndex(of: "=") else {
                throw ParseError.missingEqualsSign(line: lineNumber)
            }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces)
            guard isValidName(name) else { throw ParseError.invalidName(name, line: lineNumber) }
            guard environment[name] == nil else { throw ParseError.duplicateName(name, line: lineNumber) }
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            environment[name] = unquoted(value)
        }
        return environment
    }

    /// 依名稱排序輸出。只有引號能保留直接輸出會失去的內容時，才加一層引號。
    static func format(_ environment: [String: String]) -> String {
        environment.sorted { $0.key < $1.key }.map { name, value in
            let line = "\(name)=\(value)"
            let quotedLine = "\(name)=\"\(value)\""
            if (try? parse(line)[name]) != value, (try? parse(quotedLine)[name]) == value {
                return quotedLine
            }
            return line
        }.joined(separator: "\n")
    }

    private static func isValidName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && ($0 == "_" || CharacterSet.alphanumerics.contains($0)) }
    }

    private static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
