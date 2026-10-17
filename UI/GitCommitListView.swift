import AppKit

/// Commit 清單：標籤＋標題、作者、短 SHA、時間四欄。捲到接近底部時呼叫 `onNeedsMore` 分頁載入。
@MainActor
final class GitCommitListView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scrollView = NSScrollView()
    let table = NSTableView()

    var onSelect: ((GitCommit?) -> Void)?
    var onNeedsMore: (() -> Void)?

    private(set) var commits: [GitCommit] = []
    /// 剩下這麼多列還沒顯示時就先載入下一批，捲動時不會停頓。
    private static let prefetchDistance = 50

    private enum Column: String, CaseIterable {
        case subject, author, sha, date

        var title: String {
            switch self {
            case .subject: "訊息"
            case .author: "作者"
            case .sha: "SHA"
            case .date: "時間"
            }
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    override init() {
        super.init()
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            switch column {
            case .subject:
                tableColumn.minWidth = 200
                tableColumn.resizingMask = .autoresizingMask
            case .author:
                tableColumn.width = 140
            case .sha:
                tableColumn.width = 72
            case .date:
                tableColumn.width = 150
            }
            table.addTableColumn(tableColumn)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = GitStyle.rowHeight
        table.usesAlternatingRowBackgroundColors = true
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.intercellSpacing = NSSize(width: Spacing.small, height: 0)
        if #available(macOS 11.0, *) { table.style = .fullWidth }
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Commit 清單")

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
    }

    func setCommits(_ commits: [GitCommit]) {
        self.commits = commits
        table.reloadData()
    }

    func appendCommits(_ more: [GitCommit]) {
        let start = commits.count
        commits += more
        table.insertRows(at: IndexSet(start..<commits.count), withAnimation: [])
    }

    var selectedCommit: GitCommit? {
        commits.indices.contains(table.selectedRow) ? commits[table.selectedRow] : nil
    }

    /// 選取並捲到指定的 commit；不在清單中時回傳 false。
    @discardableResult
    func select(sha: String) -> Bool {
        guard let row = commits.firstIndex(where: { $0.sha == sha }) else { return false }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        return true
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        commits.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row >= commits.count - Self.prefetchDistance { onNeedsMore?() }
        guard let identifier = tableColumn?.identifier, let column = Column(rawValue: identifier.rawValue) else {
            return nil
        }
        let commit = commits[row]
        switch column {
        case .subject:
            return subjectCell(for: commit)
        case .author:
            return textCell(commit.authorName, font: Typography.text, color: .labelColor)
        case .sha:
            return textCell(commit.shortSHA, font: Typography.data, color: .secondaryLabelColor)
        case .date:
            return textCell(Self.dateFormatter.string(from: commit.authorDate), font: Typography.text,
                            color: .secondaryLabelColor)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onSelect?(selectedCommit)
    }

    // MARK: - 儲存格

    /// 標籤放在標題前面，跟 Fork 一樣；merge commit 的標題用次要文字色，一般 commit 才是主要內容。
    private func subjectCell(for commit: GitCommit) -> NSView {
        let subject = NSTextField(labelWithString: commit.subject)
        subject.font = Typography.text
        subject.textColor = commit.parents.count > 1 ? .secondaryLabelColor : .labelColor
        subject.lineBreakMode = .byTruncatingTail
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let badges = commit.decorations.map { GitBadgeView($0) as NSView }
        let stack = NSStackView(views: badges + [subject])
        stack.spacing = Spacing.tight
        stack.alignment = .centerY
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.staticText)
        let refs = commit.decorations.map(\.name).joined(separator: "、")
        stack.setAccessibilityLabel(refs.isEmpty ? commit.subject : "\(refs)：\(commit.subject)")
        return stack
    }

    private func textCell(_ text: String, font: NSFont, color: NSColor) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        let cell = NSTableCellView()
        cell.textField = label
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
