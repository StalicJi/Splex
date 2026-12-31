import AppKit

@MainActor
final class BotSidebarView: NSStackView {
    var onSelect: ((BotID) -> Void)?
    var onSelectDiscussion: ((BotDiscussionID) -> Void)?
    var onDiscussionAction: ((BotAction, BotDiscussionID) -> Void)?
    var onSelectGroup: ((BotGroupID) -> Void)?
    var onGroupAction: ((BotAction, BotGroupID) -> Void)?
    var onAction: ((BotAction, BotID) -> Void)?
    var onMove: ((BotSelection, [BotSelection]) -> Bool)?
    let rows = BotUI.column(spacing: Spacing.hairline)
    lazy var scroll = VerticalScrollView(content: rows)
    private var items: [BotSelection: BotSidebarRow] = [:]
    private var order: [BotSelection] = []
    var topLevel: [BotSelection] { order.filter { items[$0]?.entry.parentSelection == nil } }
    var movableTopLevel: [BotSelection] { topLevel.filter { !$0.isDiscussion } }
    var drag: BotSidebarDrag?
    let dropGap = BotSidebarDropGap()
    private var deferredEntries: [BotSidebarEntry]?
    var beginDragSession: ((BotSidebarDrag, NSDraggingItem, NSEvent) -> Void)?
    private var rowWidth: NSLayoutDimension?
    private weak var addButton: NSButton?

    init(leading: CGFloat) {
        super.init(frame: .zero)
        registerForDraggedTypes([BotSidebarDrag.type])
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

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { leaveDrop() }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { completeDrop(sender) }

    private func showAddMenu() {
        guard let addButton else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "新增 Bot…", action: #selector(MainWindowController.newBot(_:)), keyEquivalent: "")
        for action in [BotAction.createDiscussion, .createGroup] {
            let group = menu.addItem(withTitle: action.groupTitle,
                                     action: #selector(MainWindowController.groupBotAction(_:)), keyEquivalent: "")
            group.representedObject = action
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: addButton.bounds.minY), in: addButton)
    }

    func show(_ center: BotCenter, work: BotWorkCoordinator?, selection: BotSelection?,
              discussion: BotDiscussionCoordinator? = nil) {
        let groups = work.map { work in work.groups.map { BotSidebarGroup.make($0, center: center, work: work) } } ?? []
        let discussions = discussion.map { coordinator in
            coordinator.groups.map { BotSidebarGroup.make($0, center: center, discussion: coordinator) }
        } ?? []
        show(groups: groups + discussions, selection: selection, preferred: discussions.map(\.item) + center.sidebarSelections) { claimed in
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

    private func show(groups: [BotSidebarGroup], selection: BotSelection?, preferred: [BotSelection] = [],
                      standaloneEntries: (inout Set<BotSelection>) -> [BotSidebarEntry]) {
        var claimed = Set<BotSelection>()
        let groupEntries = groups.flatMap { group -> [BotSidebarEntry] in
            guard claimed.insert(group.item).inserted else { return [] }
            return group.entries(selection: selection, claiming: &claimed)
        }
        let defaults = groupEntries + standaloneEntries(&claimed)
        func root(_ entry: BotSidebarEntry) -> BotSelection { entry.parentSelection ?? entry.selection }
        var blocks = Dictionary(grouping: defaults, by: root)
        let entries = (preferred + defaults.map(root)).flatMap { blocks.removeValue(forKey: $0) ?? [] }
        if drag != nil {
            deferredEntries = entries
            for var entry in entries {
                guard let item = items[entry.selection] else { continue }
                entry.parent = item.entry.parent
                entry.discussionParent = item.entry.discussionParent
                entry.role = item.entry.role
                entry.collapsed = item.entry.collapsed
                item.show(entry)
            }
            return
        }
        render(entries)
    }

    func applyDeferredEntries() {
        if let deferredEntries { render(deferredEntries) }
    }

    private func render(_ entries: [BotSidebarEntry]) {
        deferredEntries = nil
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
            if let item = items[key], (item.entry.parentSelection == nil) == (entry.parentSelection == nil),
               (item.entry.discussionParent == nil) == (entry.discussionParent == nil) {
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
        if structureChanged {
            for key in topLevel {
                items[key]?.setMoves(BotAction.sidebarMoves.filter { canMove(key, $0) })
            }
        }
        var groupTakingFocus: BotSidebarRow?
        if let focused, let responder {
            let current = items[focused.entry.selection]
            let parent = focused.entry.parentSelection.flatMap { items[$0] }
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

    func canMove(_ item: BotSelection, _ move: BotAction) -> Bool {
        moveDestination(item, move) != nil
    }

    @discardableResult
    func move(_ item: BotSelection, _ move: BotAction) -> Bool {
        guard let before = moveDestination(item, move), onMove?(item, before) == true else { return false }
        (window?.contentView ?? self).layoutSubtreeIfNeeded()
        if let row = items[item] { row.scrollToVisible(row.bounds) }
        return true
    }

    private func moveDestination(_ item: BotSelection, _ move: BotAction) -> [BotSelection]? {
        guard drag == nil else { return nil }
        let top = movableTopLevel
        guard let index = top.firstIndex(of: item) else { return nil }
        switch move {
        case .moveUp where index > 0: return [top[index - 1]]
        case .moveDown where index + 1 < top.count: return Array(top.dropFirst(index + 2).prefix(1))
        default: return nil
        }
    }

    private func makeRow(_ entry: BotSidebarEntry) -> BotSidebarRow {
        let row = BotSidebarRow(entry)
        if entry.parentSelection == nil, !entry.selection.isDiscussion {
            let item = entry.selection
            row.onDrag = { [weak self] event in self?.startDrag(item, event: event) }
            row.onMove = { [weak self] action in self?.move(item, action) == true }
        }
        switch entry.selection {
        case .bot(let id):
            row.onSelect = { [weak self] in self?.onSelect?(id) }
            row.onAction = { [weak self] action in self?.onAction?(action, id) }
        case .discussion(let id):
            row.onSelect = { [weak self] in self?.onSelectDiscussion?(id) }
            row.onAction = { [weak self] action in self?.onDiscussionAction?(action, id) }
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
