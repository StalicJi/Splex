import AppKit

@MainActor
final class BotSidebarView: NSStackView {
    var onSelect: ((BotID) -> Void)?
    var onSelectGroup: ((BotGroupID) -> Void)?
    var onGroupAction: ((BotAction, BotGroupID) -> Void)?
    var onAction: ((BotAction, BotID) -> Void)?
    private let rows = BotUI.column(spacing: Spacing.hairline)
    private var entries: [Entry] = []
    private var rowWidth: NSLayoutDimension?
    private weak var addButton: NSButton?

    private struct Entry: Equatable {
        let selection: BotSelection
        let name: String
        let summary: String
        let time: Date?
        let selected: Bool
        let count: Int
        let avatar: Avatar
    }

    private enum Avatar: Equatable {
        case bot(BotAvatarStyle)
        case group([BotGroupMemberPresentation])

        var memberLabels: [String] {
            guard case .group(let members) = self else { return [] }
            return members.map { "\($0.roleName) \($0.name)" }
        }

        @MainActor var view: NSView {
            switch self {
            case .bot(let style): BotAvatar(style, size: .profile)
            case .group(let members): BotGroupAvatar(members)
            }
        }
    }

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
        let scroll = VerticalScrollView(content: rows)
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
        func entry(_ entry: BotSelection, name: String, fallback: String, avatar: Avatar, count: Int = 0) -> Entry {
            let latest = center.messages(in: entry.conversation).last
            let status = center.status(in: entry.conversation)
            let finished = latest?.workID.flatMap { work?.work($0) }.flatMap { $0.state == .finished ? $0 : nil }
            let body = finished?.stateText ?? latest.map { ($0.reply ?? $0.content).split(whereSeparator: \.isNewline)
                .first.map(String.init) ?? "" } ?? fallback
            let messageState = finished == nil ? latest?.state : nil
            let state: BotMessageState? = status.isWorking ? .working : messageState
            let summary = state.flatMap { $0 == .completed ? nil : $0.botStatusText }.map { $0 + " · " + body } ?? body
            return Entry(selection: entry, name: name, summary: summary, time: latest?.time,
                         selected: entry == selection, count: count, avatar: avatar)
        }
        let groups = work.map { work in
            work.groups.map { group in
                entry(.group(group.id), name: group.name, fallback: "小組",
                      avatar: .group(BotGroupMemberPresentation.members(of: group, in: work)),
                      count: work.works(in: group.id, section: .needsDecision).count)
            }
        } ?? []
        let updated = groups + center.bots.map {
            entry(.bot($0.id), name: $0.name, fallback: $0.agent.botDisplayName, avatar: .bot($0.avatar))
        }
        guard updated != entries else { return }
        entries = updated
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in entries {
            let isGroup = if case .group = entry.selection { true } else { false }
            let row = BotSidebarRow(name: entry.name, summary: entry.summary, time: entry.time,
                                    selected: entry.selected, count: entry.count, group: isGroup,
                                    avatar: entry.avatar.view, memberLabels: entry.avatar.memberLabels)
            switch entry.selection {
            case .bot(let id):
                row.onSelect = { [weak self] in self?.onSelect?(id) }
                row.onAction = { [weak self] action in self?.onAction?(action, id) }
            case .group(let id):
                row.onSelect = { [weak self] in self?.onSelectGroup?(id) }
                row.onAction = { [weak self] action in self?.onGroupAction?(action, id) }
            }
            rows.addArrangedSubview(row)
            let padding = SidebarTableRowView.cardSideInset * 2
            let fit = row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -padding)
            if let rowWidth {
                // 各區捲軸各自出現，卡片最多只能用兩邊都看得到的寬度。
                fit.priority = .defaultHigh
                NSLayoutConstraint.activate([
                    row.widthAnchor.constraint(lessThanOrEqualTo: rows.widthAnchor, constant: -padding),
                    row.widthAnchor.constraint(lessThanOrEqualTo: rowWidth, constant: -padding),
                ])
            }
            fit.isActive = true
        }
    }
}

@MainActor
private final class BotSidebarRow: NSButton {
    var onSelect: (() -> Void)?
    var onAction: ((BotAction) -> Void)?
    private let selected: Bool

    init(name: String, summary: String, time: Date?, selected: Bool, count: Int, group: Bool,
         avatar: NSView, memberLabels: [String]) {
        self.selected = selected
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(selectBot)
        let timeText = count > 0 ? "需要你 \(count)" : time.map { time in
            Calendar.current.isDateInToday(time) ? time.formatted(date: .omitted, time: .shortened)
                : time.formatted(.dateTime.month().day())
        } ?? ""
        toolTip = time.map {
            [name, summary, $0.formatted(date: .abbreviated, time: .shortened)].joined(separator: "\n")
        }
        let labels = [name, summary, timeText] + memberLabels
        setAccessibilityLabel(labels.filter { !$0.isEmpty }.joined(separator: "，"))
        setAccessibilityValue(selected ? "已選取" : "")
        let title = BotUI.label(name)
        title.font = Typography.textEmphasized
        let stamp = Typography.dataLabel(timeText)
        stamp.alignment = .right
        stamp.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let top = NSStackView(views: [title, stamp])
        top.distribution = .fill
        top.spacing = Spacing.tight
        let detail = BotUI.label(summary, subdued: true)
        let text = BotUI.column([top, detail], spacing: Spacing.hairline)
        top.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        detail.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor).isActive = true
        let content = NSStackView(views: [avatar, text])
        content.alignment = .centerY
        content.distribution = .fill
        content.spacing = Spacing.small
        content.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.tight, bottom: 0, right: Spacing.tight)
        BotUI.embed(content, in: self, inset: Spacing.tight)
        text.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.tight).isActive = true
        stamp.trailingAnchor.constraint(equalTo: top.trailingAnchor).isActive = true
        heightAnchor.constraint(equalToConstant: 44).isActive = true
        let menu = NSMenu()
        let entries = group ? [(BotAction.deleteGroup.groupTitle, #selector(deleteGroup))]
            : [("編輯 Bot…", #selector(editBot)), ("刪除 Bot…", #selector(deleteBot))]
        for (title, action) in entries {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        self.menu = menu
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = SidebarTableRowView.cornerRadius
        if selected || isHighlighted {
            (selected ? Chrome.selected : Chrome.hover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        if selected {
            TechAccent.border(against: Chrome.selected, in: effectiveAppearance).setStroke()
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                       xRadius: radius, yRadius: radius)
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    @objc private func selectBot() { onSelect?() }
    @objc private func editBot() { onAction?(.edit) }
    @objc private func deleteGroup() { onAction?(.deleteGroup) }
    @objc private func deleteBot() { onAction?(.delete) }
}


@MainActor
final class BotInactiveWorkspaceCard: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Chrome.selected.setFill()
        let radius = SidebarTableRowView.cornerRadius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
