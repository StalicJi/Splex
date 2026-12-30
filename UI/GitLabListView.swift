import AppKit

/// 我的單清單提供搜尋框與篩選控制項，列表依類型分段。段標題是灰底橫條；
/// 每段的已關閉單收在「已關閉 N」子標題下，可展開／收合。單只寫 `#編號`（清單只顯示一個專案）。
/// 選取列沿用 Git 歷史清單的系統選取（無彩灰底），不畫卡片。
/// 篩選與收合狀態由 `GitLabViewController` 決定，這裡只負責畫出來並回報使用者的操作。
@MainActor
final class GitLabListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    static let freshDotIdentifier = NSUserInterfaceItemIdentifier("GitLabFreshDot")
    static let truncatedNote = "只列出最近更新的單，其餘請到網頁查看。"
    static let searchPlaceholder = "搜尋標題、編號或標籤"
    /// 新動態點：使用者 2026-11-16 指定 8pt 藍色（原本 6pt 灰色太不明顯），見 DESIGN.md「新動態」。
    static let freshDotSize: CGFloat = 8
    static let freshDotColor: NSColor = .systemBlue
    static let closedHeaderHeight: CGFloat = 26
    /// `.inset` 樣式的列框是整欄寬，系統選取底色左右各內縮 10pt；段標題橫條與搜尋框照同樣的寬度對齊。
    static let rowHorizontalInset: CGFloat = 10

    /// 段標題的灰底橫條高度；橫條上方再留 `sectionGap`，兩段之間才分得開。
    static let sectionBandHeight: CGFloat = 28
    static let sectionGap: CGFloat = Spacing.gutter
    private static let itemVerticalPadding: CGFloat = 6
    private static let itemLineSpacing: CGFloat = 2
    private static let referenceLineHeight: CGFloat = 14
    /// 單號和時間這一行有未讀紅圈時，比純文字高。
    private static let badgeLineHeight: CGFloat = 16
    private static let titleLineLimit = 2
    /// 列的水平留白加上 inset 樣式的列邊界；估算標題行數時從欄寬扣掉，寧可多算一行也不要截掉。
    private static let titleHorizontalReserve: CGFloat = 40

    private enum Row: Equatable {
        case header(title: String, count: Int)
        /// 段內已關閉單的子標題；`kind` 讓兩段的子標題各有自己的 identity，也讓點擊知道要切換哪一段。
        /// `hint` 只在收合且裡面有新動態時有值，展開後由每張單自己的點表示。
        case closedHeader(kind: GitLabItemKind, count: Int, isCollapsed: Bool, hint: ClosedHint?)
        case item(GitLabItem, isFresh: Bool, unreadCommentCount: Int, timeText: String)

        var identity: String {
            switch self {
            case .header(let title, _): "header:\(title)"
            case .closedHeader(let kind, _, _, _): "closed:\(kind.title.uppercased())"
            case .item(let item, _, _, _): "item:\(item.id)"
            }
        }
    }

    /// 收合的「已關閉 N」裡有新動態：有未讀留言時寫留言總數（紅圈），否則寫有新動態的張數（藍點）。
    struct ClosedHint: Equatable {
        let freshCount: Int
        let unreadCommentCount: Int

        var isEmpty: Bool { freshCount == 0 && unreadCommentCount == 0 }

        var spokenText: String {
            unreadCommentCount > 0 ? "\(unreadCommentCount) 則未讀留言" : "\(freshCount) 張有新動態"
        }
    }

    let searchField = NSSearchField()
    let filterControl = NSSegmentedControl(
        labels: IssueListFilter.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    lazy var controls = makeControls()
    let table = GitLabTableView()
    let scrollView = NSScrollView()
    private let noResultsLabel = NSTextField(wrappingLabelWithString: "")
    private let footer = NSTextField(labelWithString: GitLabListView.truncatedNote)
    private let footerBox = NSView()
    private let rowsStack = NSStackView()
    private lazy var rowsAtTop = rowsStack.topAnchor.constraint(equalTo: topAnchor)

    var onSelect: ((Int) -> Void)?
    var onCopyLink: (() -> Void)?
    var onClose: (() -> Void)?
    /// 點了某一段的「已關閉 N」子標題。
    var onToggleClosed: ((GitLabItemKind) -> Void)?
    /// 搜尋文字改變（打字、按清除鈕、Esc 清空）。
    var onSearchChange: (() -> Void)?
    var onFilterChange: ((IssueListFilter) -> Void)?

    var searchText: String { searchField.stringValue }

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
        // 段標題不吸在上緣：吸住時系統會替它加上橫幅與底線，和沒吸住的段標題長得不一樣。
        table.floatsGroupRows = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onMove = { [weak self] delta in self?.moveSelection(by: delta) }
        table.onCopy = { [weak self] in self?.onCopyLink?() }
        table.onClose = { [weak self] in self?.onClose?() }
        table.setAccessibilityLabel("我的單")

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true

        noResultsLabel.font = Typography.text
        noResultsLabel.textColor = .secondaryLabelColor
        noResultsLabel.isHidden = true
        noResultsLabel.translatesAutoresizingMaskIntoConstraints = false

        footer.font = Typography.text
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        footer.isHidden = true
        footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerBox.addSubview(footer)
        // 分欄第一次排版可能還沒有高度，這時連截斷提示的留白也要能退讓。
        let footerTop = footer.topAnchor.constraint(equalTo: footerBox.topAnchor, constant: Spacing.small)
        let footerBottom = footer.bottomAnchor.constraint(equalTo: footerBox.bottomAnchor, constant: -Spacing.small)
        footerTop.priority = .defaultHigh
        footerBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: footerBox.leadingAnchor, constant: Spacing.gutter),
            footer.trailingAnchor.constraint(equalTo: footerBox.trailingAnchor, constant: -Spacing.gutter),
            footerTop,
            footerBottom,
        ])

        rowsStack.addArrangedSubview(scrollView)
        rowsStack.addArrangedSubview(footerBox)
        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.spacing = 0
        rowsStack.detachesHiddenViews = true
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rowsAtTop,
            rowsStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // 篩選後沒有單時，說明放在清單的位置（表格是空的，疊在它上面）。
        addSubview(noResultsLabel)
        NSLayoutConstraint.activate([
            noResultsLabel.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: Spacing.gutter),
            noResultsLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -Spacing.gutter),
            noResultsLabel.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: Spacing.gutter),
        ])
    }

    func placeRows(below controls: NSView) {
        rowsAtTop.isActive = false
        let belowControls = rowsStack.topAnchor.constraint(equalTo: controls.bottomAnchor)
        // 欄高不足時移動清單，搜尋框與篩選列仍維持原來的高度。
        belowControls.priority = .defaultLow - 1
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            belowControls,
        ])
    }

    private func makeControls() -> NSView {
        searchField.placeholderString = Self.searchPlaceholder
        searchField.sendsSearchStringImmediately = true
        searchField.controlSize = .small
        searchField.font = Typography.text
        searchField.setAccessibilityLabel("搜尋我的單")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)

        filterControl.controlSize = .small
        filterControl.font = Typography.text
        filterControl.segmentDistribution = .fillEqually
        filterControl.setAccessibilityLabel("我的單篩選")
        filterControl.target = self
        filterControl.action = #selector(filterChanged)

        let controls = NSView()
        for control in [searchField, filterControl] {
            control.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(control)
            NSLayoutConstraint.activate([
                control.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: Self.rowHorizontalInset),
                control.trailingAnchor.constraint(equalTo: controls.trailingAnchor, constant: -Self.rowHorizontalInset),
            ])
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: controls.topAnchor, constant: Spacing.small),
            filterControl.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.tight),
            filterControl.bottomAnchor.constraint(equalTo: controls.bottomAnchor, constant: -Spacing.small),
        ])
        return controls
    }

    @objc private func filterChanged() {
        guard let filter = IssueListFilter(rawValue: filterControl.selectedSegment) else { return }
        onFilterChange?(filter)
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

    /// 只更新變動的列；段落結構改變（單增減、段增減、展開收合）才整個重載。選取由 board 決定，這裡不回報成使用者選取。
    /// `sections` 是篩選後的段；空的表示搜尋沒有符合的單，清單位置改顯示說明。
    func apply(sections: [GitLabSection], collapsesClosed: (GitLabItemKind) -> Bool, isTruncated: Bool, selectedID: Int?,
               isFresh: (GitLabItem) -> Bool, unreadCommentCount: (GitLabItem) -> Int = { _ in 0 }, now: Date) {
        isApplying = true
        defer { isApplying = false }
        footerBox.isHidden = !isTruncated
        footer.isHidden = !isTruncated
        noResultsLabel.isHidden = !sections.isEmpty
        if sections.isEmpty {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            noResultsLabel.stringValue = "沒有符合「\(query)」的單。"
        }

        let newRows = Self.makeRows(sections: sections, collapsesClosed: collapsesClosed, isFresh: isFresh,
                                    unreadCommentCount: unreadCommentCount, now: now)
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

    /// 段標題 → 開著的單 → 「已關閉 N」子標題（該段有已關閉的單才有）→ 展開時才列出已關閉的單。
    private static func makeRows(
        sections: [GitLabSection], collapsesClosed: (GitLabItemKind) -> Bool, isFresh: (GitLabItem) -> Bool,
        unreadCommentCount: (GitLabItem) -> Int, now: Date
    ) -> [Row] {
        sections.flatMap { section in
            let sectionTitle = section.kind.title.uppercased()
            let itemRow = { (item: GitLabItem) in
                Row.item(item, isFresh: isFresh(item), unreadCommentCount: unreadCommentCount(item),
                         timeText: GitLabDisplayText.relativeTime(item.updatedAt, now: now))
            }
            var rows = [Row.header(title: sectionTitle, count: section.openCount)]
            rows += section.items.filter { !$0.isClosed }.map(itemRow)
            if section.closedCount > 0 {
                let isCollapsed = collapsesClosed(section.kind)
                let closedItems = section.items.filter(\.isClosed)
                let hint = isCollapsed
                    ? ClosedHint(freshCount: closedItems.filter(isFresh).count,
                                 unreadCommentCount: closedItems.reduce(0) { $0 + unreadCommentCount($1) })
                    : nil
                rows.append(.closedHeader(kind: section.kind, count: section.closedCount, isCollapsed: isCollapsed,
                                          hint: hint?.isEmpty == false ? hint : nil))
                if !isCollapsed { rows += closedItems.map(itemRow) }
            }
            return rows
        }
    }

    /// 這張單在表格裡的列號；段標題也佔列，所以不等於單在清單裡的順序。
    func row(ofItemID id: Int?) -> Int? {
        rows.firstIndex { row in
            if case .item(let item, _, _, _) = row { return item.id == id }
            return false
        }
    }

    private func selectRow(for id: Int?) {
        if let row = row(ofItemID: id) {
            guard table.selectedRow != row else { return }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else if table.selectedRow >= 0 {
            table.deselectAll(nil)
        }
    }

    /// 往 `delta` 的方向找下一張單（跳過段標題與已關閉子標題），讓方向鍵跨段連續。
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

    // MARK: - 搜尋框

    func focusSearchField() {
        guard !searchField.isHiddenOrHasHiddenAncestor, window?.makeFirstResponder(searchField) == true else { return }
        searchField.currentEditor()?.selectAll(nil)
    }

    /// 程式清空（換範圍）不回報；呼叫端自己會重畫。
    func clearSearch() {
        searchField.stringValue = ""
    }

    @objc private func searchChanged() {
        onSearchChange?()
    }

    /// Esc：有文字先清空，沒文字才照舊關閉清單；↓：焦點移到清單。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField else { return false }
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            if searchText.isEmpty {
                onClose?()
            } else {
                clearSearch()
                onSearchChange?()
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            window?.makeFirstResponder(table)
            return true
        default:
            return false
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .header:
            // 段落間距只用來隔開前一段；第一段上面已經有清單的上邊距。
            return row == 0 ? Self.sectionBandHeight : Self.sectionGap + Self.sectionBandHeight
        case .closedHeader:
            return Self.closedHeaderHeight
        case .item(let item, let isFresh, let unreadCommentCount, _):
            let font = isFresh ? Typography.textEmphasized : Typography.text
            let width = max(scrollView.contentSize.width - Self.titleHorizontalReserve, 1)
            let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
            let measured = (item.title as NSString).boundingRect(
                with: NSSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: [.font: font]).height
            let lines = min(max(Int((measured / lineHeight).rounded(.up)), 1), Self.titleLineLimit)
            let metadataHeight = unreadCommentCount > 0 ? Self.badgeLineHeight : Self.referenceLineHeight
            return Self.itemVerticalPadding * 2 + metadataHeight + Self.itemLineSpacing + CGFloat(lines) * lineHeight
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if case .header = rows[row] { return GitLabSectionRowView() }
        return GitLabTableRowView()
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title, let count):
            return GitLabSectionHeaderCell(title: title, count: count)
        case .closedHeader(let kind, let count, let isCollapsed, let hint):
            let cell = GitLabClosedHeaderCell(count: count, isCollapsed: isCollapsed, hint: hint)
            cell.onPress = { [weak self] in self?.onToggleClosed?(kind) }
            return cell
        case .item(let item, let isFresh, let unreadCommentCount, let timeText):
            return GitLabItemCell(item: item, isFresh: isFresh, unreadCommentCount: unreadCommentCount, timeText: timeText)
        }
    }

    @objc private func rowClicked() {
        handleClick(onRow: table.clickedRow)
    }

    /// 點「已關閉 N」子標題切換展開／收合；點單則照 `confirmClick(onRow:)`。
    func handleClick(onRow row: Int) {
        if rows.indices.contains(row), case .closedHeader(let kind, _, _, _) = rows[row] {
            onToggleClosed?(kind)
        } else {
            confirmClick(onRow: row)
        }
    }

    /// 點已選取的列不會觸發選取變更；這裡補上，使用者點到自動選取的那張才算已讀。
    func confirmClick(onRow row: Int) {
        guard row >= 0, row == table.selectedRow, rows.indices.contains(row),
              case .item(let item, _, _, _) = rows[row] else { return }
        onSelect?(item.id)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying, rows.indices.contains(table.selectedRow),
              case .item(let item, _, _, _) = rows[table.selectedRow] else { return }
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

/// 段標題列：底部畫灰底橫條（Inspector 分組卡片同一個無彩底色，比選取列淡），上方留段落間距。
@MainActor
private final class GitLabSectionRowView: NSTableRowView {
    private static let cornerRadius: CGFloat = 6
    /// 橫條照選取列的寬度，左右才對齊。
    private static let horizontalInset = GitLabListView.rowHorizontalInset

    override func drawBackground(in dirtyRect: NSRect) {
        let bandHeight = GitLabListView.sectionBandHeight
        let band = NSRect(x: bounds.minX + Self.horizontalInset,
                          y: isFlipped ? bounds.maxY - bandHeight : bounds.minY,
                          width: max(bounds.width - 2 * Self.horizontalInset, 0), height: bandHeight)
        InspectorGroup.fill.setFill()
        NSBezierPath(roundedRect: band, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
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
        // 文字在列底部的灰底橫條裡垂直置中（橫條上方是段與段之間的空隙）。
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.small),
            // 右邊距和單一樣，張數才和下面的數字對齊。
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            stack.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -GitLabListView.sectionBandHeight / 2),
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

/// 段內已關閉單的子標題：chevron（收合 `chevron.right`、展開 `chevron.down`）＋「已關閉」＋ Data 字型的張數。
/// 不能選取，點一下展開／收合（`GitLabListView.handleClick(onRow:)`）。
@MainActor
private final class GitLabClosedHeaderCell: NSTableCellView {
    private static let chevronPointSize: CGFloat = 9
    private static let chevronWidth: CGFloat = 10

    /// 輔助使用的「按下」（VoiceOver）；滑鼠點擊走表格的 action。
    var onPress: (() -> Void)?

    init(count: Int, isCollapsed: Bool, hint: GitLabListView.ClosedHint?) {
        super.init(frame: .zero)
        let stateText = isCollapsed ? "已收合" : "已展開"
        let chevron = NSImageView()
        chevron.image = NSImage(systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down",
                                accessibilityDescription: stateText)
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: Self.chevronPointSize, weight: .semibold)
        chevron.contentTintColor = .secondaryLabelColor
        chevron.setAccessibilityElement(false)
        chevron.imageAlignment = .alignCenter
        // 兩個方向的 chevron 寬度不同；固定寬度，展開收合時「已關閉」才不會左右跳。
        chevron.widthAnchor.constraint(equalToConstant: Self.chevronWidth).isActive = true
        let label = NSTextField(labelWithString: "已關閉")
        label.font = Typography.text
        label.textColor = .secondaryLabelColor
        let countLabel = Typography.dataLabel(String(count))
        var views: [NSView] = [chevron, label, countLabel]
        if let hint {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            views += [spacer] + Self.hintViews(hint)
        }
        let stack = NSStackView(views: views)
        stack.spacing = Spacing.tight
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            // 和單的 `#編號` 同一條左緣；提示靠右，和單的相對時間同一條右緣。
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            hint == nil
                ? stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.tight)
                : stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(["已關閉 \(count) 張", hint?.spokenText, stateText].compactMap { $0 }.joined(separator: "，"))
    }

    /// 紅圈與藍點只顯示一種：有未讀留言時寫留言總數，否則寫有新動態的張數。
    private static func hintViews(_ hint: GitLabListView.ClosedHint) -> [NSView] {
        let text = NSTextField(labelWithString: hint.unreadCommentCount > 0 ? "則未讀留言" : "\(hint.freshCount) 張有新動態")
        text.font = Typography.textEmphasized
        text.textColor = .labelColor
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.lineBreakMode = .byTruncatingTail
        let marker: NSView = hint.unreadCommentCount > 0
            ? GitLabUnreadBadge(count: hint.unreadCommentCount)
            : GitLabListView.makeFreshDot()
        return [marker, text]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabClosedHeaderCell 不支援從 Interface Builder 建立")
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return onPress != nil
    }
}

/// 一張單：先顯示最多兩行的標題，下面是單號、新動態藍點或未讀紅圈，右側是相對時間。
/// 清單只顯示一個專案，所以這裡只寫編號；語音名稱仍念完整單號。
@MainActor
private final class GitLabItemCell: NSTableCellView {
    init(item: GitLabItem, isFresh: Bool, unreadCommentCount: Int, timeText: String) {
        super.init(frame: .zero)
        let reference = Typography.dataLabel(GitLabSections.shortReference(of: item))
        let time = Typography.dataLabel(timeText)
        time.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        var metadataViews: [NSView] = [reference]
        // 未讀留言的紅圈取代藍點。
        if unreadCommentCount > 0 {
            metadataViews.append(GitLabUnreadBadge(count: unreadCommentCount))
        } else if isFresh {
            metadataViews.insert(GitLabListView.makeFreshDot(), at: 0)
        }
        metadataViews += [spacer, time]
        let metadata = NSStackView(views: metadataViews)
        metadata.spacing = Spacing.tight

        let title = NSTextField(wrappingLabelWithString: item.title)
        title.isSelectable = false
        title.font = isFresh ? Typography.textEmphasized : Typography.text
        // 已關閉的單是灰字；有新動態時改回一般文字色，才看得出哪張有動態。
        title.textColor = item.isClosed && !isFresh ? .secondaryLabelColor : .labelColor
        title.maximumNumberOfLines = 2
        // 多行又要結尾截斷：換行模式維持換行，改用「截斷最後一行」；直接設 byTruncatingTail 會變成單行。
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.toolTip = item.title
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = title

        for subview in [title, metadata] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            // 列高由清單量好；標題使用上邊距與摘要之間的空間，兩行標題才有足夠高度。
            title.bottomAnchor.constraint(equalTo: metadata.topAnchor, constant: -2),
            metadata.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            metadata.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            metadata.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        title.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        title.setContentHuggingPriority(.defaultLow, for: .vertical)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var parts = [item.title, item.kind.title, item.ref, "更新 \(timeText)"]
        if item.isClosed { parts.append("已關閉") }
        if unreadCommentCount > 0 { parts.append("\(unreadCommentCount) 則未讀留言") }
        if isFresh { parts.append("有新動態") }
        setAccessibilityLabel(parts.joined(separator: "，"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabItemCell 不支援從 Interface Builder 建立")
    }
}

extension GitLabListView {
    /// 新動態點；單的摘要列與收合的「已關閉」提示共用。
    static func makeFreshDot() -> NSImageView {
        let dot = NSImageView()
        dot.identifier = freshDotIdentifier
        let size = freshDotSize
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
        dot.imageScaling = .scaleProportionallyDown
        dot.contentTintColor = freshDotColor
        dot.setAccessibilityElement(false)
        dot.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: size),
            dot.heightAnchor.constraint(equalToConstant: size),
        ])
        return dot
    }
}
