import AppKit

@MainActor
final class DepartmentHistoryView: NSView, NSTextViewDelegate {
    private struct Row: Equatable {
        let entry: DepartmentConversationEntry
        let blocked: Set<DepartmentID>
        let paused: Bool
        let canRevealSender: Bool
    }

    private struct Draft {
        var text = ""
        var recipient: DepartmentRecipient
    }

    let tabs = TabStripView()
    let composer = IssueComposerTextView()
    let recipient = NSSegmentedControl()
    let send = DepartmentButton("插話")
    let pause = DepartmentButton("暫停對話")
    let newMessages = DepartmentButton("有新訊息", symbol: "arrow.down")
    let history = NSStackView()
    private(set) lazy var scroll = VerticalScrollView(content: history)
    private let badge = StatusBadge()
    private let participants = DepartmentViews.label("", font: Typography.dataEmphasized)
    private let topic = DepartmentViews.label("", color: .secondaryLabelColor)
    private let progress = Typography.dataLabel()
    private let hint = DepartmentViews.label("", color: .secondaryLabelColor)
    private let errorLabel = DepartmentViews.wrapped("", color: .secondaryLabelColor)
    private let composerUndo = UndoManager()
    private let footerStatus = DepartmentViews.label("")
    private let footerBadge = StatusBadge()
    private let footerCount = Typography.dataLabel()
    private let form = DepartmentFocusStack()
    private let empty = DepartmentFocusStack()
    private let paper = DepartmentSurface(fill: Chrome.panel, radius: 8)
    private var renderedRows: [Row] = []
    private var renderedParticipants: [DepartmentParticipant] = []
    private var renderedEnded = false
    private lazy var newMessageBar = DepartmentViews.row([DepartmentViews.spacer(), newMessages])
    private var drafts: [DepartmentConversationID: Draft] = [:]
    private var conversation: DepartmentConversation?
    private var configuringHistory = false
    private let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm"
        return format
    }()

    var onAction: ((DepartmentAction, DepartmentActionContext) -> Void)?
    var onSend: ((DepartmentConversationID, DepartmentRecipient, String) throws -> Void)?
    var onClose: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("department-history")
        setAccessibilityLabel("往來紀錄")

        let header = DepartmentViews.row([badge, participants, topic, DepartmentViews.spacer(), progress, pause])
        topic.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        header.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 10)
        pause.onPress = { [weak self] in self?.onAction?(.togglePause, .selection) }
        history.orientation = .vertical
        history.alignment = .width
        history.spacing = 0
        scroll.setAccessibilityLabel("對話訊息")
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollBoundsChanged), name: NSView.boundsDidChangeNotification,
            object: scroll.contentView)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)

        let live = newMessageBar
        live.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        live.identifier = NSUserInterfaceItemIdentifier("department-new-messages")
        newMessages.onPress = { [weak self] in self?.revealNewest() }
        live.isHidden = true

        let composerArea = makeComposer()
        let footer = DepartmentViews.row([footerBadge, footerStatus, DepartmentViews.spacer(), footerCount])
        footer.edgeInsets = NSEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        let footerSurface = DepartmentSurface(fill: Chrome.statusBar)
        DepartmentViews.pin(footer, in: footerSurface)

        let sections = DepartmentViews.column(
            [header, DepartmentViews.line(), scroll, live, DepartmentViews.line(), composerArea], spacing: 0)
        DepartmentViews.pin(sections, in: paper)
        form.orientation = .vertical
        form.alignment = .width
        form.spacing = Spacing.small
        form.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 0, right: 8)
        form.onEscape = { [weak self] in self?.onClose?() }
        for section in [paper, footerSurface] {
            form.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -16).isActive = true
        }

        let emptyMessage = DepartmentViews.label("還沒有對話。新增對話後，部門的往來會顯示在這裡。", color: .secondaryLabelColor)
        let add = DepartmentButton("新增對話…") { [weak self] in self?.onAction?(.newConversation, .selection) }
        add.identifier = NSUserInterfaceItemIdentifier("department-empty-add")
        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = Spacing.gutter
        empty.addArrangedSubview(emptyMessage)
        empty.addArrangedSubview(add)
        empty.onEscape = { [weak self] in self?.onClose?() }
        let background = DepartmentSurface(fill: Chrome.panel)
        DepartmentViews.pin(background, in: self)
        DepartmentViews.pin(form, in: background)
        empty.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: background.widthAnchor, constant: -24),
        ])
        form.isHidden = true
        tabs.setAccessibilityLabel("對話")
        tabs.addTitle = "新增對話與最近結束的對話"
        tabs.endTitle = "結束對話…"
        updatePaperBorder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(
        _ conversation: DepartmentConversation?, allPaused: Bool, count: Int, pending: Int,
        blocked: Set<DepartmentDeliveryAddress>, visiblePanes: Set<DepartmentID>, canStart: Bool
    ) {
        let changedTab = self.conversation?.id != conversation?.id
        let hadFocus = window?.firstResponder === composer
        self.conversation = conversation
        let closed = conversation?.state == .ended
        form.isHidden = conversation == nil
        empty.isHidden = conversation != nil
        (empty.arrangedSubviews.last as? NSButton)?.isEnabled = canStart
        guard let conversation else {
            replaceRows([], changedTab: changedTab)
            return
        }
        let paused = !closed && conversation.isPaused(allPaused: allPaused)
        let indicator: StatusIndicator = closed ? SessionStatus.exited.indicator
            : paused ? DepartmentViews.pause : SessionStatus.running.indicator
        badge.indicator = indicator
        participants.stringValue = conversation.participants.map(\.name).joined(separator: " ⇄ ")
        topic.stringValue = conversation.topic
        topic.toolTip = conversation.topic
        progress.stringValue = "來回 \(conversation.departmentMessageCount)/\(conversation.messageLimit)"
        pause.title = paused ? "繼續" : "暫停對話"
        pause.setAccessibilityLabel(pause.title)
        pause.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: nil)
        pause.isHidden = closed
        pause.isEnabled = !allPaused && !closed
        pause.toolTip = allPaused ? "請先按「全部繼續」" : nil
        footerBadge.indicator = indicator
        footerStatus.stringValue = switch (closed, paused) {
        case (true, _): "已結束"
        case (_, true): "已暫停，部門做完手上這一步就停下，不再互相傳話"
        default: conversation.participants.map(\.name).joined(separator: "、") + " 往來中"
        }
        footerStatus.toolTip = footerStatus.stringValue
        footerCount.stringValue = "\(count) 個部門 · \(pending) 件等你"
        hint.stringValue = paused ? "按「繼續」後，會先送出你的插話" : "做完手上這一步就會收到"
        composerArea.isHidden = closed
        if changedTab || recipient.segmentCount == 0 {
            loadDraft(for: conversation)
            errorLabel.isHidden = true
        } else {
            for (index, person) in conversation.participants.enumerated() {
                recipient.setLabel(person.name, forSegment: index)
            }
        }
        if (changedTab && hadFocus) || (closed && hadFocus) { focusHistory() }
        let displayed = conversation.entries.map { entry in
            let message = entry.message
            let canReveal: Bool = if case .department(let id) = message?.sender { visiblePanes.contains(id) } else { false }
            return Row(entry: entry, blocked: Set(blocked.filter { $0.messageID == message?.id }.map(\.recipientID)),
                       paused: paused && message != nil, canRevealSender: canReveal)
        }
        replaceRows(displayed, changedTab: changedTab)
    }

    func focusHistory() { window?.makeFirstResponder(conversation == nil ? empty : form) }

    func focusComposer(recipient department: DepartmentID? = nil) {
        guard let conversation, conversation.state != .ended else { return }
        if let department, let index = conversation.participants.firstIndex(where: { $0.id == department }) {
            recipient.selectedSegment = index
            storeDraft()
        }
        window?.makeFirstResponder(composer)
    }

    var hasNewMessages: Bool { !newMessageBar.isHidden }

    func revealNewest() {
        setNewMessages(false)
        layoutSubtreeIfNeeded()
        scrollToBottom()
    }

    func showFeedback(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
    }

    private let composerArea = NSStackView()

    private func makeComposer() -> NSStackView {
        composer.font = NSFont.systemFont(ofSize: ReadingType.bodySize)
        composer.textColor = .labelColor
        composer.isRichText = false
        composer.isAutomaticLinkDetectionEnabled = false
        composer.allowsUndo = true
        composer.drawsBackground = false
        composer.isVerticallyResizable = true
        composer.autoresizingMask = [.width]
        composer.textContainer?.widthTracksTextView = true
        composer.textContainerInset = NSSize(width: 6, height: 5)
        composer.placeholder = "補充條件、改方向，或直接回答它們的問題"
        composer.delegate = self
        composer.setAccessibilityLabel("插話內容")
        composer.onCommandReturn = { [weak self] in self?.submit() }
        composer.onCancel = { [weak self] in
            guard let self else { return }
            if composer.string.isEmpty { onClose?() } else { focusHistory() }
        }
        let editor = NSScrollView()
        editor.documentView = composer
        editor.drawsBackground = false
        editor.hasVerticalScroller = true
        editor.autohidesScrollers = true
        editor.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let input = DepartmentSurface(fill: Chrome.titlebar,
                                      stroke: Chrome.hairline(increasesContrast: Chrome.increasesContrast), radius: 7)
        DepartmentViews.pin(editor, in: input, inset: 1)

        recipient.segmentStyle = .rounded
        recipient.trackingMode = .selectOne
        recipient.controlSize = .small
        recipient.target = self
        recipient.action = #selector(recipientChanged)
        recipient.setAccessibilityLabel("插話對象")
        send.contentTintColor = TechAccent.text
        send.onPress = { [weak self] in self?.submit() }
        send.toolTip = "插話（⌘↩）"
        errorLabel.isHidden = true
        let target = DepartmentViews.row([DepartmentViews.label("插話給", font: Typography.textEmphasized),
                                          recipient, DepartmentViews.spacer(), hint])
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        composerArea.orientation = .vertical
        composerArea.alignment = .width
        composerArea.spacing = 6
        composerArea.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 10, right: 12)
        for section in [target, DepartmentViews.row([input, send]), errorLabel] {
            composerArea.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: composerArea.widthAnchor, constant: -24).isActive = true
        }
        send.isEnabled = false
        return composerArea
    }

    @objc private func recipientChanged() { storeDraft() }

    func undoManager(for view: NSTextView) -> UndoManager? { composerUndo }

    func textDidChange(_ notification: Notification) {
        storeDraft()
        errorLabel.isHidden = true
        refreshSend()
    }

    // 讓 NSTextView 把 Tab 留給視窗的焦點順序，Return 繼續交給文字系統處理。
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)):
            window?.selectNextKeyView(composer)
        case #selector(NSResponder.insertBacktab(_:)):
            window?.selectPreviousKeyView(composer)
        default:
            return false
        }
        return true
    }

    private func refreshSend() {
        send.isEnabled = conversation?.state != .ended && !composer.hasMarkedText()
            && (try? DepartmentCenter.validateBody(composer.string)) != nil
    }

    private func loadDraft(for conversation: DepartmentConversation) {
        let people = conversation.participants
        recipient.segmentCount = people.count + 1
        for (index, person) in people.enumerated() { recipient.setLabel(person.name, forSegment: index) }
        recipient.setLabel("兩邊", forSegment: people.count)
        let draft = drafts[conversation.id]
        if case .bothDepartments = draft?.recipient {
            recipient.selectedSegment = people.count
        } else if case .department(let id) = draft?.recipient {
            recipient.selectedSegment = people.firstIndex { $0.id == id } ?? 0
        } else {
            recipient.selectedSegment = 0
        }
        composer.string = draft?.text ?? ""
        composerUndo.removeAllActions()
        refreshSend()
    }

    private func currentRecipient() -> DepartmentRecipient? {
        guard let conversation else { return nil }
        let index = recipient.selectedSegment
        return conversation.participants.indices.contains(index)
            ? .department(conversation.participants[index].id) : .bothDepartments
    }

    private func storeDraft() {
        guard let conversation, let recipient = currentRecipient(), !composer.hasMarkedText() else { return }
        drafts[conversation.id] = Draft(text: composer.string, recipient: recipient)
    }

    private func submit() {
        guard let conversation, let recipient = currentRecipient(), let onSend,
              send.isEnabled, !composer.hasMarkedText() else { return }
        do {
            try onSend(conversation.id, recipient, composer.string)
            composer.string = ""
            composerUndo.removeAllActions()
            storeDraft()
            errorLabel.isHidden = true
            refreshSend()
        } catch {
            showFeedback(error.localizedDescription)
        }
    }

    private var isAtBottom: Bool {
        guard let document = scroll.documentView else { return true }
        return document.bounds.height - scroll.contentView.bounds.maxY <= 3
    }

    private func replaceRows(_ rows: [Row], changedTab: Bool) {
        let participants = conversation?.participants ?? []
        let ended = conversation?.state == .ended
        let needsRebuild = changedTab || renderedParticipants != participants || renderedEnded != ended
        guard rows != renderedRows || needsRebuild else { return }
        renderedParticipants = participants
        renderedEnded = ended
        let origin = scroll.contentView.bounds.origin
        let follow = changedTab || isAtBottom
        let hasNew = !changedTab && rows.count > renderedRows.count
        configuringHistory = true
        defer { configuringHistory = false }
        guard let conversation else {
            for view in history.arrangedSubviews { history.removeArrangedSubview(view); view.removeFromSuperview() }
            renderedRows = []
            setNewMessages(false)
            return
        }
        for index in history.arrangedSubviews.indices.reversed() where index >= rows.count || needsRebuild {
            let view = history.arrangedSubviews[index]
            history.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, row) in rows.enumerated() {
            if !needsRebuild, renderedRows.indices.contains(index), row == renderedRows[index] { continue }
            if index < history.arrangedSubviews.count {
                let old = history.arrangedSubviews[index]
                history.removeArrangedSubview(old)
                old.removeFromSuperview()
            }
            let view = makeRow(row, in: conversation)
            history.insertArrangedSubview(view, at: index)
            view.widthAnchor.constraint(equalTo: history.widthAnchor).isActive = true
        }
        renderedRows = rows
        setNewMessages(!follow && (hasNew || hasNewMessages))
        layoutSubtreeIfNeeded()
        if follow { scrollToBottom() } else { scroll.contentView.scroll(to: origin) }
        window?.recalculateKeyViewLoop()
    }

    private func scrollToBottom() {
        guard let document = scroll.documentView else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func setNewMessages(_ visible: Bool) { newMessageBar.isHidden = !visible }

    @objc private func scrollBoundsChanged() {
        if !configuringHistory, isAtBottom, hasNewMessages { setNewMessages(false) }
    }

    private func makeRow(_ row: Row, in conversation: DepartmentConversation) -> NSView {
        switch row.entry {
        case .system(let notice):
            let text = DepartmentViews.label("\(dateFormat.string(from: notice.createdAt))  \(notice.body)", color: .secondaryLabelColor)
            let mark = StatusBadge()
            if notice.body.contains("暫停") { mark.indicator = DepartmentViews.pause }
            let left = DepartmentViews.line()
            let right = DepartmentViews.line()
            let divider = DepartmentViews.row([left, mark, text, right])
            left.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
            divider.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
            return divider
        case .message(let message):
            return messageView(message, row: row, in: conversation)
        }
    }

    private func messageView(
        _ message: DepartmentMessage, row state: Row, in conversation: DepartmentConversation
    ) -> NSView {
        let userMessage = message.sender == .user
        let sender = userMessage ? "你" : conversation.senderName(message.sender)
        let kind: String
        let destination: String
        switch message.destination {
        case .user(let decision, _):
            kind = decision ? "等你決定" : message.kind.displayName
            destination = "你"
        case .departments(let states):
            kind = message.kind.displayName
            destination = conversation.participants.filter { states[$0.id] != nil }.map(\.name).joined(separator: "、")
        }
        let time = Typography.dataLabel(dateFormat.string(from: message.createdAt))
        time.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let who = DepartmentViews.label("\(sender)  →  \(destination)", font: Typography.textEmphasized,
                                        color: userMessage ? TechAccent.text : .labelColor)
        let type = DepartmentViews.label(kind, color: .secondaryLabelColor)
        let byline = DepartmentViews.row([who, type, DepartmentViews.spacer()])
        let body = DepartmentViews.wrapped(message.body, selectable: true)
        body.identifier = NSUserInterfaceItemIdentifier("department-message-body")
        var sections: [NSView] = [byline, body]
        if message.needsUserDecision, case .department(let author) = message.sender, conversation.state != .ended {
            let context = DepartmentActionContext.message(conversation.id, message.id)
            let reveal = button(.goToTerminal, .department(author))
            reveal.isEnabled = state.canRevealSender
            let actions = DepartmentViews.row([button(.reply, context), reveal, button(.handled, context)], spacing: 4)
            let waiting = StatusBadge()
            waiting.status = .waiting
            let approval = DepartmentViews.row(
                [waiting, DepartmentViews.wrapped("合併和 push 只有你能核准"), DepartmentViews.spacer(), actions])
            let card = DepartmentSurface(fill: Chrome.hover, stroke: Chrome.hairline(increasesContrast: Chrome.increasesContrast), radius: 6)
            DepartmentViews.pin(approval, in: card, inset: 6)
            sections.append(card)
        }
        sections += deliveryViews(for: message, row: state, in: conversation)
        let text = DepartmentViews.column(sections, spacing: 5)
        let row = DepartmentViews.row([time, text], spacing: 8)
        row.alignment = .top
        row.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        text.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16).isActive = true
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        let panel = DepartmentSurface(fill: userMessage ? TechAccent.color.withAlphaComponent(0.07) : nil)
        DepartmentViews.pin(DepartmentViews.column([row, DepartmentViews.line()], spacing: 0), in: panel)
        return panel
    }

    private func deliveryViews(
        for message: DepartmentMessage, row: Row, in conversation: DepartmentConversation
    ) -> [NSView] {
        switch message.destination {
        case .user(_, let held):
            return held ? [DepartmentViews.label("保留中", color: .secondaryLabelColor)] : []
        case .departments(let states):
            return conversation.participants.compactMap { person in
                guard let state = states[person.id] else { return nil }
                let context = DepartmentActionContext.delivery(.init(
                    conversationID: conversation.id, messageID: message.id, recipientID: person.id))
                let status: String
                let actions: [DepartmentButton]
                switch state {
                case .held:
                    status = message.sender == .user ? "繼續後送出" : "保留中，尚未送出"
                    actions = []
                case .unconfirmed:
                    status = "沒有確認收到"
                    actions = conversation.state == .ended ? [] : [button(.retry, context), button(.assumeDelivered, context)]
                case .waiting where row.paused:
                    status = message.sender == .user ? "繼續後送出" : "保留中，尚未送出"
                    actions = []
                case .waiting where row.blocked.contains(person.id):
                    status = "你在它的窗格打過字，可能還沒送出"
                    actions = [button(.sendNow, context)]
                case .unsent:
                    status = "未送出"
                    actions = []
                default:
                    return nil
                }
                let detail = DepartmentViews.wrapped("\(person.name) · \(status)", color: .secondaryLabelColor)
                return DepartmentViews.row([detail, DepartmentViews.spacer()] + actions, spacing: 5)
            }
        }
    }

    private func button(_ action: DepartmentAction, _ context: DepartmentActionContext) -> DepartmentButton {
        let button = DepartmentButton(action.title) { [weak self] in self?.onAction?(action, context) }
        button.tag = action.rawValue
        return button
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePaperBorder()
    }

    private func updatePaperBorder() {
        paper.stroke = TechAccent.border(against: Chrome.panel, in: effectiveAppearance)
    }
}

private extension DepartmentMessageKind {
    var displayName: String {
        switch self {
        case .assignment: "交辦"
        case .question: "提問"
        case .reply: "回覆"
        case .interjection: "插話"
        }
    }
}
