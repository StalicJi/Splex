import AppKit

@MainActor
final class BotChatView: NSView, NSTextViewDelegate {
    var onEdit: (() -> Void)?
    var onClose: (() -> Void)?
    private let center: BotCenter
    private(set) var botID: BotID?
    private var drafts: [BotID: String] = [:]
    private var rendered: [BotMessage] = []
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
    private let feedback = BotUI.label("", subdued: true, wraps: true)
    private(set) lazy var sendButton = BotUI.button("送出 ⌘↩") { [weak self] in self?.send() }
    private var actionError: String?
    private var positionBeforeResize: HistoryPosition?

    private struct HistoryPosition {
        let origin: NSPoint
        let followsBottom: Bool
    }

    init(center: BotCenter) {
        self.center = center
        super.init(frame: .zero)

        title.font = Typography.textEmphasized
        let edit = BotUI.button("編輯") { [weak self] in self?.onEdit?() }
        let header = NSStackView(views: [title, provider, NSView(), edit])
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
        composer.drawsBackground = false
        composer.textColor = .labelColor
        composer.isAutomaticLinkDetectionEnabled = false
        composer.isAutomaticQuoteSubstitutionEnabled = false
        composer.font = NSFont.systemFont(ofSize: ReadingType.bodySize)
        composer.textContainerInset = NSSize(width: Spacing.tight, height: Spacing.tight)
        composer.setAccessibilityLabel("訊息")
        composer.delegate = self
        composer.onCommandReturn = { [weak self] in self?.send() }
        composer.onCancel = { [weak self] in self?.onClose?() }

        let input = NSStackView(views: [inputScroll, sendButton])
        input.alignment = .centerY
        inputScroll.heightAnchor.constraint(equalToConstant: 56).isActive = true
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let footer = BotUI.column([input, feedback], spacing: Spacing.tight)
        footer.edgeInsets = NSEdgeInsets(top: Spacing.small, left: Spacing.gutter,
                                         bottom: Spacing.gutter, right: Spacing.gutter)
        input.widthAnchor.constraint(equalTo: footer.widthAnchor, constant: -Spacing.gutter * 2).isActive = true
        feedback.widthAnchor.constraint(lessThanOrEqualTo: input.widthAnchor).isActive = true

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

    override func cancelOperation(_ sender: Any?) { onClose?() }

    func show(_ bot: Bot) {
        let switching = botID != bot.id
        preservingHistoryPosition(forceBottom: switching) {
            if switching {
                saveDraft()
                botID = bot.id
                composer.string = drafts[bot.id] ?? ""
                actionError = nil
            }
            title.stringValue = bot.name
            composer.placeholder = "傳訊息給\(bot.name)"
            provider.stringValue = bot.agent.botDisplayName
            startedAt = center.status(in: bot.directConversationID).startedAt
            render(center.messages(in: bot.directConversationID), name: bot.name, reset: switching)
            updateClock()
            updateComposer()
        }
    }

    func close() {
        saveDraft()
        botID = nil
        positionBeforeResize = nil
        startedAt = nil
        updateClock()
    }

    func forgetDraft(for id: BotID) { drafts[id] = nil }

    func focus() { window?.makeFirstResponder(composer) }

    func textDidChange(_ notification: Notification) {
        actionError = nil
        preservingHistoryPosition { updateComposer() }
    }

    func send() {
        guard let botID, sendButton.isEnabled, !composer.hasMarkedText() else { return }
        do {
            try center.send(composer.string, to: botID)
            composer.string = ""
            drafts[botID] = nil
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
        preservingHistoryPosition { updateComposer() }
    }

    private func saveDraft() {
        if let botID { drafts[botID] = composer.string.isEmpty ? nil : composer.string }
    }

    private func updateComposer() {
        guard let botID else { return }
        let queued = center.bots.first { $0.id == botID }
            .map { center.status(in: $0.directConversationID).hasQueuedMessage } ?? false
        let tooLong = composer.string.count > BotPrompt.messageLimit
        sendButton.isEnabled = !queued && !tooLong && !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        feedback.stringValue = actionError ?? (queued ? BotActionError.queueFull.localizedDescription
                                                : tooLong ? BotActionError.longMessage.localizedDescription
                                                : center.persistenceError ?? "")
        feedback.isHidden = feedback.stringValue.isEmpty
    }

    private func render(_ turns: [BotMessage], name: String, reset: Bool) {
        guard reset || rendered != turns || renderedName != name else { return }
        let shared = reset || renderedName != name ? 0 : zip(rendered, turns).prefix { $0.0 == $0.1 }.count
        // 保留未變動的列及其文字選取。往上閱讀時維持捲動位置。
        messages.arrangedSubviews.dropFirst(shared + 1).forEach { $0.removeFromSuperview() }
        rendered = turns
        renderedName = name
        empty.isHidden = !turns.isEmpty

        for turn in turns.dropFirst(shared) {
            let row = makeRow(turn, botName: name)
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
        guard botID != nil, frame.size != size, positionBeforeResize == nil else { return }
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

    private func makeRow(_ turn: BotMessage, botName: String) -> NSView {
        let author = turn.sender.kind == .user ? "你" : turn.sender.name
        let prompt = bubble(author, detail: turn.time.formatted(date: .omitted, time: .shortened), body: turn.content)
        let detail = turn.state == .completed
            ? turn.duration.map { "工作了 \(BotUI.duration($0))" } ?? turn.state.botStatusText
            : turn.state.botStatusText
        let responder = turn.responder?.name ?? botName
        let reply = bubble(responder, detail: detail, body: turn.reply)
        if turn.state == .working { workingLabel = reply.detail }
        if turn.addedToMemory { reply.content.addArrangedSubview(BotUI.label("已加到記憶", subdued: true)) }
        if let note = turn.note {
            let label = BotUI.label(note, subdued: true, wraps: true)
            reply.content.addArrangedSubview(label)
            label.widthAnchor.constraint(lessThanOrEqualTo: reply.content.widthAnchor).isActive = true
        }
        if turn.state == .working {
            reply.content.addArrangedSubview(BotUI.button("停止") { [weak self] in
                self?.center.stop(BotConversationID(turn.botID.rawValue))
            })
        } else if turn.state.offersRetry {
            reply.content.addArrangedSubview(BotUI.button("再試一次") { [weak self] in self?.retry(turn) })
        }
        let row = BotUI.column([prompt.row, reply.row], spacing: Spacing.gutter)
        for bubble in row.arrangedSubviews { bubble.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
        return row
    }

    private func bubble(_ name: String, detail: String, body: String?) ->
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
        let row = NSStackView(views: [BotAvatar(name), content])
        row.alignment = .top
        row.spacing = Spacing.gutter
        return (row, metadata, content)
    }

    private func retry(_ turn: BotMessage) {
        actionError = nil
        do { try center.retry(turn.id, in: BotConversationID(turn.botID.rawValue)) }
        catch { actionError = error.localizedDescription }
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
