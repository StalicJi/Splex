import AppKit

@MainActor
final class BotSidebarView: NSStackView {
    var onSelect: ((BotID) -> Void)?
    var onSelectGroup: ((BotGroupID) -> Void)?
    var onGroupAction: ((BotAction, BotGroupID) -> Void)?
    var onAction: ((BotAction, BotID) -> Void)?
    private let rows = BotUI.column(spacing: Spacing.hairline)
    private lazy var scroll = VerticalScrollView(content: rows)
    private var items: [BotSelection: BotSidebarRow] = [:]
    private var order: [BotSelection] = []
    private var rowWidth: NSLayoutDimension?
    private weak var addButton: NSButton?

    init(leading: CGFloat) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .width
        spacing = 0
        let add = BotUI.button("＋") { [weak self] in self?.showAddMenu() }
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        add.imagePosition = .imageOnly
        add.bezelStyle = .accessoryBarAction
        add.isBordered = false
        add.contentTintColor = .secondaryLabelColor
        add.toolTip = "新增 Bot 或小組"
        add.setAccessibilityLabel("新增 Bot 或小組")
        addButton = add
        let header = NSStackView(views: [Typography.sectionHeaderMono("BOTS"), NSView(), add])
        header.edgeInsets = NSEdgeInsets(top: Spacing.gutter, left: leading, bottom: Spacing.tight, right: Spacing.small)
        let inset = SidebarTableRowView.cardSideInset
        rows.edgeInsets = NSEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
        scroll.setAccessibilityLabel("Bot 清單")
        scroll.prefersContentHeight()
        addArrangedSubview(header)
        addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            header.widthAnchor.constraint(equalTo: widthAnchor),
            scroll.widthAnchor.constraint(equalTo: widthAnchor),
            scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 236),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func alignRows(to width: NSLayoutDimension) { rowWidth = width }

    private func showAddMenu() {
        guard let addButton else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "新增 Bot…", action: #selector(MainWindowController.newBot(_:)), keyEquivalent: "")
        let group = menu.addItem(withTitle: BotAction.createGroup.groupTitle,
                                 action: #selector(MainWindowController.groupBotAction(_:)), keyEquivalent: "")
        group.representedObject = BotAction.createGroup
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: addButton.bounds.minY), in: addButton)
    }

    func show(_ center: BotCenter, work: BotWorkCoordinator?, selection: BotSelection?) {
        let groups = work.map { work in work.groups.map { BotSidebarGroup.make($0, center: center, work: work) } } ?? []
        show(groups: groups, selection: selection) { claimed in
            center.bots.compactMap { bot in
                let item = BotSelection.bot(bot.id)
                guard claimed.insert(item).inserted else { return nil }
                let summary = BotSidebarEntry.Summary(conversation: item.conversation, center: center,
                                                      fallback: bot.agent.botDisplayName)
                return BotSidebarEntry(selection: item, name: bot.name, summary: summary,
                                       avatar: .bot(bot.avatar), selected: item == selection)
            }
        }
    }

    func show(groups: [BotSidebarGroup], standalone: [BotSidebarEntry], selection: BotSelection?) {
        show(groups: groups, selection: selection) { claimed in
            standalone.filter { claimed.insert($0.selection).inserted }
        }
    }

    private func show(groups: [BotSidebarGroup], selection: BotSelection?,
                      standaloneEntries: (inout Set<BotSelection>) -> [BotSidebarEntry]) {
        var claimed = Set<BotSelection>()
        let groupEntries = groups.flatMap { group -> [BotSidebarEntry] in
            guard claimed.insert(.group(group.id)).inserted else { return [] }
            return group.entries(selection: selection, claiming: &claimed)
        }
        let entries = groupEntries + standaloneEntries(&claimed)
        let nextOrder = entries.map(\.selection)
        let visible = Set(nextOrder)
        let existingOrder = order.filter { visible.contains($0) }
        let reordersRows = existingOrder != nextOrder.filter { items[$0] != nil }
        let clip = scroll.contentView
        let scrollY = clip.bounds.minY
        let responder = window?.firstResponder as? NSView
        let focused = responder.flatMap { view in items.values.first { view.isDescendant(of: $0) } }

        for key in order where !visible.contains(key) { items.removeValue(forKey: key)?.removeFromSuperview() }
        for (index, entry) in entries.enumerated() {
            let key = entry.selection
            if let item = items[key], (item.entry.parent == nil) == (entry.parent == nil) {
                item.show(entry)
                if reordersRows, rows.arrangedSubviews[index] !== item {
                    rows.removeArrangedSubview(item)
                    rows.insertArrangedSubview(item, at: index)
                }
            } else {
                items[key]?.removeFromSuperview()
                let item = makeRow(entry)
                items[key] = item
                rows.insertArrangedSubview(item, at: index)
                constrainWidth(of: item)
            }
        }
        let structureChanged = order != nextOrder
        order = nextOrder
        var groupTakingFocus: BotSidebarRow?
        if let focused, let responder {
            let current = items[focused.entry.selection]
            let parent = focused.entry.parent.flatMap { items[.group($0)] }
            let target = if current === focused { responder }
                else { current?.button ?? parent?.button }
            if let target, window?.firstResponder !== target { window?.makeFirstResponder(target) }
            if current == nil, let parent, parent.entry.collapsed == true, window?.firstResponder === parent.button {
                groupTakingFocus = parent
            }
        }
        if structureChanged, scrollY > 0 || groupTakingFocus != nil {
            (window?.contentView ?? self).layoutSubtreeIfNeeded()
            var bounds = clip.bounds
            bounds.origin.y = scrollY
            if let groupTakingFocus {
                let frame = groupTakingFocus.convert(groupTakingFocus.bounds, to: clip)
                if frame.minY < bounds.minY {
                    bounds.origin.y = frame.minY
                } else if frame.maxY > bounds.maxY {
                    bounds.origin.y = frame.maxY - bounds.height
                }
            }
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
        }
    }

    private func makeRow(_ entry: BotSidebarEntry) -> BotSidebarRow {
        let row = BotSidebarRow(entry)
        switch entry.selection {
        case .bot(let id):
            row.onSelect = { [weak self] in self?.onSelect?(id) }
            row.onAction = { [weak self] action in self?.onAction?(action, id) }
        case .group(let id):
            row.onSelect = { [weak self] in self?.onSelectGroup?(id) }
            row.onAction = { [weak self] action in self?.onGroupAction?(action, id) }
        }
        return row
    }

    private func constrainWidth(of row: NSView) {
        let padding = SidebarTableRowView.cardSideInset * 2
        let fit = row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -padding)
        if let rowWidth {
            // 兩區各自捲動，卡片寬度取兩區可見寬度的較小值。
            fit.priority = .defaultHigh
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(lessThanOrEqualTo: rows.widthAnchor, constant: -padding),
                row.widthAnchor.constraint(lessThanOrEqualTo: rowWidth, constant: -padding),
            ])
        }
        fit.isActive = true
    }
}
