import AppKit

/// Commit 分頁：作者、時間、refs、SHA、parents、完整訊息與變更檔案清單。
///
/// 整頁是一個唯讀的 NSTextView，文字都能選取與拷貝；parent 與檔案是連結，點了交給 `onSelectParent`／`onSelectChange`。
@MainActor
final class GitCommitDetailPane: NSObject, NSTextViewDelegate {
    private let pane = GitTextPane(wraps: true)
    private var changes: [GitFileChange] = []

    var view: NSView { pane.scrollView }
    var onSelectParent: ((String) -> Void)?
    var onSelectChange: ((GitFileChange) -> Void)?

    private static let linkScheme = "splex-git"
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .medium
        return formatter
    }()

    override init() {
        super.init()
        pane.textView.delegate = self
        pane.textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        pane.textView.setAccessibilityLabel("Commit 詳情")
    }

    func showMessage(_ message: String) {
        changes = []
        pane.showMessage(message)
    }

    func show(_ detail: GitCommitDetail) {
        changes = detail.changes
        let commit = detail.commit
        let text = NSMutableAttributedString()

        appendField("作者", value: plain("\(commit.authorName)  ") + secondary("<\(commit.authorEmail)>"), to: text)
        appendField("時間", value: plain(Self.dateFormatter.string(from: commit.authorDate)), to: text)
        if !commit.decorations.isEmpty {
            let refs = commit.decorations.map(\.name).joined(separator: "   ")
            appendField("Refs", value: NSAttributedString(string: refs, attributes: [
                .font: Typography.textEmphasized, .foregroundColor: NSColor.labelColor,
            ]), to: text)
        }
        appendField("SHA", value: code(commit.sha), to: text)
        if !commit.parents.isEmpty {
            let parents = NSMutableAttributedString()
            for (index, parent) in commit.parents.enumerated() {
                if index > 0 { parents.append(plain("   ")) }
                parents.append(link(String(parent.prefix(7)), target: "commit/\(parent)"))
            }
            appendField("Parents", value: parents, to: text)
        }

        text.append(plain("\n"))
        text.append(NSAttributedString(string: detail.message + "\n\n", attributes: [
            .font: GitStyle.code, .foregroundColor: NSColor.labelColor,
        ]))

        text.append(NSAttributedString(string: "變更檔案（\(detail.changes.count)）\n", attributes: [
            .font: Typography.textEmphasized, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        if detail.changes.isEmpty {
            text.append(secondary("沒有檔案變更。\n"))
        }
        for (index, change) in detail.changes.enumerated() {
            let line = NSMutableAttributedString(attributedString: gitFileChangeTitle(change))
            line.addAttribute(.link, value: "\(Self.linkScheme)://file/\(index)", range: NSRange(location: 0, length: line.length))
            text.append(line)
            text.append(plain("\n"))
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 72)]
        paragraph.headIndent = 0
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        pane.show(text)
    }

    // MARK: - NSTextViewDelegate

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)),
              url.scheme == Self.linkScheme
        else { return false }
        let target = url.lastPathComponent
        switch url.host {
        case "commit":
            onSelectParent?(target)
        case "file":
            if let index = Int(target), changes.indices.contains(index) { onSelectChange?(changes[index]) }
        default:
            return false
        }
        return true
    }

    // MARK: - 文字

    /// 欄位名稱用小字次要色，與 Fork 一樣靠左對齊在固定的 tab 位置。
    private func appendField(_ name: String, value: NSAttributedString, to text: NSMutableAttributedString) {
        text.append(NSAttributedString(string: name.uppercased() + "\t", attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        text.append(value)
        text.append(plain("\n"))
    }

    private func plain(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor])
    }

    private func secondary(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }

    private func code(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: Typography.data, .foregroundColor: NSColor.labelColor])
    }

    private func link(_ title: String, target: String) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: Typography.data, .link: "\(Self.linkScheme)://\(target)",
        ])
    }
}

private func + (lhs: NSAttributedString, rhs: NSAttributedString) -> NSAttributedString {
    let result = NSMutableAttributedString(attributedString: lhs)
    result.append(rhs)
    return result
}
