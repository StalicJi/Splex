import Foundation

enum GitLabPrompt {
    static func text(for item: GitLabItem) -> String {
        var lines = [
            "請處理這張 \(item.source.displayName) 單：",
            "\(item.ref)（\(item.kind.title)）\(item.title)",
            item.webURL,
        ]
        if let description = item.description,
           !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines += ["", "描述：", description]
        }
        return lines.joined(separator: "\n")
    }
}
