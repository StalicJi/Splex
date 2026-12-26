import AppKit

/// 用編號找 commit 的進度。
enum GitCommitSearch: Equatable {
    /// 打的字不像編號，不找。
    case none
    case searching
    case found([GitCommitMatch])
}

/// 搜尋清單要列出的內容：「Commit」（打了編號才有）、「目前」（HEAD）、「最近檢視」、「本機分支」、「遠端分支」，
/// 可以用文字過濾；過濾時不列「最近檢視」，同一個分支不會出現兩次。
/// 和 View 分開，規則可以單獨測試。
struct GitBranchPickerModel: Equatable {
    struct Item: Equatable {
        /// 給 `git log` 的 ref：`HEAD`、完整名稱（`refs/heads/main`），commit 則是完整 SHA。
        let refName: String
        /// 顯示的文字，例如「HEAD · main」「⎇ feature/x」「origin/main」。
        let title: String
        /// 過濾時比對、符合時加粗的部分（分支名稱）。
        let matchText: String
        /// 右側的說明：「正在檢視」或最後 commit 的相對時間。
        let detail: String?
        let isViewing: Bool
        /// 用編號找到的 commit；分支為 nil。
        var commit: GitCommitMatch? = nil
        /// 本機分支落後遠端幾個 commit（還沒 pull）；0 就不標。
        var behind = 0

        /// 給語音與 tooltip 的說明。
        var behindDescription: String? {
            behind > 0 ? "落後遠端 \(behind) 個 commit，還沒 pull" : nil
        }
    }

    enum Row: Equatable {
        case section(String)
        case item(Item)
        /// 沒有東西可選時的說明。
        case message(String)
    }

    let rows: [Row]

    var items: [Item] {
        rows.compactMap { if case .item(let item) = $0 { item } else { nil } }
    }

    /// `recent` 是這個 repo 最近檢視的 ref（新到舊），已不存在的分支略過。「最近檢視」只是捷徑，
    /// 列在裡面的分支仍留在原本的區段與位置，點過之後不會從原處消失。
    init(
        refs: GitRefs?, selectedRef: String, recent: [String], filter: String,
        commits: GitCommitSearch = .none, now: Date = Date()
    ) {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        // 每次過濾才建一個；formatter 不是 Sendable，不能放成共用的 static。
        let relativeFormatter = RelativeDateTimeFormatter()
        relativeFormatter.unitsStyle = .full
        func matches(_ text: String) -> Bool { query.isEmpty || text.lowercased().contains(query) }
        func detail(_ ref: String, date: Date?) -> String? {
            if ref == selectedRef { return "正在檢視" }
            return date.map { relativeFormatter.localizedString(for: $0, relativeTo: now) }
        }
        func item(_ branch: GitBranch) -> Item {
            Item(refName: branch.refName, title: branch.kind == .local ? "⎇ \(branch.name)" : branch.name,
                 matchText: branch.name, detail: detail(branch.refName, date: branch.lastCommitDate),
                 isViewing: branch.refName == selectedRef, behind: branch.behindUpstream)
        }

        var rows: [Row] = []
        func appendSection(_ title: String, _ items: [Item]) {
            guard !items.isEmpty else { return }
            rows.append(.section(title))
            rows += items.map(Row.item)
        }

        if case .found(let matches) = commits {
            appendSection("Commit", matches.map { match in
                let commit = match.commit
                return Item(refName: commit.sha, title: "\(commit.shortSHA) \(commit.subject)", matchText: commit.shortSHA,
                            detail: commit.authorName, isViewing: false, commit: match)
            })
        }

        let headName: String = switch refs?.head {
        case .branch(let name), .unborn(let name): name
        case .detached(let sha): "detached \(sha.prefix(7))"
        case nil: ""
        }
        let branches = refs?.branches ?? []
        var headBehind = 0
        if case .branch(let name) = refs?.head {
            headBehind = branches.first { $0.kind == .local && $0.name == name }?.behindUpstream ?? 0
        }
        let head = Item(
            refName: "HEAD", title: headName.isEmpty ? "HEAD" : "HEAD · \(headName)", matchText: headName,
            detail: selectedRef == "HEAD" ? "正在檢視" : nil, isViewing: selectedRef == "HEAD", behind: headBehind)
        appendSection("目前", matches("HEAD") || matches(headName) ? [head] : [])

        let recentBranches = recent.compactMap { ref in branches.first { $0.refName == ref } }
        if query.isEmpty { appendSection("最近檢視", recentBranches.map(item)) }
        for (title, kind) in [("本機分支", GitBranch.Kind.local), ("遠端分支", .remote)] {
            appendSection(title, branches.filter { $0.kind == kind && matches($0.name) }.map(item))
        }
        if rows.isEmpty {
            rows = [.message(commits == .searching ? "正在找 commit…" : "找不到符合的分支或 commit")]
        }
        self.rows = rows
    }
}

/// 每個 repo 最近檢視過的分支（新到舊，最多 `limit` 個），記在 UserDefaults。HEAD 不記。
struct GitRecentRefs {
    static let limit = 5
    private static let defaultsKey = "SplexGitRecentRefs"
    var defaults: UserDefaults = .standard

    func refs(in repository: String) -> [String] {
        (defaults.dictionary(forKey: Self.defaultsKey)?[repository] as? [String]) ?? []
    }

    func record(_ ref: String, in repository: String) {
        guard ref != "HEAD" else { return }
        var all = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        let current = (all[repository] as? [String]) ?? []
        all[repository] = Array(([ref] + current.filter { $0 != ref }).prefix(Self.limit))
        defaults.set(all, forKey: Self.defaultsKey)
    }
}

/// 標題列輸入框下方的搜尋清單：分段列出 commit 與分支，底部提醒只切換檢視。
/// 打字與按鍵都在輸入框（`GitRefField`），清單從不取得焦點；點一列直接選。只切換 Git 歷史看的內容，不會 checkout。
@MainActor
final class GitBranchPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static let itemHeight: CGFloat = 26
    private static let sectionHeight: CGFloat = 24
    private static let maximumListHeight: CGFloat = 360

    var onChoose: ((GitBranchPickerModel.Item) -> Void)?

    let table: NSTableView = UnfocusableTableView()
    private(set) var model = GitBranchPickerModel(refs: nil, selectedRef: "HEAD", recent: [], filter: "")
    private var query = ""
    /// 使用者用方向鍵選過；同一段文字的結果晚到時留在原本那一列。
    private var hasMovedSelection = false
    private var listHeight: NSLayoutConstraint?

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("branch"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        if #available(macOS 11.0, *) { table.style = .inset }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.setAccessibilityLabel("分支與 commit")
        let scroll = NSScrollView()
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let note = NSTextField(labelWithString: "只切換檢視，不會 checkout")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let keys = Typography.dataLabel("↑↓ 選擇 · ↵ 檢視 · esc")
        for label in [note, keys] {
            label.lineBreakMode = .byTruncatingTail
        }
        // 放不下時先截按鍵提示，「不會 checkout」盡量留著；都不能把日誌欄撐寬。
        note.setContentCompressionResistancePriority(.init(2), for: .horizontal)
        keys.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let footer = NSStackView(views: [note, NSView(), keys])
        footer.edgeInsets = NSEdgeInsets(top: Spacing.small, left: Spacing.gutter, bottom: Spacing.small, right: Spacing.gutter)
        // 窄欄放不下時截斷文字，不把日誌欄撐寬。
        footer.setHuggingPriority(.defaultLow, for: .horizontal)
        footer.setClippingResistancePriority(.defaultLow, for: .horizontal)
        let separators = [NSBox(), NSBox(), NSBox()]
        separators.forEach {
            $0.boxType = .separator
            $0.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }

        let root = GitPickerBackgroundView()
        for subview in [scroll, footer] + separators as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        // 優先權低於視窗維持大小的 500：卡片太矮時清單自己縮短，不把視窗撐高。
        let listHeight = scroll.heightAnchor.constraint(equalToConstant: 100)
        listHeight.priority = .init(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 5)
        self.listHeight = listHeight
        NSLayoutConstraint.activate(separators.flatMap {
            [$0.leadingAnchor.constraint(equalTo: root.leadingAnchor), $0.trailingAnchor.constraint(equalTo: root.trailingAnchor)]
        })
        NSLayoutConstraint.activate([
            separators[0].topAnchor.constraint(equalTo: root.topAnchor),
            scroll.topAnchor.constraint(equalTo: separators[0].bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            listHeight,
            separators[1].topAnchor.constraint(equalTo: scroll.bottomAnchor),
            footer.topAnchor.constraint(equalTo: separators[1].bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separators[2].topAnchor.constraint(equalTo: footer.bottomAnchor),
            separators[2].bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    /// 測試與鍵盤用：目前選到的列。
    var selectedItem: GitBranchPickerModel.Item? {
        guard model.rows.indices.contains(table.selectedRow), case .item(let item) = model.rows[table.selectedRow] else { return nil }
        return item
    }

    /// 換一份內容。沒有過濾文字時選到正在檢視的那一列，有過濾時選第一個符合的。
    func show(_ model: GitBranchPickerModel, query: String) {
        _ = view
        let kept = query == self.query && hasMovedSelection ? selectedItem : nil
        if query != self.query { hasMovedSelection = false }
        self.query = query
        self.model = model
        table.reloadData()
        let rows = model.rows
        // inset 樣式的表格上下有內距，用實際的列位置算才不會差一截。
        let height = rows.isEmpty ? 0 : table.rect(ofRow: rows.count - 1).maxY + table.rect(ofRow: 0).minY
        listHeight?.constant = min(max(height, Self.itemHeight), Self.maximumListHeight)
        table.scroll(.zero)
        func firstRow(where matches: (GitBranchPickerModel.Item) -> Bool) -> Int? {
            rows.firstIndex { if case .item(let item) = $0 { matches(item) } else { false } }
        }
        let preferred = kept.flatMap { kept in firstRow { $0 == kept } }
            ?? (query.isEmpty ? firstRow(where: \.isViewing) : nil) ?? firstRow { _ in true }
        if let preferred { select(preferred) } else { table.deselectAll(nil) }
    }

    /// 重新打開時從頭開始，不沿用上次方向鍵選過的列。
    func resetSelection() {
        hasMovedSelection = false
    }

    /// 往上或往下移到下一個可選的列，跳過分段標題。
    func moveSelection(by step: Int) {
        let rows = model.rows
        var row = table.selectedRow
        repeat {
            row += step
        } while rows.indices.contains(row) && !Self.isItem(rows[row])
        guard rows.indices.contains(row) else { return }
        hasMovedSelection = true
        select(row)
    }

    /// 沒有東西可選時回傳 false。
    @discardableResult
    func chooseSelected() -> Bool {
        guard let item = selectedItem else { return false }
        onChoose?(item)
        return true
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func rowClicked() {
        guard model.rows.indices.contains(table.clickedRow), Self.isItem(model.rows[table.clickedRow]) else { return }
        select(table.clickedRow)
        chooseSelected()
    }

    private static func isItem(_ row: GitBranchPickerModel.Row) -> Bool {
        if case .item = row { true } else { false }
    }

    private static func height(of row: GitBranchPickerModel.Row) -> CGFloat {
        if case .section = row { sectionHeight } else { itemHeight }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        model.rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        Self.height(of: model.rows[row])
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        Self.isItem(model.rows[row])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch model.rows[row] {
        case .section(let title):
            let label = NSTextField(labelWithString: title)
            label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            return Self.cell(views: [label], label: label, inset: Spacing.tight)
        case .message(let message):
            let label = NSTextField(labelWithString: message)
            label.font = Typography.text
            label.textColor = .secondaryLabelColor
            return Self.cell(views: [label], label: label, inset: Spacing.tight)
        case .item(let item):
            let dot = GitBranchViewingDot()
            dot.alphaValue = item.isViewing ? 1 : 0
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
            ])
            let title = NSTextField(labelWithAttributedString: Self.highlighted(item, query: query))
            title.maximumNumberOfLines = 1
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            var views: [NSView] = [dot, title]
            if let description = item.behindDescription {
                let behind = Typography.dataLabel("↓\(item.behind)", color: .systemOrange)
                behind.toolTip = description
                views.append(behind)
            }
            views.append(NSView())
            if let detail = item.detail { views.append(Typography.dataLabel(detail)) }
            let cell = Self.cell(views: views, label: title, inset: Spacing.tight)
            cell.setAccessibilityLabel([item.title, item.behindDescription, item.detail].compactMap { $0 }.joined(separator: "，"))
            return cell
        }
    }

    private static func cell(views: [NSView], label: NSTextField, inset: CGFloat) -> NSTableCellView {
        let stack = NSStackView(views: views)
        stack.spacing = Spacing.small
        let cell = NSTableCellView()
        cell.textField = label
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -inset),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// 分支名稱用等寬字，符合過濾文字的部分加粗。
    static func highlighted(_ item: GitBranchPickerModel.Item, query: String) -> NSAttributedString {
        // 截斷方式要寫在段落樣式裡，attributed 文字才不會換行。
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = item.commit == nil ? .byTruncatingMiddle : .byTruncatingTail
        let text = NSMutableAttributedString(string: item.title, attributes: [
            .font: Typography.data, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let range = item.title.range(of: trimmed, options: .caseInsensitive) {
            text.addAttribute(.font, value: Typography.dataEmphasized, range: NSRange(range, in: item.title))
        }
        return text
    }
}

/// 點列不取得焦點，輸入框才不會因為失去焦點而先關掉清單。
private final class UnfocusableTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

/// 清單蓋在日誌上，要不透明；底色和卡片相同。用 layer 底色：View 不裁切繪製，`draw` 填滿 dirtyRect 會蓋掉標題列。
private final class GitPickerBackgroundView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitPickerBackgroundView 不支援從 Interface Builder 建立")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }

    /// 點到清單的空白處或底部說明時吃掉事件，不會落到下面的日誌。
    override func mouseDown(with event: NSEvent) {}
}

private final class GitBranchViewingDot: NSView {
    override func draw(_ dirtyRect: NSRect) {
        TechAccent.color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
