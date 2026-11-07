import Foundation

/// 讀 `~/.ssh/config` 的 `Host` 清單，供連線 sheet 的下拉選單使用。
enum SSHConfigHosts {
    /// 檔案不存在或讀不到時回傳空陣列。
    static func load(path: String = "~/.ssh/config") -> [String] {
        let expanded = (path as NSString).expandingTildeInPath
        guard let text = try? String(contentsOfFile: expanded, encoding: .utf8) else { return [] }
        return hosts(fromConfigText: text)
    }

    /// 含 `*`、`?`、`!` 的是比對樣式，不是可連線的名稱，略過。
    static func hosts(fromConfigText text: String) -> [String] {
        var seen = Set<String>()
        var hosts: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            for host in hostNames(inLine: line) where seen.insert(host).inserted {
                hosts.append(host)
            }
        }
        return hosts
    }

    /// 支援 `Host a b`、`host<Tab>c`、`Host=d`；`HostName` 等其他關鍵字不算。從第一個 `#` 起是註解（`Host foo # 公司`）。
    private static func hostNames(inLine line: Substring) -> [String] {
        let trimmed = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("host") else { return [] }
        let rest = trimmed.dropFirst("host".count)
        guard let first = rest.first, first == "=" || first.isWhitespace else { return [] }
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "="))
        let isPattern: (String) -> Bool = { $0.contains(where: { "*?!".contains($0) }) }
        return rest.components(separatedBy: separators)
            .filter { !$0.isEmpty && !isPattern($0) }
    }
}
