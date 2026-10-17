import AppKit

/// Changes 分頁：左邊是變更檔案清單，右邊是選取檔案的上色 diff。
@MainActor
final class GitChangesPane: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSView()

    private let fileTable = NSTableView()
    private let diffPane = GitTextPane(wraps: false)
    private let diffRequest = LatestRequest()
    private var repository: GitRepository?
    private var detail: GitCommitDetail?

    override init() {
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.resizingMask = .autoresizingMask
        fileTable.addTableColumn(column)
        fileTable.headerView = nil
        fileTable.rowHeight = GitStyle.rowHeight
        // 理由同 File Tree：給初始寬度並只調整最後一欄。
        column.width = 260
        fileTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        if #available(macOS 11.0, *) { fileTable.style = .fullWidth }
        fileTable.dataSource = self
        fileTable.delegate = self
        fileTable.setAccessibilityLabel("變更檔案")
        let fileScroll = NSScrollView()
        fileScroll.documentView = fileTable
        fileScroll.hasVerticalScroller = true
        fileScroll.borderType = .noBorder

        diffPane.textView.setAccessibilityLabel("差異")
        layoutSideBySide(in: view, leading: fileScroll, trailing: diffPane.scrollView)
    }

    func show(_ detail: GitCommitDetail?, repository: GitRepository?) {
        self.detail = detail
        self.repository = repository
        diffRequest.cancel()
        fileTable.reloadData()
        if let first = detail?.changes.first {
            select(first)
        } else {
            diffPane.showMessage(detail == nil ? "" : "這個 commit 沒有檔案變更。")
        }
    }

    /// 分頁隱藏時表格寬度是 0，欄寬要在顯示後才能算對。
    func sizeColumnToFit() {
        view.layoutSubtreeIfNeeded()
        fileTable.sizeLastColumnToFit()
    }

    func showMessage(_ message: String) {
        detail = nil
        diffRequest.cancel()
        fileTable.reloadData()
        diffPane.showMessage(message)
    }

    func select(_ change: GitFileChange) {
        guard let row = detail?.changes.firstIndex(of: change) else { return }
        fileTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        fileTable.scrollRowToVisible(row)
        loadDiff(for: change)
    }

    private func loadDiff(for change: GitFileChange) {
        guard let repository, let commit = detail?.commit else { return }
        diffPane.showMessage("讀取中…")
        diffRequest.start({ try await repository.diff(of: change, in: commit) }) { [weak self] result in
            switch result {
            case .success(let diff): self?.diffPane.show(GitDiffRenderer.attributedString(for: diff))
            case .failure(let error): self?.diffPane.showMessage(GitStyle.message(for: error))
            }
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        detail?.changes.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let change = detail?.changes[row] else { return nil }
        // 路徑太長時從前面截斷，保留檔名；屬性字串要自己帶段落樣式，label 的 lineBreakMode 不會套用。
        let title = NSMutableAttributedString(attributedString: gitFileChangeTitle(change))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingHead
        title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: title.length))
        let label = NSTextField(labelWithAttributedString: title)
        label.maximumNumberOfLines = 1
        label.toolTip = change.path
        let cell = NSTableCellView()
        cell.textField = label
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Spacing.tight),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let changes = detail?.changes, changes.indices.contains(fileTable.selectedRow) else { return }
        loadDiff(for: changes[fileTable.selectedRow])
    }
}
