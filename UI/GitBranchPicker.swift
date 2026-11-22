import AppKit

/// 分支面板要列出的內容：「目前」（HEAD）、「最近檢視」、「本機分支」、「遠端分支」四段，可以用文字過濾。
/// 和 View 分開，規則可以單獨測試。
struct GitBranchPickerModel: Equatable {
    struct Item: Equatable {
        /// 給 `git log` 的 ref：`HEAD` 或完整名稱（`refs/heads/main`）。
        let refName: String
        /// 顯示的文字，例如「HEAD · main」「⎇ feature/x」「origin/main」。
        let title: String
        /// 過濾時比對、符合時加粗的部分（分支名稱）。
        let matchText: String
        /// 右側的說明：「正在檢視」或最後 commit 的相對時間。
        let detail: String?
        let isViewing: Bool
    }

    enum Row: Equatable {
        case section(String)
        case item(Item)
    }

    let rows: [Row]

    var items: [Item] {
        rows.compactMap { if case .item(let item) = $0 { item } else { nil } }
    }

    /// `recent` 是這個 repo 最近檢視的 ref（新到舊），已不存在的分支略過；出現在「最近檢視」的分支不再重複列在下面。
    init(refs: GitRefs?, selectedRef: String, recent: [String], filter: String, now: Date = Date()) {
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
                 isViewing: branch.refName == selectedRef)
        }

        var rows: [Row] = []
        func appendSection(_ title: String, _ items: [Item]) {
            guard !items.isEmpty else { return }
            rows.append(.section(title))
            rows += items.map(Row.item)
        }

        let headName: String = switch refs?.head {
        case .branch(let name), .unborn(let name): name
        case .detached(let sha): "detached \(sha.prefix(7))"
        case nil: ""
        }
        let head = Item(
            refName: "HEAD", title: headName.isEmpty ? "HEAD" : "HEAD · \(headName)", matchText: headName,
            detail: selectedRef == "HEAD" ? "正在檢視" : nil, isViewing: selectedRef == "HEAD")
        appendSection("目前", matches("HEAD") || matches(headName) ? [head] : [])

        let branches = refs?.branches ?? []
        let recentBranches = recent.compactMap { ref in branches.first { $0.refName == ref } }
        appendSection("最近檢視", recentBranches.filter { matches($0.name) }.map(item))
        let listed = Set(recentBranches.map(\.refName))
        for (title, kind) in [("本機分支", GitBranch.Kind.local), ("遠端分支", .remote)] {
            appendSection(title, branches.filter { $0.kind == kind && !listed.contains($0.refName) && matches($0.name) }.map(item))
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

/// 切換檢視分支的浮出面板：上方搜尋框（打字即時過濾，符合的字加粗），下面是分段的分支清單，底部提醒只切換檢視。
/// 鍵盤：↑↓ 選擇、↵ 檢視、esc 關閉；點一下分支直接檢視。只切換 Git 歷史看的分支，不會 checkout。
@MainActor
final class GitBranchPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    static let width: CGFloat = 340
    private static let itemHeight: CGFloat = 26
    private static let sectionHeight: CGFloat = 24
    private static let maximumListHeight: CGFloat = 360

    /// 選了某個 ref（`HEAD` 或完整名稱）。
    var onChoose: ((String) -> Void)?
    /// esc 或選完之後關掉面板。
    var onClose: (() -> Void)?

    let searchField = NSSearchField()
    let table = NSTableView()
    private(set) var model: GitBranchPickerModel
    private let makeModel: (String) -> GitBranchPickerModel
    private var listHeight: NSLayoutConstraint?

    /// `makeModel` 依過濾文字產生清單內容。
    init(makeModel: @escaping (String) -> GitBranchPickerModel) {
        self.makeModel = makeModel
        model = makeModel("")
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitBranchPicker 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        searchField.placeholderString = "過濾分支"
        searchField.font = Typography.data
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(filterChanged)
        searchField.setAccessibilityLabel("過濾分支")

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
        table.setAccessibilityLabel("分支")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let note = NSTextField(labelWithString: "只切換檢視，不會 checkout")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let keys = Typography.dataLabel("↑↓ 選擇 · ↵ 檢視 · esc")
        let footer = NSStackView(views: [note, NSView(), keys])
        footer.edgeInsets = NSEdgeInsets(top: Spacing.small, left: Spacing.gutter, bottom: Spacing.small, right: Spacing.gutter)
        let separator = NSBox()
        separator.boxType = .separator

        let root = NSView()
        for subview in [searchField, scroll, separator, footer] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        let listHeight = scroll.heightAnchor.constraint(equalToConstant: 100)
        self.listHeight = listHeight
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.width),
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: Spacing.small + 2),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Spacing.small + 2),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -(Spacing.small + 2)),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.tight + 2),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            listHeight,
            separator.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.topAnchor.constraint(equalTo: separator.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        reload(selectingViewing: true)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(searchField)
    }

    /// 測試與鍵盤用：目前選到的分支。
    var selectedItem: GitBranchPickerModel.Item? {
        guard model.rows.indices.contains(table.selectedRow), case .item(let item) = model.rows[table.selectedRow] else { return nil }
        return item
    }

    @objc func filterChanged() {
        model = makeModel(searchField.stringValue)
        reload(selectingViewing: searchField.stringValue.isEmpty)
    }

    /// 重建清單；沒有過濾時選到正在檢視的那一列，有過濾時選第一個符合的。
    private func reload(selectingViewing: Bool) {
        table.reloadData()
        let rows = model.rows
        let height = rows.reduce(CGFloat(0)) { total, row in
            if case .section = row { total + Self.sectionHeight } else { total + Self.itemHeight }
        }
        listHeight?.constant = min(max(height + Spacing.tight, Self.itemHeight), Self.maximumListHeight)
        let preferred = selectingViewing ? rows.firstIndex { if case .item(let item) = $0 { item.isViewing } else { false } } : nil
        if let row = preferred ?? rows.firstIndex(where: { if case .item = $0 { true } else { false } }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    /// 往上或往下移到下一個分支列，跳過分段標題。
    func moveSelection(by step: Int) {
        let rows = model.rows
        var row = table.selectedRow
        repeat {
            row += step
        } while rows.indices.contains(row) && { if case .section = rows[row] { true } else { false } }()
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func chooseSelected() {
        guard let item = selectedItem else { return }
        onChoose?(item.refName)
        onClose?()
    }

    @objc private func rowClicked() {
        guard table.clickedRow >= 0, model.rows.indices.contains(table.clickedRow),
              case .item = model.rows[table.clickedRow] else { return }
        table.selectRowIndexes(IndexSet(integer: table.clickedRow), byExtendingSelection: false)
        chooseSelected()
    }

    // MARK: - NSSearchFieldDelegate

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): chooseSelected()
        case #selector(NSResponder.cancelOperation(_:)): onClose?()
        default: return false
        }
        return true
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        model.rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .section = model.rows[row] { Self.sectionHeight } else { Self.itemHeight }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = model.rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch model.rows[row] {
        case .section(let title):
            let label = NSTextField(labelWithString: title)
            label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            return Self.cell(views: [label], label: label, inset: Spacing.tight)
        case .item(let item):
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = item.isViewing ? NSColor.controlAccentColor.cgColor : nil
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
            ])
            let title = NSTextField(labelWithAttributedString: Self.highlighted(item, query: searchField.stringValue))
            title.lineBreakMode = .byTruncatingMiddle
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            var views: [NSView] = [dot, title, NSView()]
            if let detail = item.detail { views.append(Typography.dataLabel(detail)) }
            let cell = Self.cell(views: views, label: title, inset: Spacing.tight)
            cell.setAccessibilityLabel([item.title, item.detail].compactMap { $0 }.joined(separator: "，"))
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
        let text = NSMutableAttributedString(string: item.title, attributes: [
            .font: Typography.data, .foregroundColor: NSColor.labelColor,
        ])
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let range = item.title.range(of: trimmed, options: .caseInsensitive) {
            text.addAttribute(.font, value: Typography.dataEmphasized, range: NSRange(range, in: item.title))
        }
        return text
    }
}
