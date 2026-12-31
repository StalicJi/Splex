import AppKit

@MainActor
final class BotSidebarRow: NSView, NSMenuItemValidation {
    var onSelect: (() -> Void)?
    var onAction: ((BotAction) -> Void)?
    var onDrag: ((NSEvent) -> Void)? {
        get { conversation.onDrag }
        set { conversation.onDrag = newValue }
    }
    var onMove: ((BotAction) -> Bool)?
    private var moves: [BotAction] = []
    private(set) var entry: BotSidebarEntry

    private let conversation = BotSidebarConversationButton(frame: .zero)
    var button: NSButton { conversation }
    private let disclosure: BotSidebarDisclosure?
    private let title = BotUI.label("")
    private let detail = BotUI.label("", subdued: true)
    private let statusSuffix = BotUI.label("", subdued: true)
    private let stamp = Typography.dataLabel()
    private let badge = StatusBadge()
    private let avatarSlot = NSView()
    private var avatar: NSView?

    init(_ entry: BotSidebarEntry) {
        self.entry = entry
        disclosure = entry.collapsed.map { _ in BotSidebarDisclosure(frame: .zero) }
        super.init(frame: .zero)
        setAccessibilityElement(false)
        conversation.isBordered = false
        conversation.focusRingType = .exterior
        conversation.target = self
        conversation.action = #selector(selectConversation)
        BotUI.embed(conversation, in: self)

        let member = entry.parentSelection != nil
        let side = member ? BotAvatar.Size.small.rawValue : BotAvatar.Size.profile.rawValue
        avatarSlot.widthAnchor.constraint(equalToConstant: side).isActive = true
        avatarSlot.heightAnchor.constraint(equalTo: avatarSlot.widthAnchor).isActive = true
        title.font = Typography.textEmphasized
        title.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        if member { stamp.font = Typography.text }
        stamp.alignment = .right
        stamp.setContentCompressionResistancePriority(.required, for: .horizontal)
        let tail = NSStackView(views: member ? [badge, stamp] : [stamp])
        tail.spacing = 0
        let top = NSStackView(views: [title, tail])
        top.alignment = .centerY
        top.spacing = Spacing.tight
        let summary: NSView
        if disclosure != nil {
            statusSuffix.setContentCompressionResistancePriority(.required, for: .horizontal)
            let summaryLine = NSStackView(views: [detail, statusSuffix])
            summaryLine.alignment = .centerY
            summaryLine.spacing = 0
            summary = summaryLine
        } else {
            summary = detail
        }
        let text = BotUI.column(member && entry.discussionParent == nil ? [top] : [top, summary], spacing: Spacing.hairline)
        top.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        tail.trailingAnchor.constraint(equalTo: top.trailingAnchor).isActive = true
        if summary.superview != nil {
            summary.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor,
                                           constant: disclosure == nil ? 0 : -Spacing.section).isActive = true
        }
        let line = NSStackView(views: [avatarSlot, text])
        line.alignment = .centerY
        line.spacing = Spacing.small
        line.translatesAutoresizingMaskIntoConstraints = false
        conversation.addSubview(line)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: member ? 34 : 46),
            line.leadingAnchor.constraint(equalTo: conversation.leadingAnchor, constant: member ? 22 : Spacing.small),
            line.trailingAnchor.constraint(equalTo: conversation.trailingAnchor, constant: -Spacing.small),
            line.centerYAnchor.constraint(equalTo: conversation.centerYAnchor),
            text.trailingAnchor.constraint(equalTo: line.trailingAnchor),
        ])

        let menu = NSMenu()
        if let disclosure {
            disclosure.isBordered = false
            disclosure.imagePosition = .imageOnly
            disclosure.contentTintColor = .secondaryLabelColor
            disclosure.focusRingType = .exterior
            disclosure.target = self
            disclosure.action = #selector(toggleGroup)
            disclosure.translatesAutoresizingMaskIntoConstraints = false
            addSubview(disclosure, positioned: .above, relativeTo: conversation)
            NSLayoutConstraint.activate([
                disclosure.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.tight),
                disclosure.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.tight),
                disclosure.heightAnchor.constraint(equalToConstant: 20),
                disclosure.widthAnchor.constraint(equalTo: disclosure.heightAnchor),
            ])
            menu.addItem(withTitle: BotAction.deleteGroup.groupTitle, action: #selector(deleteGroup), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: "編輯 Bot…", action: #selector(editBot), keyEquivalent: "").target = self
            menu.addItem(withTitle: "刪除 Bot…", action: #selector(deleteBot), keyEquivalent: "").target = self
        }
        if !member, !entry.selection.isDiscussion {
            for move in BotAction.sidebarMoves {
                let item = menu.addItem(withTitle: move.groupTitle, action: #selector(moveRow(_:)), keyEquivalent: "")
                item.representedObject = move
                item.target = self
            }
        }
        conversation.menu = menu
        updateAvatar()
        updateLabels()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setMoves(_ available: [BotAction]) {
        moves = available
        conversation.setAccessibilityCustomActions(moves.map { move in
            NSAccessibilityCustomAction(name: move.groupTitle) { [weak self] in
                self?.onMove?(move) == true
            }
        })
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(deleteGroup), entry.selection.isDiscussion {
            menuItem.toolTip = entry.deletionProblem
            return entry.deletionProblem == nil
        }
        guard let move = menuItem.representedObject as? BotAction else { return true }
        return moves.contains(move)
    }

    @objc private func moveRow(_ sender: NSMenuItem) {
        if let move = sender.representedObject as? BotAction { _ = onMove?(move) }
    }

    func show(_ entry: BotSidebarEntry) {
        let previous = self.entry
        guard entry != previous else { return }
        self.entry = entry
        if entry.avatar != previous.avatar { updateAvatar() }
        updateLabels()
    }

    private func updateAvatar() {
        switch entry.avatar {
        case .bot(let style):
            if let avatar = avatar as? BotAvatar {
                avatar.show(style)
                return
            }
            avatar = BotAvatar(style, size: entry.parentSelection == nil ? .profile : .small)
        case .group(let members):
            avatar?.removeFromSuperview()
            avatar = BotGroupAvatar(members)
        }
        if let avatar { BotUI.embed(avatar, in: avatarSlot) }
    }

    private func updateLabels() {
        title.stringValue = entry.name
        switch entry.summary.content {
        case .plain(let text):
            detail.stringValue = text
            statusSuffix.isHidden = true
        case .namedStatus(let names, let suffix):
            detail.stringValue = names
            statusSuffix.stringValue = suffix
            statusSuffix.isHidden = false
        }
        detail.isHidden = entry.parentSelection != nil && entry.pausedReason == nil
        stamp.stringValue = entry.pausedReason != nil ? "暫停" : entry.role.map { entry.working ? "工作中" : $0 } ?? entry.stamp
        badge.status = entry.working ? .running : nil
        badge.isHidden = !entry.working
        conversation.isEnabled = entry.selectable
        conversation.selected = entry.selected
        conversation.toolTip = entry.toolTip
        conversation.setAccessibilityLabel(entry.accessibilityLabel)
        conversation.setAccessibilityValue(entry.selected ? "已選取" : "")

        if let disclosure, let collapsed = entry.collapsed {
            let label = "\(collapsed ? "展開" : "收合") \(entry.name)"
            disclosure.image = NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
                                       accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            disclosure.toolTip = label
            disclosure.setAccessibilityLabel(label)
            disclosure.setAccessibilityValue(collapsed ? "已收合" : "已展開")
            disclosure.setAccessibilityExpanded(!collapsed)
        }
    }

    @objc private func selectConversation() { onSelect?() }
    @objc private func toggleGroup() { onAction?(.toggleGroup) }
    @objc private func editBot() { onAction?(.edit) }
    @objc private func deleteGroup() { onAction?(.deleteGroup) }
    @objc private func deleteBot() { onAction?(.delete) }
}

@MainActor
private final class BotSidebarConversationButton: NSButton {
    var onDrag: ((NSEvent) -> Void)?
    var selected = false {
        didSet { if oldValue != selected { needsDisplay = true } }
    }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        guard onDrag != nil else {
            super.mouseDown(with: event)
            return
        }
        trackSidebarClick(event, onDrag: onDrag)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { card(in: bounds).fill() }

    override func draw(_ dirtyRect: NSRect) {
        if selected || isHighlighted {
            (selected ? Chrome.selected : Chrome.hover).setFill()
            card(in: bounds).fill()
        }
        if selected {
            TechAccent.border(against: Chrome.selected, in: effectiveAppearance).setStroke()
            card(in: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    private func card(in rect: NSRect) -> NSBezierPath {
        let radius = SidebarTableRowView.cornerRadius
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
}

@MainActor
private final class BotSidebarDisclosure: NSButton {
    override var acceptsFirstResponder: Bool { isEnabled }

    override func mouseDown(with event: NSEvent) { trackSidebarClick(event) }

    override func keyDown(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == " ",
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else {
            super.keyDown(with: event)
            return
        }
        if !event.isARepeat { performClick(nil) }
    }
}

private extension NSButton {
    func trackSidebarClick(_ event: NSEvent, onDrag: ((NSEvent) -> Void)? = nil) {
        guard let window, isEnabled else { return }
        highlight(true)
        defer { highlight(false) }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let isInside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp {
                if isInside { sendAction(action, to: target) }
                return
            }
            if let onDrag, TerminalTransfer.isDrag(from: event.locationInWindow, to: next.locationInWindow) {
                highlight(false)
                onDrag(next)
                return
            }
            highlight(isInside)
        }
    }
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
