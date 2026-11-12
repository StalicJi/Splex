import AppKit

/// GitLab 清單：依類型分段的兩行列表。選取列沿用 Git 歷史清單的系統選取（無彩灰底），不畫卡片。
@MainActor
final class GitLabListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let freshDotIdentifier = NSUserInterfaceItemIdentifier("GitLabFreshDot")
    static let truncatedNote = "只顯示最近更新的 100 張，其餘請到網頁查看。"
    static let freshDotSize: CGFloat = 6

    private static let headerRowHeight: CGFloat = 28
    private static let itemVerticalPadding: CGFloat = 6
    private static let itemLineSpacing: CGFloat = 2
    private static let referenceLineHeight: CGFloat = 14
    private static let titleLineLimit = 2
    /// 列的水平留白加上 inset 樣式的列邊界；估算標題行數時從欄寬扣掉，寧可多算一行也不要截掉。
    private static let titleHorizontalReserve: CGFloat = 40

    private enum Row: Equatable {
        case header(title: String, count: Int)
        case item(GitLabItem, isFresh: Bool, timeText: String)

        var identity: String {
            switch self {
            case .header(let title, _): "header:\(title)"
            case .item(let item, _, _): "item:\(item.id)"
            }
        }
    }

    let table = GitLabTableView()
    let scrollView = NSScrollView()
    private let footer = NSTextField(labelWithString: GitLabListView.truncatedNote)
    private let footerBox = NSView()

    var onSelect: ((Int) -> Void)?
    var onCopyLink: (() -> Void)?
    var onClose: (() -> Void)?

    private var rows: [Row] = []
    private var isApplying = false
    private var laidOutWidth: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("gitlab-item"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onMove = { [weak self] delta in self?.moveSelection(by: delta) }
        table.onCopy = { [weak self] in self?.onCopyLink?() }
        table.onClose = { [weak self] in self?.onClose?() }
        table.setAccessibilityLabel("GitLab 清單")

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true

        footer.font = Typography.text
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.isHidden = true
        footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerBox.addSubview(footer)
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: footerBox.leadingAnchor, constant: Spacing.gutter),
            footer.trailingAnchor.constraint(equalTo: footerBox.trailingAnchor, constant: -Spacing.gutter),
            footer.topAnchor.constraint(equalTo: footerBox.topAnchor, constant: Spacing.small),
            footer.bottomAnchor.constraint(equalTo: footerBox.bottomAnchor, constant: -Spacing.small),
        ])

        let stack = NSStackView(views: [scrollView, footerBox])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabListView 不支援從 Interface Builder 建立")
    }

    override func layout() {
        super.layout()
        // 欄寬改變時標題的行數可能跟著變，列高要重算。
        let width = scrollView.contentSize.width
        guard width != laidOutWidth else { return }
        laidOutWidth = width
        if !rows.isEmpty { table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count)) }
    }

    // MARK: - 套用資料

    /// 只更新變動的列；段落結構改變（單增減、段增減）才整個重載。選取由 board 決定，這裡不回報成使用者選取。
    func apply(sections: [GitLabSection], isTruncated: Bool, selectedID: Int?, isFresh: (GitLabItem) -> Bool, now: Date) {
        isApplying = true
        defer { isApplying = false }
        footerBox.isHidden = !isTruncated
        footer.isHidden = !isTruncated

        let newRows = Self.makeRows(sections: sections, isFresh: isFresh, now: now)
        if newRows != rows {
            let oldRows = rows
            rows = newRows
            let hasSameShape = oldRows.count == newRows.count
                && zip(oldRows, newRows).allSatisfy { $0.identity == $1.identity }
            if hasSameShape {
                let changed = IndexSet(newRows.indices.filter { newRows[$0] != oldRows[$0] })
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integer: 0))
                table.noteHeightOfRows(withIndexesChanged: changed)
            } else {
                table.reloadData()
            }
        }
        selectRow(for: selectedID)
    }

    private static func makeRows(sections: [GitLabSection], isFresh: (GitLabItem) -> Bool, now: Date) -> [Row] {
        sections.flatMap { section in
            [Row.header(title: section.kind.title.uppercased(), count: section.items.count)]
                + section.items.map { item in
                    Row.item(item, isFresh: isFresh(item), timeText: GitLabDisplayText.relativeTime(item.updatedAt, now: now))
                }
        }
    }

    private func selectRow(for id: Int?) {
        let row = rows.firstIndex { row in
            if case .item(let item, _, _) = row { return item.id == id }
            return false
        }
        if let row {
            guard table.selectedRow != row else { return }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else if table.selectedRow >= 0 {
            table.deselectAll(nil)
        }
    }

    /// 往 `delta` 的方向找下一張單（跳過段標題），讓方向鍵跨段連續。
    private func moveSelection(by delta: Int) {
        var candidate = table.selectedRow < 0 ? (delta > 0 ? -1 : rows.count) : table.selectedRow
        while true {
            candidate += delta
            guard rows.indices.contains(candidate) else { return }
            if case .item = rows[candidate] { break }
        }
        table.selectRowIndexes(IndexSet(integer: candidate), byExtendingSelection: false)
        table.scrollRowToVisible(candidate)
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .header:
            return Self.headerRowHeight
        case .item(let item, let isFresh, _):
            let font = isFresh ? Typography.textEmphasized : Typography.text
            let width = max(scrollView.contentSize.width - Self.titleHorizontalReserve, 1)
            let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
            let measured = (item.title as NSString).boundingRect(
                with: NSSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: [.font: font]).height
            let lines = min(max(Int((measured / lineHeight).rounded(.up)), 1), Self.titleLineLimit)
            return Self.itemVerticalPadding * 2 + Self.referenceLineHeight + Self.itemLineSpacing + CGFloat(lines) * lineHeight
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        GitLabTableRowView()
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title, let count):
            return GitLabSectionHeaderCell(title: title, count: count)
        case .item(let item, let isFresh, let timeText):
            return GitLabItemCell(item: item, isFresh: isFresh, timeText: timeText)
        }
    }

    /// 點已選取的列不會觸發選取變更；這裡補上，使用者點到自動選取的那張才算已讀。
    @objc private func rowClicked() {
        confirmClick(onRow: table.clickedRow)
    }

    func confirmClick(onRow row: Int) {
        guard row >= 0, row == table.selectedRow, rows.indices.contains(row),
              case .item(let item, _, _) = rows[row] else { return }
        onSelect?(item.id)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying, rows.indices.contains(table.selectedRow),
              case .item(let item, _, _) = rows[table.selectedRow] else { return }
        onSelect?(item.id)
    }
}

/// 清單用的表格：方向鍵、Esc 與拷貝交給清單處理，其餘照 `NSTableView` 的預設行為。
@MainActor
final class GitLabTableView: NSTableView {
    var onMove: ((Int) -> Void)?
    var onCopy: (() -> Void)?
    var onClose: (() -> Void)?

    private static let upArrowKeyCode: UInt16 = 126
    private static let downArrowKeyCode: UInt16 = 125
    private static let escapeKeyCode: UInt16 = 53

    override func keyDown(with event: NSEvent) {
        let hasModifier = !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        switch event.keyCode {
        case Self.upArrowKeyCode where !hasModifier: onMove?(-1)
        case Self.downArrowKeyCode where !hasModifier: onMove?(1)
        case Self.escapeKeyCode: onClose?()
        default: super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) {
        onCopy?()
    }
}

/// 選取底色固定用無彩灰，和 Git 歷史清單相同（One Plate Rule：有色色塊只留給 WAIT）。
@MainActor
private final class GitLabTableRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

@MainActor
private final class GitLabSectionHeaderCell: NSTableCellView {
    init(title: String, count: Int) {
        super.init(frame: .zero)
        let label = Typography.sectionHeader(title)
        let countLabel = Typography.dataLabel(String(count))
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let stack = NSStackView(views: [label, spacer, countLabel])
        stack.spacing = Spacing.small
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.tight),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(title)，\(count) 張")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabSectionHeaderCell 不支援從 Interface Builder 建立")
    }
}

/// 一張單：第一行是（有新動態時前面加灰點的）單號與相對時間，第二行是最多兩行的標題。
@MainActor
private final class GitLabItemCell: NSTableCellView {
    init(item: GitLabItem, isFresh: Bool, timeText: String) {
        super.init(frame: .zero)
        let reference = Typography.dataLabel(item.ref, color: .labelColor)
        let time = Typography.dataLabel(timeText)
        time.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        var topViews: [NSView] = [reference, spacer, time]
        if isFresh { topViews.insert(Self.makeFreshDot(), at: 0) }
        let topLine = NSStackView(views: topViews)
        topLine.spacing = Spacing.tight

        let title = NSTextField(wrappingLabelWithString: item.title)
        title.isSelectable = false
        title.font = isFresh ? Typography.textEmphasized : Typography.text
        title.textColor = .labelColor
        title.maximumNumberOfLines = 2
        // 多行又要結尾截斷：換行模式維持換行，改用「截斷最後一行」；直接設 byTruncatingTail 會變成單行。
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.toolTip = item.title
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = title

        for subview in [topLine, title] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            topLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            topLine.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            topLine.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            title.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: 2),
            // 列高由清單量好；標題撐到列底，才畫得出兩行（單行高度的固有尺寸只夠畫一行）。
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        title.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        title.setContentHuggingPriority(.defaultLow, for: .vertical)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var parts = [item.kind.title, item.ref, item.title, "更新 \(timeText)"]
        if isFresh { parts.append("有新動態") }
        setAccessibilityLabel(parts.joined(separator: "，"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabItemCell 不支援從 Interface Builder 建立")
    }

    private static func makeFreshDot() -> NSImageView {
        let dot = NSImageView()
        dot.identifier = GitLabListView.freshDotIdentifier
        let size = GitLabListView.freshDotSize
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
        dot.imageScaling = .scaleProportionallyDown
        dot.contentTintColor = .secondaryLabelColor
        dot.setAccessibilityElement(false)
        dot.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: size),
            dot.heightAnchor.constraint(equalToConstant: size),
        ])
        return dot
    }
}
