import AppKit

/// Commit 日誌：依日期分組（今天／昨天／日期），每筆 commit 一列兩行——分支圖＋標題，下面是短 SHA、作者、時間與 refs。
/// 沒有欄位標題，列的語法和 Sidebar 的 Workspace 列一致。捲到接近底部時呼叫 `onNeedsMore` 分頁載入。
@MainActor
final class GitCommitListView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scrollView = NSScrollView()
    let table = NSTableView()

    var onSelect: ((GitCommit?) -> Void)?
    var onNeedsMore: (() -> Void)?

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
    static let commitRowHeight: CGFloat = 44
    static let dayRowHeight: CGFloat = 28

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

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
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
            return GitCommitRowView(
                commit: commit, time: Self.timeFormatter.string(from: commit.authorDate), graph: graph, graphWidth: graphWidth)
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

/// 一筆 commit：第一行是標題（conventional commit 前綴粗體），第二行是短 SHA、作者、時間，refs 靠右。
@MainActor
private final class GitCommitRowView: NSTableCellView {
    init(commit: GitCommit, time: String, graph: GitGraphCellView, graphWidth: CGFloat) {
        super.init(frame: .zero)
        // merge commit 的標題用次要文字色，一般 commit 才是主要內容。
        let subject = NSTextField(labelWithAttributedString: gitSubjectTitle(
            commit.subject, color: commit.parents.count > 1 ? .secondaryLabelColor : .labelColor))
        subject.lineBreakMode = .byTruncatingTail
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = subject

        let sha = Typography.dataLabel(commit.shortSHA)
        let author = NSTextField(labelWithString: commit.authorName)
        author.font = Typography.text
        author.textColor = .secondaryLabelColor
        author.lineBreakMode = .byTruncatingTail
        author.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let date = NSTextField(labelWithString: time)
        date.font = Typography.text
        date.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let badges = commit.decorations.map { GitBadgeView($0) as NSView }
        let meta = NSStackView(views: [sha, author, date, spacer] + badges)
        meta.spacing = Spacing.small
        meta.setCustomSpacing(Spacing.tight, after: spacer)
        for badge in badges { meta.setCustomSpacing(Spacing.tight, after: badge) }
        meta.setHuggingPriority(.defaultLow, for: .horizontal)

        let lines = NSStackView(views: [subject, meta])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 3
        meta.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true

        for subview in [graph, lines] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            graph.leadingAnchor.constraint(equalTo: leadingAnchor),
            graph.topAnchor.constraint(equalTo: topAnchor),
            graph.bottomAnchor.constraint(equalTo: bottomAnchor),
            graph.widthAnchor.constraint(equalToConstant: graphWidth),
            lines.leadingAnchor.constraint(equalTo: graph.trailingAnchor, constant: Spacing.tight),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.small),
            lines.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        let refs = commit.decorations.map(\.name).joined(separator: "、")
        let summary = "\(commit.subject)，\(commit.authorName)，\(time)，\(commit.shortSHA)"
        setAccessibilityLabel(refs.isEmpty ? summary : "\(refs)：\(summary)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitCommitRowView 不支援從 Interface Builder 建立")
    }
}

/// 日期分組標題：區段標題字型，文字和下面 commit 的標題對齊；分支圖照常穿過。
@MainActor
private final class GitCommitDayRowView: NSTableCellView {
    init(title: String, graph: GitGraphCellView, graphWidth: CGFloat) {
        super.init(frame: .zero)
        let label = Typography.sectionHeader(title)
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
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.tight - 2),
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
