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
    private struct Draft {
        var text = ""
        var target: ReplyTarget?
    }

    private struct ReplyTarget {
        let id: BotID
        let prefix: String
        var range: NSRange { NSRange(location: 0, length: prefix.utf16.count) }
    }

    private var drafts: [BotSelection: Draft] = [:]
    private var replyTarget: ReplyTarget?
    private var members: [BotGroupMemberPresentation] = []
    private let draftUndo = UndoManager()
    private var followingReply = false
    private var renderedCards: [BotWorkID: WorkCard] = [:]
    private var rendered: [MessageRow] = []
    private(set) var markdownParseCount = 0
    var heightMeasurementCount: Int { messages.measurementCount }
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var latestReplyMember: BotID? {
        guard groupID != nil else { return nil }
        let ids = Set(members.map(\.id))
        return rendered.last {
            $0.message != nil && ids.contains($0.turn.botID)
                && $0.turn.state != .queued && $0.turn.state != .working
                && $0.turn.reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }?.turn.botID
    }
    private var timer: Timer?
    private var startedAt: Date?
    private weak var workingLabel: NSTextField?

    private let title = BotUI.label("")
    private let provider = BotChatColors.secondaryLabel("")
    private let messages = BotChatHistoryView()
    private(set) lazy var history = VerticalScrollView(content: messages)
    private lazy var empty = BotChatHistoryRow(BotUI.column([BotChatColors.secondaryLabel("傳訊息開始對話。")]))
    private let headerAvatar = NSView()
    private var headerIdentity: BotSidebarEntry.Avatar?
    let composer = IssueComposerTextView()
    private let recipient = BotChatColors.secondaryLabel("", wraps: true)
    private lazy var editButton = BotUI.button("編輯") { [weak self] in self?.onEdit?() }
    private let feedback = BotChatColors.secondaryLabel("", wraps: true)
    private(set) lazy var sendButton = BotUI.button("送出 ⌘↩") { [weak self] in self?.send() }
    private var actionError: String?
    private var positionBeforeResize: HistoryPosition?

    private struct WorkCard: Equatable {
        let title: String
        let status: String
    }

    private struct MessageRow {
        let turn: BotMessage
        let view: BotChatHistoryRow
        let message: BotChatTurn?
    }

    private struct HistoryPosition {
        let origin: NSPoint
        let followsBottom: Bool
        let anchor: BotChatHistoryRow?
        let anchorTop: CGFloat?
        let text: TextReadingPosition?
    }

    @MainActor
    private struct TextReadingPosition {
        let view: GitLabTextView
        let character: Int
        let offset: CGFloat

        init?(view: GitLabTextView, clip: NSClipView) {
            let y = view.convert(NSPoint(x: 0, y: clip.bounds.minY), from: clip).y - view.textContainerOrigin.y
            guard y >= 0, y < view.bounds.height, let layout = view.layoutManager, let container = view.textContainer,
                  layout.numberOfGlyphs > 0 else { return nil }
            let glyph = min(layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container), layout.numberOfGlyphs - 1)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            self.view = view
            character = layout.characterIndexForGlyph(at: glyph)
            offset = max(0, min(y - line.minY, line.height - 1))
        }

        func origin(in clip: NSClipView) -> CGFloat? {
            guard view.isDescendant(of: clip), let layout = view.layoutManager,
                  character < (view.textStorage?.length ?? 0) else { return nil }
            let glyph = layout.glyphIndexForCharacter(at: character)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let y = view.textContainerOrigin.y + line.minY + min(offset, max(0, line.height - 1))
            return clip.convert(NSPoint(x: 0, y: y), from: view).y
        }
    }

    init(center: BotCenter, work: BotWorkCoordinator? = nil) {
        self.center = center
        self.work = work
        super.init(frame: .zero)

        title.font = Typography.textEmphasized
        let header = NSStackView(views: [headerAvatar, title, provider, NSView(), editButton])
        header.distribution = .fill
        headerAvatar.widthAnchor.constraint(equalToConstant: 32).isActive = true
        headerAvatar.heightAnchor.constraint(equalTo: headerAvatar.widthAnchor).isActive = true
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 32 + 2 * Spacing.tight).isActive = true
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        editButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        header.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: Spacing.section,
                                        bottom: Spacing.tight, right: Spacing.gutter)
        header.alignment = .centerY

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
        let footerArea = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerArea.addSubview(footer)
        let fit = footer.widthAnchor.constraint(equalTo: footerArea.widthAnchor, constant: -Spacing.section * 2)
        fit.priority = .defaultHigh
        NSLayoutConstraint.activate([
            fit, footer.widthAnchor.constraint(lessThanOrEqualToConstant: BotChatHistoryView.maximumWidth),
            footer.centerXAnchor.constraint(equalTo: footerArea.centerXAnchor),
            footer.topAnchor.constraint(equalTo: footerArea.topAnchor, constant: Spacing.small),
            footer.bottomAnchor.constraint(equalTo: footerArea.bottomAnchor, constant: -Spacing.gutter),
            input.widthAnchor.constraint(equalTo: footer.widthAnchor),
        ])
        for note in [recipient, feedback] {
            note.widthAnchor.constraint(lessThanOrEqualTo: input.widthAnchor).isActive = true
        }

        let topRule = ChromeRuleView()
        let bottomRule = ChromeRuleView()
        let column = BotUI.column([header, topRule, history, bottomRule, footerArea], spacing: 0)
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
        messages.arrange(width: history.contentView.bounds.width)
        guard let position = positionBeforeResize else { return }
        positionBeforeResize = nil
        restoreHistoryPosition(position)
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    func show(_ bot: Bot) {
        show(.bot(bot.id), name: bot.name, detail: bot.agent.botDisplayName, avatar: .bot(bot.avatar))
    }

    func show(_ group: BotGroup) {
        let members = work.map { BotGroupMemberPresentation.members(of: group, in: $0) } ?? []
        show(.group(group.id), name: group.name, detail: members.map(\.name).joined(separator: "、"),
             avatar: .group(members))
    }

    private func show(_ next: BotSelection, name: String, detail: String, avatar: BotSidebarEntry.Avatar) {
        let switching = selection != next
        preservingHistoryPosition(forceBottom: switching) {
            if switching {
                saveDraft()
                selection = next
                replaceDraft(with: drafts[next] ?? Draft())
                actionError = nil
            }
            if case .group(let groupMembers) = avatar { members = groupMembers } else { members = [] }
            if headerIdentity != avatar {
                headerIdentity = avatar
                headerAvatar.subviews.forEach { $0.removeFromSuperview() }
                let icon = switch avatar {
                case .bot(let style): BotAvatar(style, size: .profile) as NSView
                case .group(let members): BotGroupAvatar(members)
                }
                headerAvatar.addSubview(icon)
            }
            if title.stringValue != name { title.stringValue = name }
            composer.placeholder = "傳訊息給\(name)"
            if provider.stringValue != detail {
                provider.stringValue = detail
                provider.toolTip = detail
            }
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

    func undoManager(for view: NSTextView) -> UndoManager? { view === composer ? draftUndo : nil }

    private func replaceDraft(with draft: Draft) {
        composer.breakUndoCoalescing()
        finishSynchronousTyping()
        composer.string = draft.text
        replyTarget = draft.target
        draftUndo.removeAllActions()
    }

    func reply(to id: BotID) {
        guard !composer.hasMarkedText(), let member = members.first(where: { $0.id == id }) else { return }
        let target = ReplyTarget(id: id, prefix: "@\(member.name) ")
        let current = composer.string as NSString
        let range = replyTarget?.range ?? NSRange(location: 0, length: 0)
        let text = current.replacingCharacters(in: range, with: target.prefix)
        applyReply(Draft(text: text, target: target), selection: NSRange(location: target.range.length, length: 0))
        focus()
    }

    private func applyReply(_ draft: Draft, selection: NSRange) {
        composer.breakUndoCoalescing()
        let previous = Draft(text: composer.string, target: replyTarget)
        let previousSelection = composer.selectedRange()
        let userAction = !draftUndo.isUndoing && !draftUndo.isRedoing
        if userAction {
            draftUndo.groupsByEvent = false
            draftUndo.beginUndoGrouping()
        }
        draftUndo.registerUndo(withTarget: self) { view in
            MainActor.assumeIsolated { view.applyReply(previous, selection: previousSelection) }
        }
        draftUndo.setActionName("回覆")
        if userAction {
            draftUndo.endUndoGrouping()
            draftUndo.groupsByEvent = true
            followingReply = true
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    self?.finishSynchronousTyping()
                    self?.followingReply = false
                }
            }
        }
        composer.textStorage?.setAttributedString(NSAttributedString(string: draft.text, attributes: [
            .font: NSFont.systemFont(ofSize: ReadingType.bodySize), .foregroundColor: NSColor.labelColor,
        ]))
        composer.setSelectedRange(selection)
        replyTarget = draft.target
        textDidChange(Notification(name: NSText.didChangeNotification))
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard textView === composer else { return true }
        if let target = replyTarget, range.location < target.range.length { replyTarget = nil }
        // 同一個事件內接續輸入時，AppKit 的自動分組可能還在等事件結束。
        if followingReply, draftUndo.groupingLevel == 0 {
            draftUndo.groupsByEvent = false
            draftUndo.beginUndoGrouping()
        }
        return true
    }

    private func finishSynchronousTyping() {
        guard !draftUndo.groupsByEvent else { return }
        draftUndo.endUndoGrouping()
        draftUndo.groupsByEvent = true
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = BotReplyText.webURL(link) { openURL(url) }
        return true
    }

    func focus() { window?.makeFirstResponder(composer) }

    func textDidChange(_ notification: Notification) {
        finishSynchronousTyping()
        if let target = replyTarget, !composer.string.hasPrefix(target.prefix) { replyTarget = nil }
        actionError = nil
        preservingHistoryPosition { updateComposer() }
    }

    func send() {
        guard let selection, sendButton.isEnabled, !composer.hasMarkedText() else { return }
        do {
            switch selection {
            case .bot(let id): try center.send(composer.string, to: id)
            case .group(let id): try work?.send(composer.string, in: id, preferred: replyTarget?.id)
            }
            replaceDraft(with: Draft())
            drafts[selection] = nil
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
        preservingHistoryPosition { updateComposer() }
    }

    private func saveDraft() {
        if let selection { drafts[selection] = composer.string.isEmpty ? nil : Draft(text: composer.string, target: replyTarget) }
    }

    private func updateComposer() {
        guard let selection else { return }
        let queued = center.status(in: selection.conversation).hasQueuedMessage
        let tooLong = composer.string.count > BotPrompt.messageLimit
        let first = groupID.flatMap { work?.recipient(of: composer.string, in: $0, preferred: replyTarget?.id) }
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
        var old = reset ? [:] : Dictionary(grouping: rendered.reversed(), by: \.turn.id)
        let bots = Dictionary(center.bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentMembers = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rendered = turns.map { turn in
            let previous = old[turn.id]?.popLast()
            if turn.workNoticeKind != nil {
                let row = previous?.view ?? BotChatHistoryRow(noticeRow(turn))
                if let id = cardID(for: turn), previous == nil || renderedCards[id] != cards[id] {
                    updateCard(in: row.stack, id: id, card: cards[id])
                    row.invalidateMeasurement()
                }
                return MessageRow(turn: turn, view: row, message: nil)
            }
            let bot = bots[turn.botID]
            let identity = BotChatTurn.Identity(name: turn.responder?.name ?? bot?.name ?? name,
                avatar: bot?.avatar ?? .legacyAvatar(for: turn.botID), member: currentMembers[turn.botID])
            let mention = identity.member.flatMap { turn.content.range(of: "@\($0.name)", options: .anchored) }
                .map { NSRange($0, in: turn.content) }
            let message = previous?.message ?? BotChatTurn(turn, identity: identity, mention: mention,
                onReply: groupID == nil ? nil : { [weak self] in self?.reply(to: $0) })
            message.updateIdentity(identity, mention: mention)
            if previous?.turn != turn {
                let count = message.parseCount
                message.update(turn, delegate: self, actions: actions(for: turn))
                markdownParseCount += message.parseCount - count
            }
            if turn.state == .working { workingLabel = message.status }
            return MessageRow(turn: turn, view: message.row, message: message)
        }
        renderedCards = cards
        messages.show(rendered.isEmpty ? [empty] : rendered.map(\.view))
    }

    private func historyPosition(anchoringText: Bool = false) -> HistoryPosition {
        let clip = history.contentView
        let height = history.documentView?.bounds.height ?? 0
        let followsBottom = height - clip.bounds.maxY < 2
        let anchor = followsBottom ? nil : messages.anchor(at: clip.bounds.minY)
        let text = anchoringText && (anchor?.bounds.height ?? 0) > clip.bounds.height
            ? rendered.first(where: { $0.view === anchor })?.message?.replyTextView : nil
        return HistoryPosition(origin: clip.bounds.origin, followsBottom: followsBottom, anchor: anchor,
                               anchorTop: anchor?.frame.minY, text: text.flatMap { TextReadingPosition(view: $0, clip: clip) })
    }

    private func rememberHistoryBeforeResize(to size: NSSize) {
        guard selection != nil, frame.size != size, positionBeforeResize == nil else { return }
        positionBeforeResize = historyPosition(anchoringText: frame.width != size.width)
        needsLayout = true
    }

    private func preservingHistoryPosition(forceBottom: Bool = false, _ update: () -> Void) {
        let previous = positionBeforeResize ?? historyPosition()
        update()
        // 訊息與輸入區的高度都會影響歷史區能捲到的底部。
        layoutSubtreeIfNeeded()
        messages.arrange(width: history.contentView.bounds.width)
        restoreHistoryPosition(previous, forceBottom: forceBottom)
    }

    private func restoreHistoryPosition(_ position: HistoryPosition, forceBottom: Bool = false) {
        history.layoutSubtreeIfNeeded()
        let clip = history.contentView
        let bottom = max(0, (history.documentView?.bounds.height ?? 0) - clip.bounds.height)
        var y = position.origin.y
        if let textY = position.text?.origin(in: clip) {
            y = textY
        } else if let anchor = position.anchor, anchor.superview === messages, let formerTop = position.anchorTop {
            y += anchor.frame.minY - formerTop
        }
        clip.scroll(to: NSPoint(x: position.origin.x, y: forceBottom || position.followsBottom ? bottom : min(y, bottom)))
        history.reflectScrolledClipView(clip)
    }

    private func actions(for turn: BotMessage) -> [NSButton] {
        if turn.state == .working {
            return [BotUI.button("停止") { [weak self] in
                guard let self else { return }
                if let id = turn.workID { work?.stop(id) }
                else if let selection { center.stop(selection.conversation) }
            }]
        }
        if turn.state.offersRetry && turn.workID == nil {
            return [BotUI.button("再試一次") { [weak self] in self?.retry(turn) }]
        }
        return []
    }

    private func noticeRow(_ turn: BotMessage) -> NSStackView {
        let text = BotChatColors.secondaryLabel(turn.content, wraps: true)
        text.font = NSFont.systemFont(ofSize: 11)
        text.alignment = .center
        text.isSelectable = true
        let row = BotUI.column([text])
        row.alignment = .centerX
        text.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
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
        let status = BotChatColors.secondaryLabel(card.status)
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
