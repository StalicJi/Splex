import AppKit

@MainActor
final class BotChatView: NSView, NSTextViewDelegate {
    var onEdit: (() -> Void)?
    var onEscape: (() -> Void)?
    var onOpenWork: ((BotWorkID) -> Void)?
    private let work: BotWorkCoordinator?
    private let center: BotCenter
    private(set) var selection: BotSelection?
    var botID: BotID? { if case .bot(let id) = selection { id } else { nil } }
    var groupID: BotGroupID? { if case .group(let id) = selection { id } else { nil } }
    private var drafts: [BotSelection: String] = [:]
    private let draftUndo = UndoManager()
    private var renderedCards: [BotWorkID: WorkCard] = [:]
    private var rendered: [BotMessage] = []
    private var renderedAvatars: [MessageAvatars] = []
    private var renderedName = ""
    private var timer: Timer?
    private var startedAt: Date?
    private weak var workingLabel: NSTextField?

    private let title = BotUI.label("")
    private let provider = BotUI.label("", subdued: true)
    private let messages = BotUI.column(spacing: Spacing.section)
    private(set) lazy var history = VerticalScrollView(content: messages)
    private let empty = BotUI.label("傳訊息開始對話。", subdued: true)
    let composer = IssueComposerTextView()
    private let recipient = BotUI.label("", subdued: true, wraps: true)
    private lazy var editButton = BotUI.button("編輯") { [weak self] in self?.onEdit?() }
    private let feedback = BotUI.label("", subdued: true, wraps: true)
    private(set) lazy var sendButton = BotUI.button("送出 ⌘↩") { [weak self] in self?.send() }
    private var actionError: String?
    private var positionBeforeResize: HistoryPosition?

    private struct WorkCard: Equatable {
        let title: String
        let status: String
    }

    private struct MessageAvatars: Equatable {
        let sender: BotAvatarStyle?
        let responder: BotAvatarStyle?
    }

    private struct HistoryPosition {
        let origin: NSPoint
        let followsBottom: Bool
    }

    init(center: BotCenter, work: BotWorkCoordinator? = nil) {
        self.center = center
        self.work = work
        super.init(frame: .zero)

        title.font = Typography.textEmphasized
        let header = NSStackView(views: [title, provider, NSView(), editButton])
        header.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: Spacing.section,
                                        bottom: Spacing.tight, right: Spacing.gutter)
        header.alignment = .centerY

        messages.edgeInsets = NSEdgeInsets(top: Spacing.section, left: Spacing.section,
                                           bottom: Spacing.section, right: Spacing.section)
        messages.addArrangedSubview(empty)
        history.setAccessibilityLabel("Bot 對話")

        let inputScroll = NSScrollView()
        inputScroll.borderType = .bezelBorder
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.documentView = composer
        composer.autoresizingMask = [.width]
        composer.isVerticallyResizable = true
        composer.isHorizontallyResizable = false
        composer.textContainer?.widthTracksTextView = true
        composer.isRichText = false
        composer.allowsUndo = true
        composer.drawsBackground = false
        composer.textColor = .labelColor
        composer.isAutomaticLinkDetectionEnabled = false
        composer.isAutomaticQuoteSubstitutionEnabled = false
        composer.font = NSFont.systemFont(ofSize: ReadingType.bodySize)
        composer.textContainerInset = NSSize(width: Spacing.tight, height: Spacing.tight)
        composer.setAccessibilityLabel("訊息")
        composer.delegate = self
        composer.onCommandReturn = { [weak self] in self?.send() }
        composer.onCancel = { [weak self] in self?.onEscape?() }

        let input = NSStackView(views: [inputScroll, sendButton])
        input.alignment = .centerY
        inputScroll.heightAnchor.constraint(equalToConstant: 56).isActive = true
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let footer = BotUI.column([input, recipient, feedback], spacing: Spacing.tight)
        footer.edgeInsets = NSEdgeInsets(top: Spacing.small, left: Spacing.gutter,
                                         bottom: Spacing.gutter, right: Spacing.gutter)
        input.widthAnchor.constraint(equalTo: footer.widthAnchor, constant: -Spacing.gutter * 2).isActive = true
        for note in [recipient, feedback] {
            note.widthAnchor.constraint(lessThanOrEqualTo: input.widthAnchor).isActive = true
        }

        let topRule = ChromeRuleView()
        let bottomRule = ChromeRuleView()
        let column = BotUI.column([header, topRule, history, bottomRule, footer], spacing: 0)
        for section in column.arrangedSubviews {
            section.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        for rule in [topRule, bottomRule] { rule.heightAnchor.constraint(equalToConstant: 1).isActive = true }
        BotUI.embed(column, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.panel.setFill()
        dirtyRect.fill()
    }

    override func setFrameSize(_ newSize: NSSize) {
        rememberHistoryBeforeResize(to: newSize)
        super.setFrameSize(newSize)
    }

    override var frame: NSRect {
        willSet { rememberHistoryBeforeResize(to: newValue.size) }
    }

    override func layout() {
        super.layout()
        guard let position = positionBeforeResize else { return }
        positionBeforeResize = nil
        restoreHistoryPosition(position)
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    func show(_ bot: Bot) {
        show(.bot(bot.id), name: bot.name, detail: bot.agent.botDisplayName)
    }

    func show(_ group: BotGroup) {
        let members = work.map { BotGroupMemberPresentation.members(of: group, in: $0) } ?? []
        let detail = members.map(\.bot.name).joined(separator: " · ")
        show(.group(group.id), name: group.name, detail: detail)
    }

    private func show(_ next: BotSelection, name: String, detail: String) {
        let switching = selection != next
        preservingHistoryPosition(forceBottom: switching) {
            if switching {
                saveDraft()
                selection = next
                replaceDraft(with: drafts[next] ?? "")
                actionError = nil
            }
            title.stringValue = name
            composer.placeholder = "傳訊息給\(name)"
            provider.stringValue = detail
            editButton.isHidden = groupID != nil
            startedAt = center.status(in: next.conversation).startedAt
            render(center.messages(in: next.conversation), name: name, reset: switching)
            updateClock()
            updateComposer()
        }
    }

    func close() {
        saveDraft()
        selection = nil
        positionBeforeResize = nil
        startedAt = nil
        updateClock()
    }

    func forgetDraft(for selection: BotSelection) { drafts[selection] = nil }

    func undoManager(for view: NSTextView) -> UndoManager? { draftUndo }

    private func replaceDraft(with value: String) {
        composer.breakUndoCoalescing()
        composer.string = value
        draftUndo.removeAllActions()
    }

    func focus() { window?.makeFirstResponder(composer) }

    func textDidChange(_ notification: Notification) {
        actionError = nil
        preservingHistoryPosition { updateComposer() }
    }

    func send() {
        guard let selection, sendButton.isEnabled, !composer.hasMarkedText() else { return }
        do {
            switch selection {
            case .bot(let id): try center.send(composer.string, to: id)
            case .group(let id): try work?.send(composer.string, in: id)
            }
            replaceDraft(with: "")
            drafts[selection] = nil
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
        preservingHistoryPosition { updateComposer() }
    }

    private func saveDraft() {
        if let selection { drafts[selection] = composer.string.isEmpty ? nil : composer.string }
    }

    private func updateComposer() {
        guard let selection else { return }
        let queued = center.status(in: selection.conversation).hasQueuedMessage
        let tooLong = composer.string.count > BotPrompt.messageLimit
        let first = groupID.flatMap { work?.recipient(of: composer.string, in: $0) }
        recipient.stringValue = first.map { "\($0.name)先回覆" } ?? ""
        recipient.isHidden = first == nil
        sendButton.isEnabled = !queued && !tooLong && !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hint = actionError ?? (queued ? BotActionError.queueFull.localizedDescription
                                    : tooLong ? BotActionError.longMessage.localizedDescription : nil)
        feedback.stringValue = [hint, center.persistenceError].compactMap { $0 }.joined(separator: "\n")
        feedback.isHidden = feedback.stringValue.isEmpty
    }

    private func render(_ turns: [BotMessage], name: String, reset: Bool) {
        var cards: [BotWorkID: WorkCard] = [:]
        for turn in turns {
            if let id = cardID(for: turn), cards[id] == nil, let item = work?.work(id) {
                cards[id] = WorkCard(title: item.brief.title, status: item.state.label)
            }
        }
        let styles = Dictionary(center.bots.map { ($0.id, $0.avatar) }, uniquingKeysWith: { first, _ in first })
        func style(_ id: BotID) -> BotAvatarStyle { styles[id] ?? .legacyAvatar(for: id) }
        func style(for sender: BotSender, fallback: BotID) -> BotAvatarStyle? {
            guard sender.kind == .bot else { return nil }
            return style(UUID(uuidString: sender.id).map(BotID.init) ?? fallback)
        }
        let avatars = turns.map { turn -> MessageAvatars in
            guard turn.workNoticeKind == nil else { return MessageAvatars(sender: nil, responder: nil) }
            return MessageAvatars(sender: style(for: turn.sender, fallback: turn.botID),
                                  responder: turn.responder.map { style(for: $0, fallback: turn.botID) }
                                      ?? style(turn.botID))
        }
        guard reset || rendered != turns || renderedName != name || renderedCards != cards
                || renderedAvatars != avatars else { return }
        let shared = reset || renderedName != name ? 0 : zip(rendered, turns).enumerated().prefix {
            $0.element.0 == $0.element.1 && renderedAvatars[$0.offset] == avatars[$0.offset]
        }.count
        if renderedCards != cards {
            for (turn, row) in zip(turns.prefix(shared), messages.arrangedSubviews.dropFirst()) {
                guard let id = cardID(for: turn), renderedCards[id] != cards[id], let row = row as? NSStackView else {
                    continue
                }
                updateCard(in: row, id: id, card: cards[id])
            }
        }
        renderedCards = cards
        // 保留未變動的列及其文字選取。往上閱讀時維持捲動位置。
        messages.arrangedSubviews.dropFirst(shared + 1).forEach { $0.removeFromSuperview() }
        rendered = turns
        renderedAvatars = avatars
        renderedName = name
        empty.isHidden = !turns.isEmpty

        for (turn, avatar) in zip(turns, avatars).dropFirst(shared) {
            let row = makeRow(turn, botName: name, avatars: avatar)
            messages.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: messages.widthAnchor, constant: -Spacing.section * 2).isActive = true
        }
    }

    private var historyPosition: HistoryPosition {
        let clip = history.contentView
        let height = history.documentView?.bounds.height ?? 0
        return HistoryPosition(origin: clip.bounds.origin, followsBottom: height - clip.bounds.maxY < 2)
    }

    private func rememberHistoryBeforeResize(to size: NSSize) {
        guard selection != nil, frame.size != size, positionBeforeResize == nil else { return }
        positionBeforeResize = historyPosition
        needsLayout = true
    }

    private func preservingHistoryPosition(forceBottom: Bool = false, _ update: () -> Void) {
        let previous = positionBeforeResize ?? historyPosition
        update()
        // 訊息與輸入區的高度都會影響歷史區能捲到的底部。
        layoutSubtreeIfNeeded()
        restoreHistoryPosition(HistoryPosition(origin: previous.origin, followsBottom: forceBottom || previous.followsBottom))
    }

    private func restoreHistoryPosition(_ position: HistoryPosition) {
        history.layoutSubtreeIfNeeded()
        let clip = history.contentView
        let bottom = max(0, (history.documentView?.bounds.height ?? 0) - clip.bounds.height)
        clip.scroll(to: NSPoint(x: position.origin.x, y: position.followsBottom ? bottom : min(position.origin.y, bottom)))
        history.reflectScrolledClipView(clip)
    }

    private func makeRow(_ turn: BotMessage, botName: String, avatars: MessageAvatars) -> NSView {
        if turn.workNoticeKind != nil { return noticeRow(turn) }
        let author = turn.sender.kind == .user ? "你" : turn.sender.name
        let prompt = bubble(author, detail: turn.time.formatted(date: .omitted, time: .shortened), body: turn.content, avatar: avatars.sender)
        let detail = turn.state == .completed ? turn.duration.map {
            let duration = BotUI.duration($0)
            return duration == "已完成" ? duration : "工作了 \(duration)"
        } ?? turn.state.botStatusText : turn.state.botStatusText
        let responder = turn.responder?.name ?? botName
        let reply = bubble(responder, detail: detail, body: turn.reply, avatar: avatars.responder)
        if turn.state == .working { workingLabel = reply.detail }
        if turn.addedToMemory { reply.content.addArrangedSubview(BotUI.label("已加到記憶", subdued: true)) }
        if let note = turn.note {
            let label = BotUI.label(note, subdued: true, wraps: true)
            reply.content.addArrangedSubview(label)
            label.widthAnchor.constraint(lessThanOrEqualTo: reply.content.widthAnchor).isActive = true
        }
        if turn.state == .working {
            reply.content.addArrangedSubview(BotUI.button("停止") { [weak self] in
                guard let self else { return }
                if let id = turn.workID { work?.stop(id) }
                else if let selection { center.stop(selection.conversation) }
            })
        } else if turn.state.offersRetry && turn.workID == nil {
            reply.content.addArrangedSubview(BotUI.button("再試一次") { [weak self] in self?.retry(turn) })
        }
        let row = BotUI.column([prompt.row, reply.row], spacing: Spacing.gutter)
        for bubble in row.arrangedSubviews { bubble.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
        return row
    }

    private func noticeRow(_ turn: BotMessage) -> NSView {
        let text = BotUI.label(turn.content, subdued: true, wraps: true)
        text.font = NSFont.systemFont(ofSize: 11)
        text.alignment = .center
        text.isSelectable = true
        let row = BotUI.column([text])
        row.alignment = .centerX
        text.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        if let id = cardID(for: turn) { updateCard(in: row, id: id, card: renderedCards[id]) }
        return row
    }

    private func cardID(for turn: BotMessage) -> BotWorkID? {
        guard turn.workNoticeKind == .needsAttention || turn.workNoticeKind == .approved else { return nil }
        return turn.workID
    }

    private func updateCard(in row: NSStackView, id: BotWorkID, card: WorkCard?) {
        row.arrangedSubviews.dropFirst().forEach { $0.removeFromSuperview() }
        guard let card else { return }
        let title = BotUI.label(card.title, wraps: true)
        let status = BotUI.label(card.status, subdued: true)
        let contents = BotUI.column([
            title, status, BotUI.button("看工作") { [weak self] in self?.onOpenWork?(id) },
        ], spacing: Spacing.tight)
        for label in [title, status] {
            label.widthAnchor.constraint(equalTo: contents.widthAnchor).isActive = true
        }
        let view = InspectorGroupView(content: contents)
        row.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.7).isActive = true
    }

    private func bubble(_ name: String, detail: String, body: String?, avatar: BotAvatarStyle?) ->
        (row: NSView, detail: NSTextField, content: NSStackView) {
        let author = BotUI.label(name)
        author.font = Typography.textEmphasized
        let metadata = BotUI.label(detail, subdued: true)
        let header = NSStackView(views: [author, metadata, NSView()])
        let content = BotUI.column([header], spacing: Spacing.tight)
        header.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        if let body {
            let text = BotUI.label(body, wraps: true)
            text.font = NSFont.systemFont(ofSize: ReadingType.bodySize)
            text.isSelectable = true
            text.allowsEditingTextAttributes = false
            content.addArrangedSubview(text)
            text.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        // 空白欄位保留作者與內文的對齊。
        let icon: NSView = avatar.map { BotAvatar($0, size: .message) } ?? NSView()
        if avatar == nil {
            icon.widthAnchor.constraint(equalToConstant: BotAvatar.Size.message.rawValue).isActive = true
        }
        let row = NSStackView(views: [icon, content])
        row.alignment = .top
        row.spacing = Spacing.gutter
        return (row, metadata, content)
    }

    private func retry(_ turn: BotMessage) {
        actionError = nil
        do {
            if let groupID { try work?.retry(turn.id, in: groupID) }
            else if let selection { try center.retry(turn.id, in: selection.conversation) }
        } catch { actionError = error.localizedDescription }
        preservingHistoryPosition { updateComposer() }
    }

    private func updateClock() {
        guard startedAt != nil else {
            timer?.invalidate()
            timer = nil
            return
        }
        tick()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        if let startedAt {
            workingLabel?.stringValue = "工作中 · \(BotUI.duration(Date().timeIntervalSince(startedAt)))"
        }
    }
}
