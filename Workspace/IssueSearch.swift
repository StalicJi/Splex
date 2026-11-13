import Foundation

/// 「我的單」清單搜尋框的比對規則。開著與已關閉的單一樣比對，不受收合狀態影響。
enum IssueSearch {
    /// 有非空白文字才算在搜尋；只有空白時視同沒輸入。
    static func isActive(_ query: String) -> Bool {
        !terms(of: query).isEmpty
    }

    /// 每個以空白分隔的關鍵字都要符合（AND）；單一關鍵字比對標題、`#編號` 與標籤，不分大小寫。
    /// `#編號` 只取 ref 的 `#` 之後，所以 `68` 和 `#68` 都找得到，專案路徑不參與比對。
    static func matches(_ item: GitLabItem, query: String) -> Bool {
        let reference = GitLabSections.shortReference(of: item)
        return terms(of: query).allSatisfy { term in
            ([item.title, reference] + item.labels).contains { $0.range(of: term, options: .caseInsensitive) != nil }
        }
    }

    /// 篩選後重新分段：沒有符合的類型段不出現，段內順序和沒篩選時一樣。
    static func sections(of items: [GitLabItem], matching query: String) -> [GitLabSection] {
        GitLabSections.make(items.filter { matches($0, query: query) })
    }

    private static func terms(of query: String) -> [Substring] {
        query.split(whereSeparator: \.isWhitespace)
    }
}
