import AppKit

@MainActor
final class QuickJumpView: NSVisualEffectView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case heading(QuickJumpTarget.Kind)
        case item(QuickJumpItem)

        var item: QuickJumpItem? {
            if case .item(let item) = self { return item }
            return nil
        }
    }

    let searchField = NSSearchField()
    private let table = QuickJumpTable()
    private let scrollView = NSScrollView()
    private let emptyMessage = NSTextField(labelWithString: "沒有符合的項目")
    private let catalog: QuickJumpCatalog
    private var rows: [Row] = []
    private var itemRows: [Int] = []
    private var previousQuery: String?
    private var previousSelectedRow = -1
    var onChoose: ((QuickJumpTarget) -> Void)?
    var onCancel: (() -> Void)?

    init(catalog: QuickJumpCatalog) {
        self.catalog = catalog
        super.init(frame: .zero)

        material = .menu
        blendingMode = .behindWindow
        state = .active
        roundCorners(top: true, bottom: true, radius: 10)

        searchField.placeholderString = "搜尋 Workspace、Tab、窗格或 SSH"
        searchField.setAccessibilityLabel("快速跳轉搜尋")
        searchField.font = Typography.text
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchAction(_:))

        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.onClickRow = { [weak self] row in self?.choose(row) }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("quickJumpResults"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("快速跳轉結果")

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = table

        emptyMessage.font = Typography.text
        emptyMessage.textColor = .secondaryLabelColor
        for view in [searchField, scrollView, emptyMessage] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.gutter),
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.gutter),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.gutter),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.small),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.small),
            emptyMessage.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyMessage.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
        updateResults()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("QuickJumpView 不支援從 Interface Builder 建立")
    }

    func controlTextDidChange(_ notification: Notification) {
        updateResults()
    }

    @objc private func searchAction(_ sender: NSSearchField) {
        // 清除搜尋框的按鈕也會送出 action。
        updateResults()
    }

    private func updateResults() {
        let query = searchField.stringValue
        guard query != previousQuery else { return }
        previousQuery = query
        rows.removeAll(keepingCapacity: true)
        itemRows.removeAll(keepingCapacity: true)
        var previousKind: QuickJumpTarget.Kind?
        for item in catalog.results(matching: query) {
            let kind = item.target.kind
            if previousKind != kind {
                rows.append(.heading(kind))
                previousKind = kind
            }
            itemRows.append(rows.count)
            rows.append(.item(item))
        }
        table.reloadData()
        emptyMessage.isHidden = !itemRows.isEmpty
        scrollView.isHidden = itemRows.isEmpty
        if let first = itemRows.first {
            select(first)
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func moveSelection(by delta: Int) {
        guard let index = itemRows.firstIndex(of: table.selectedRow) else { return }
        select(itemRows[min(max(index + delta, 0), itemRows.count - 1)])
    }

    private func choose(_ row: Int) {
        guard rows.indices.contains(row), let item = rows[row].item else { return }
        onChoose?(item.target)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        // 注音等輸入法還在組字時，方向鍵、Return 與 Esc 先留給輸入法。
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            choose(table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].item == nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].item != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].item == nil ? 24 : 26 }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let selected = table.selectedRow
        for row in [previousSelectedRow, selected] where rows.indices.contains(row) {
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? QuickJumpResultCell
            cell?.updateSelection(row == selected)
        }
        previousSelectedRow = selected
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        rows[row].item == nil ? nil : QuickJumpResultRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .heading(let kind):
            let container = NSView()
            let label = Typography.sectionHeader(kind.title)
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Spacing.gutter),
                label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            ])
            return container
        case .item(let item):
            return QuickJumpResultCell(item: item, isSelected: row == tableView.selectedRow)
        }
    }
}

/// 清單用滑鼠選取，但方向鍵與輸入法都留在搜尋框。
private final class QuickJumpTable: NSTableView {
    var onClickRow: ((Int) -> Void)?
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        onClickRow?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

private final class QuickJumpResultRow: NSTableRowView {
    // 狀態圓點留在選單底色上，保留狀態顏色，反白只套在名稱與所屬 Workspace。
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        var rect = bounds.insetBy(dx: Spacing.tight, dy: 1)
        let statusColumn = StatusBadge.size + Spacing.small
        rect.origin.x += statusColumn
        rect.size.width -= statusColumn
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
    }
}

private final class QuickJumpResultCell: NSTableCellView {
    private let name: NSTextField
    private let workspace: NSTextField

    init(item: QuickJumpItem, isSelected: Bool) {
        name = NSTextField(labelWithString: item.name)
        workspace = NSTextField(labelWithString: item.workspaceName ?? "")
        super.init(frame: .zero)
        name.font = Typography.text
        name.lineBreakMode = .byTruncatingTail
        workspace.font = Typography.text
        workspace.alignment = .right
        workspace.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        workspace.lineBreakMode = .byTruncatingTail
        workspace.isHidden = item.workspaceName == nil
        name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        workspace.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let badge = StatusBadge()
        badge.status = item.status
        let labels = NSStackView(views: [badge, name, workspace])
        labels.orientation = .horizontal
        labels.alignment = .centerY
        labels.spacing = Spacing.small
        labels.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labels)
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.small),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.gutter),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            workspace.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.38),
        ])
        setAccessibilityLabel([item.name, item.workspaceName, item.status?.spokenName]
            .compactMap { $0 }.joined(separator: "，"))
        updateSelection(isSelected)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("QuickJumpResultCell 不支援從 Interface Builder 建立")
    }

    func updateSelection(_ selected: Bool) {
        name.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        workspace.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }
}
