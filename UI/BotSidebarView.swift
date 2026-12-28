import AppKit

@MainActor
final class BotSidebarView: NSStackView {
    var onSelect: ((BotID) -> Void)?
    var onAction: ((BotAction, BotID) -> Void)?
    private let rows = BotUI.column(spacing: Spacing.hairline)
    private var entries: [Entry] = []
    private var rowWidth: NSLayoutDimension?

    private struct Entry: Equatable {
        let bot: BotID
        let name: String
        let summary: String
        let time: Date?
        let selected: Bool
    }

    init(leading: CGFloat) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .width
        spacing = 0
        let add = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Bot") ?? NSImage(),
                           target: nil, action: #selector(MainWindowController.newBot(_:)))
        add.bezelStyle = .accessoryBarAction
        add.isBordered = false
        add.contentTintColor = .secondaryLabelColor
        add.toolTip = "新增 Bot"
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

    func show(_ center: BotCenter, selected: BotID?) {
        let updated = center.bots.map { bot in
            let messages = center.messages(in: bot.directConversationID)
            let latest = messages.last
            let status = center.status(in: bot.directConversationID)
            let body = latest.map { ($0.reply ?? $0.content).split(whereSeparator: \.isNewline)
                .first.map(String.init) ?? "" } ?? bot.agent.botDisplayName
            let state: BotMessageState? = status.isWorking ? .working : latest?.state
            let summary = state.flatMap { $0 == .completed ? nil : $0.botStatusText }.map { $0 + " · " + body } ?? body
            return Entry(bot: bot.id, name: bot.name, summary: summary, time: latest?.time, selected: bot.id == selected)
        }
        guard updated != entries else { return }
        entries = updated
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in entries {
            let row = BotSidebarRow(name: entry.name, summary: entry.summary, time: entry.time, selected: entry.selected)
            row.onSelect = { [weak self] in self?.onSelect?(entry.bot) }
            row.onAction = { [weak self] action in self?.onAction?(action, entry.bot) }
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

    init(name: String, summary: String, time: Date?, selected: Bool) {
        self.selected = selected
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(selectBot)
        let timeText = time.map { time in
            Calendar.current.isDateInToday(time) ? time.formatted(date: .omitted, time: .shortened)
                : time.formatted(.dateTime.month().day())
        } ?? ""
        toolTip = time.map {
            [name, summary, $0.formatted(date: .abbreviated, time: .shortened)].joined(separator: "\n")
        }
        setAccessibilityLabel([name, summary, timeText].filter { !$0.isEmpty }.joined(separator: "，"))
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
        let content = NSStackView(views: [BotAvatar(name), text])
        content.alignment = .centerY
        content.distribution = .fill
        content.spacing = Spacing.small
        content.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.tight, bottom: 0, right: Spacing.tight)
        BotUI.embed(content, in: self, inset: Spacing.tight)
        text.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.tight).isActive = true
        stamp.trailingAnchor.constraint(equalTo: top.trailingAnchor).isActive = true
        heightAnchor.constraint(equalToConstant: 44).isActive = true
        let menu = NSMenu()
        for (title, action) in [("編輯 Bot…", #selector(editBot)), ("刪除 Bot…", #selector(deleteBot))] {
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
