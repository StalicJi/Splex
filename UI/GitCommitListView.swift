import AppKit

/// Commit 日誌：依日期分組（今天／昨天／日期），每筆 commit 一列一行，像終端機的 `git log --oneline --graph`：
/// 分支圖、短 SHA、refs、標題、作者、時間。refs 可以點，切到那個分支檢視；清單有焦點時按 `b` 打開分支面板。
/// 捲到接近底部時呼叫 `onNeedsMore` 分頁載入。
@MainActor
final class GitCommitListView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scrollView = NSScrollView()
    let table = GitCommitTableView()

    var onSelect: ((GitCommit?) -> Void)?
    var onNeedsMore: (() -> Void)?
    /// 點了 commit 上的分支或 tag。
    var onSelectRef: ((GitDecoration) -> Void)?
    /// 清單有焦點時按 `b`。
    var onOpenBranchPicker: (() -> Void)? {
        get { table.onOpenBranchPicker }
        set { table.onOpenBranchPicker = newValue }
    }

    private(set) var commits: [GitCommit] = []
    /// 每筆 commit 的分支圖；layout 保留 lane 狀態，分頁載入時接著算。
    private var graphRows: [GitGraphRow] = []
    private var graphLayout = GitGraphLayout()
    /// 表格的列：日期標題與 commit 交錯，commit 用索引指回 `commits`。
    private var rows: [Row] = []
    private var visibleLanes = 1
    /// lane 太多時只畫前幾條，避免分支圖把訊息擠掉。
    private static let maximumVisibleLanes = 12
    /// 剩下這麼多列還沒顯示時就先載入下一批，捲動時不會停頓。
    private static let prefetchDistance = 50
    static let commitRowHeight: CGFloat = 26
    static let dayRowHeight: CGFloat = 24
    /// 作者欄寬：約 11 個英文字或 6 個中文字。
    static let authorColumnWidth: CGFloat = 80

    private enum Row {
        case day(String, firstCommit: Int)
        case commit(Int)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    /// 24 小時制（`23:12`）：比「晚上11:12」短，標題多一點空間；日期在分組標題上。
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    override init() {
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("commit"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        // inset 樣式：選取列是系統的圓角底；列本身固定不強調（`GitCommitTableRowView`），永遠是無彩灰底。
        if #available(macOS 11.0, *) { table.style = .inset }
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Commit 清單")

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
    }

    func setCommits(_ commits: [GitCommit]) {
        self.commits = commits
        graphLayout = GitGraphLayout()
        graphRows = graphLayout.rows(for: commits)
        rows = []
        appendRows(forCommitsFrom: 0)
        visibleLanes = Self.lanes(in: graphRows)
        table.reloadData()
    }

    func appendCommits(_ more: [GitCommit]) {
        let startRow = rows.count
        let startCommit = commits.count
        commits += more
        graphRows += graphLayout.rows(for: more)
        appendRows(forCommitsFrom: startCommit)
        let lanes = Self.lanes(in: graphRows)
        if lanes != visibleLanes {
            // 分支圖變寬時已經顯示的列也要重畫；reloadData 會保留選取。
            visibleLanes = lanes
            table.reloadData()
        } else {
            table.insertRows(at: IndexSet(startRow..<rows.count), withAnimation: [])
        }
    }

    /// 和前一筆 commit 不是同一天時插入日期標題。
    private func appendRows(forCommitsFrom start: Int) {
        let calendar = Calendar.current
        for index in start..<commits.count {
            let date = commits[index].authorDate
            if index == 0 || !calendar.isDate(date, inSameDayAs: commits[index - 1].authorDate) {
                rows.append(.day(Self.dayFormatter.string(from: date), firstCommit: index))
            }
            rows.append(.commit(index))
        }
    }

    private static func lanes(in graphRows: [GitGraphRow]) -> Int {
        min(graphRows.map(\.laneCount).max() ?? 1, maximumVisibleLanes)
    }

    var selectedCommit: GitCommit? {
        guard rows.indices.contains(table.selectedRow), case .commit(let index) = rows[table.selectedRow] else { return nil }
        return commits[index]
    }

    /// 選取並捲到指定的 commit；不在清單中時回傳 false。
    @discardableResult
    func select(sha: String) -> Bool {
        guard let commitIndex = commits.firstIndex(where: { $0.sha == sha }),
              let row = rows.firstIndex(where: { if case .commit(commitIndex) = $0 { true } else { false } })
        else { return false }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        return true
    }

    /// 把選取的 commit 捲到清單最上面；下面的內容不夠、捲不到時回傳 false（已捲到底）。
    @discardableResult
    func scrollSelectionToTop() -> Bool {
        guard table.selectedRow >= 0 else { return false }
        // 剛插入的列還沒排版時，表格高度不對，會捲不到位。
        scrollView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let top = table.rect(ofRow: table.selectedRow).minY
        let wanted = NSRect(origin: NSPoint(x: clip.bounds.minX, y: top), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        scrollView.reflectScrolledClipView(clip)
        return abs(table.rect(ofRow: table.selectedRow).minY - clip.bounds.minY) < 1
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .day = rows[row] { Self.dayRowHeight } else { Self.commitRowHeight }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        GitCommitTableRowView()
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .commit = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row >= rows.count - Self.prefetchDistance { onNeedsMore?() }
        let graphWidth = GitGraphCellView.width(forLanes: visibleLanes)
        switch rows[row] {
        case .day(let title, let firstCommit):
            return GitCommitDayRowView(
                title: title, graph: GitGraphCellView(passingAbove: graphRows[firstCommit]), graphWidth: graphWidth)
        case .commit(let index):
            let commit = commits[index]
            let graph = GitGraphCellView(row: graphRows[index], isHead: commit.decorations.contains { $0.isHead })
            let rowView = GitCommitRowView(
                commit: commit, time: Self.timeFormatter.string(from: commit.authorDate), graph: graph, graphWidth: graphWidth)
            rowView.onSelectRef = { [weak self] decoration in self?.onSelectRef?(decoration) }
            return rowView
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onSelect?(selectedCommit)
    }
}

/// 選取底色固定用無彩灰（和 Splex Tab、Sidebar 選取同一個語法）：強調色底會讓列裡的次要色文字對比不足，
/// 而一列裡有多個 label，逐一切換顏色不划算。One Plate Rule 也只把有色色塊留給 WAIT。
@MainActor
private final class GitCommitTableRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

/// commit 清單的表格：清單有焦點時按 `b`（不帶修飾鍵）打開分支面板，跟 tig 的習慣一樣。
@MainActor
final class GitCommitTableView: NSTableView {
    var onOpenBranchPicker: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if modifiers.isEmpty, event.charactersIgnoringModifiers == "b", let onOpenBranchPicker {
            onOpenBranchPicker()
            return
        }
        super.keyDown(with: event)
    }
}

/// 一筆 commit 一行：分支圖、短 SHA（等寬灰字）、第一個 ref（等寬連結色，可以點；其餘寫 +N）、標題（conventional commit 前綴粗體）、
/// 作者（固定欄寬，一眼看出是誰；使用者 2026-11-22 決定）、時間。
@MainActor
private final class GitCommitRowView: NSTableCellView {
    var onSelectRef: ((GitDecoration) -> Void)?

    init(commit: GitCommit, time: String, graph: GitGraphCellView, graphWidth: CGFloat) {
        super.init(frame: .zero)
        // merge commit 的標題用次要文字色，一般 commit 才是主要內容。
        let subject = NSTextField(labelWithAttributedString: gitSubjectTitle(
            commit.subject, color: commit.parents.count > 1 ? .secondaryLabelColor : .labelColor))
        subject.lineBreakMode = .byTruncatingTail
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subject.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField = subject

        let sha = Typography.dataLabel(commit.shortSHA)
        let date = Typography.dataLabel(time)
        // 作者欄固定 80pt，每一列上下對齊；偏好寬度的優先權要比標題的抗壓縮高，否則標題太長時會被壓成文字寬度。
        // 整列放不下（日誌欄最窄時）才縮。太長從尾端截斷，完整名字在 tooltip。
        let author = Typography.dataLabel(commit.authorName)
        author.lineBreakMode = .byTruncatingTail
        author.toolTip = "\(commit.authorName) <\(commit.authorEmail)>"
        author.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        author.setContentHuggingPriority(.defaultLow - 3, for: .horizontal)
        author.widthAnchor.constraint(lessThanOrEqualToConstant: GitCommitListView.authorColumnWidth).isActive = true
        let authorWidth = author.widthAnchor.constraint(equalToConstant: GitCommitListView.authorColumnWidth)
        authorWidth.priority = .defaultLow + 2
        authorWidth.isActive = true
        // 只顯示第一個 ref（HEAD 所在分支排最前面），其餘寫成 +N，標題才有空間；完整清單在 tooltip 與 commit 卡片。
        var refs: [NSView] = commit.decorations.prefix(1).map { decoration in
            let button = GitRefButton(decoration)
            button.onSelect = { [weak self] decoration in self?.onSelectRef?(decoration) }
            // 最窄時先截短 ref，SHA 與時間留著。
            button.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
            return button
        }
        let hiddenRefs = commit.decorations.dropFirst()
        if !hiddenRefs.isEmpty {
            let more = Typography.dataLabel("+\(hiddenRefs.count)")
            more.toolTip = hiddenRefs.map(GitRefButton.text).joined(separator: "\n")
            more.setContentHuggingPriority(.required, for: .horizontal)
            more.setContentCompressionResistancePriority(.required, for: .horizontal)
            refs.append(more)
        }
        let line = NSStackView(views: [sha] + refs + [subject, author, date])
        line.spacing = Spacing.small
        line.setHuggingPriority(.defaultLow, for: .horizontal)
        for view in [sha, date] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        for subview in [graph, line] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            graph.leadingAnchor.constraint(equalTo: leadingAnchor),
            graph.topAnchor.constraint(equalTo: topAnchor),
            graph.bottomAnchor.constraint(equalTo: bottomAnchor),
            graph.widthAnchor.constraint(equalToConstant: graphWidth),
            line.leadingAnchor.constraint(equalTo: graph.trailingAnchor, constant: Spacing.tight),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.small),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        let refNames = commit.decorations.map(\.name).joined(separator: "、")
        let summary = "\(commit.subject)，\(commit.authorName)，\(time)，\(commit.shortSHA)"
        setAccessibilityLabel(refNames.isEmpty ? summary : "\(refNames)：\(summary)")
        toolTip = "\(commit.subject)\n\(commit.shortSHA)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitCommitRowView 不支援從 Interface Builder 建立")
    }
}

/// 日期分組標題：11pt 粗體灰字（比區段標題小一階），文字和下面 commit 的 SHA 對齊；分支圖照常穿過。
@MainActor
private final class GitCommitDayRowView: NSTableCellView {
    init(title: String, graph: GitGraphCellView, graphWidth: CGFloat) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        textField = label
        for subview in [graph, label] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            graph.leadingAnchor.constraint(equalTo: leadingAnchor),
            graph.topAnchor.constraint(equalTo: topAnchor),
            graph.bottomAnchor.constraint(equalTo: bottomAnchor),
            graph.widthAnchor.constraint(equalToConstant: graphWidth),
            label.leadingAnchor.constraint(equalTo: graph.trailingAnchor, constant: Spacing.tight),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.small),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.tight),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitCommitDayRowView 不支援從 Interface Builder 建立")
    }
}
