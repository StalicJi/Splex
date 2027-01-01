import AppKit

@MainActor
final class BotChatView: NSView, NSTextViewDelegate {
    var onEdit: (() -> Void)?
    var onEscape: (() -> Void)?
    var onOpenWork: ((BotWorkID) -> Void)?
    var onWorkAction: ((BotWork.Action, BotWorkID) -> Void)?
    private let work: BotWorkCoordinator?
    private let center: BotCenter
    private var source: BotChatSource?
    private var discussionHistory: [BotSelection: (rows: [RenderedRow], position: HistoryPosition)] = [:]
    private(set) var selection: BotSelection?
    var botID: BotID? { if case .bot(let id) = selection { id } else { nil } }
    var groupID: BotGroupID? { if case .group(let id) = selection { id } else { nil } }
    var discussionID: BotDiscussionID? { if case .discussion(let id) = selection { id } else { nil } }
    private struct Draft {
        var text: String
        var target: ReplyTarget?
        var issues: AttachedIssues?

        static let empty = Draft(text: "", target: nil, issues: nil)
    }

    private struct AttachedIssues {
        let project: ProjectID
        var urls: [String]
    }

    private struct ReplyTarget {
        let id: BotID
        let prefix: String
        var range: NSRange { NSRange(location: 0, length: prefix.utf16.count) }
    }

    private var drafts: [BotSelection: Draft] = [:]
    private var replyTarget: ReplyTarget?
    private var attachedIssues: AttachedIssues?
    private var currentDraft: Draft {
        Draft(text: composer.string, target: replyTarget, issues: attachedIssues)
    }

    private var projectChanged: Bool {
        guard let attachedIssues, let source else { return false }
        return source.projectID != attachedIssues.project
    }
    private var members: [BotGroupMemberPresentation] = []
    private let draftUndo = UndoManager()

    private var usesCompositionSnapshot = false
    private var performingInput = false
    private var followingDraftAction = false
    private var rendered: [RenderedRow] = []
    private(set) var markdownParseCount = 0
    var heightMeasurementCount: Int { messages.measurementCount }
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var latestReplyMember: BotID? {
        guard groupID != nil || discussionID != nil else { return nil }
        let ids = Set(members.map(\.id))
        for row in rendered.reversed() {
            if case .turn(let turn, _) = row.content, ids.contains(turn.botID),
               turn.state != .queued, turn.state != .working,
               turn.reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                return turn.botID
            }
        }
        return nil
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
    private let discussionAllowance = BotChatColors.secondaryLabel("最多 \(BotDiscussionCoordinator.replyAllowance) 次回覆", wraps: true)
    private lazy var editButton = BotUI.button("編輯") { [weak self] in self?.onEdit?() }
    private let discussionStatus = BotChatColors.secondaryLabel("", wraps: true)
    private let feedback = BotChatColors.secondaryLabel("", wraps: true)
    private let issueReminder = BotChatColors.secondaryLabel("單據內容是別人寫的，送出前請先看過。", wraps: true)
    private var issueLayout: [NSLayoutConstraint] = []
    private var standardInputHeight: NSLayoutConstraint!
    private(set) lazy var sendButton = BotUI.button("送出 ⌘↩") { [weak self] in self?.send() }
    private var actionError: String?
    private var positionBeforeResize: HistoryPosition?
    private var footerWidth: NSLayoutConstraint!

    private struct RenderedRow {
        let id: BotChatTimeline.ID
        let content: BotChatTimeline.Content
        let view: BotChatHistoryItem
        var turn: BotChatTurn? = nil
        var actions: Set<BotWork.Action> = []
        var buttons: [BotChatSource.Button] = []
    }

    private struct HistoryPosition {
        let origin: NSPoint
        let followsBottom: Bool
        let bottomInset: CGFloat
        let clipHeight: CGFloat
        let anchor: BotChatHistoryItem?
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
        provider.setContentHuggingPriority(.defaultHigh, for: .horizontal)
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
        standardInputHeight = inputScroll.heightAnchor.constraint(equalToConstant: 56)
        standardInputHeight.isActive = true
        let expandedHeight = inputScroll.heightAnchor.constraint(equalToConstant: 200)
        expandedHeight.priority = .defaultLow
        issueLayout = [inputScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
                       history.heightAnchor.constraint(greaterThanOrEqualToConstant: 80), expandedHeight]
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        issueReminder.isHidden = true
        discussionStatus.setAccessibilityLabel("討論狀態")
        discussionStatus.isHidden = true
        discussionAllowance.isHidden = true
        let footer = BotUI.column([input, recipient, discussionAllowance, discussionStatus, issueReminder, feedback], spacing: Spacing.tight)
        let footerArea = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerArea.addSubview(footer)
        // 寬度在 layout() 算好，不跟容器綁在一起；否則 680pt 上限會反過來縮窄視窗、撐寬 Sidebar。
        let fit = footer.widthAnchor.constraint(equalToConstant: BotChatHistoryView.maximumWidth)
        fit.priority = .defaultHigh
        footerWidth = fit
        NSLayoutConstraint.activate([
            fit, footer.widthAnchor.constraint(lessThanOrEqualToConstant: BotChatHistoryView.maximumWidth),
            footer.centerXAnchor.constraint(equalTo: footerArea.centerXAnchor),
            footer.topAnchor.constraint(equalTo: footerArea.topAnchor, constant: Spacing.small),
            footer.bottomAnchor.constraint(equalTo: footerArea.bottomAnchor, constant: -Spacing.gutter),
            input.widthAnchor.constraint(equalTo: footer.widthAnchor),
        ])
        for note in [recipient, discussionAllowance, discussionStatus, issueReminder, feedback] {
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
        // 先更新再排版，同一輪就能排對。
        let width = min(BotChatHistoryView.maximumWidth, bounds.width - Spacing.section * 2)
        if width > 0, footerWidth.constant != width { footerWidth.constant = width }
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

    func show(_ group: BotGroup, members: [BotGroupMemberPresentation]) {
        show(.group(group.id), name: group.name, detail: members.map(\.name).joined(separator: "、"),
             avatar: .group(members))
    }

    func show(_ group: BotDiscussion, in discussion: BotDiscussionCoordinator) {
        let members = BotGroupMemberPresentation.members(of: group, in: discussion)
        show(.discussion(group.id), name: group.name, detail: "討論小組", avatar: .group(members),
             source: .discussion(group.id, discussion))
    }

    private func show(_ next: BotSelection, name: String, detail: String, avatar: BotSidebarEntry.Avatar,
                      source: BotChatSource? = nil) {
        let switching = selection != next
        let saved = switching ? discussionHistory.removeValue(forKey: next) : nil
        preservingHistoryPosition(forceBottom: switching && saved == nil, restoring: saved?.position) {
            self.source = source ?? .standard(next, center, work)
            if switching {
                saveDraft()
                saveDiscussionHistory()
                selection = next
                if let saved { rendered = saved.rows }
                replaceDraft(with: drafts[next] ?? .empty)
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
            editButton.isHidden = botID == nil
            startedAt = self.source?.startedAt
            render(self.source?.messages ?? [], name: name, reset: switching && saved == nil)
            updateClock()
            updateComposer()
        }
    }

    func close() {
        saveDraft()
        saveDiscussionHistory()
        selection = nil
        source = nil
        positionBeforeResize = nil
        startedAt = nil
        updateClock()
    }

    func forgetDraft(for selection: BotSelection) {
        drafts[selection] = nil
        discussionHistory[selection] = nil
    }

    private func saveDiscussionHistory() {
        if let selection, selection.isDiscussion {
            discussionHistory[selection] = (rendered, historyPosition(anchoringText: true))
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { view === composer ? draftUndo : nil }

    private func replaceDraft(with draft: Draft) {
        composer.breakUndoCoalescing()
        finishSynchronousTyping()
        usesCompositionSnapshot = false
        performingInput = true
        composer.string = draft.text
        performingInput = false
        replyTarget = draft.target
        attachedIssues = draft.issues
        composerDidChange()
        draftUndo.removeAllActions()
    }

    func reply(to id: BotID) {
        guard !composer.hasMarkedText(), let member = members.first(where: { $0.id == id }) else { return }
        let target = ReplyTarget(id: id, prefix: "@\(member.name) ")
        let current = composer.string as NSString
        let range = replyTarget?.range ?? NSRange(location: 0, length: 0)
        let text = current.replacingCharacters(in: range, with: target.prefix)
        applyDraft(Draft(text: text, target: target, issues: attachedIssues),
                   selection: NSRange(location: target.range.length, length: 0), action: "回覆")
        focus()
    }

    func attachIssue(_ handoff: IssueHandoff, project: ProjectID) {
        guard let selection, !selection.isDiscussion, !projectChanged, !composer.hasMarkedText() else { return }
        var draft = currentDraft
        var issues = draft.issues ?? AttachedIssues(project: project, urls: [])
        if issues.urls.contains(handoff.url) {
            let url = NSRegularExpression.escapedPattern(for: handoff.url)
            if draft.text.range(of: url + #"(?![\p{L}\p{N}\p{M}._~:/?#\[\]@!$&'()*+,;=%-])"#,
                                options: .regularExpression) != nil { return }
        } else {
            issues.urls.append(handoff.url)
        }
        if !draft.text.isEmpty { draft.text += "\n\n" }
        draft.text += handoff.prompt
        draft.issues = issues
        applyDraft(draft, selection: NSRange(location: draft.text.utf16.count, length: 0), action: "交給 Bot")
    }

    private func applyDraft(_ draft: Draft, selection: NSRange, action: String, separateGroup: Bool = true) {
        composer.breakUndoCoalescing()
        finishSynchronousTyping()
        registerEditUndo((currentDraft, composer.selectedRange()), action: action, separateGroup: separateGroup)
        preservingHistoryPosition {
            composer.textStorage?.setAttributedString(NSAttributedString(string: draft.text, attributes: [
                .font: NSFont.systemFont(ofSize: ReadingType.bodySize), .foregroundColor: NSColor.labelColor,
            ]))
            composer.setSelectedRange(selection)
            replyTarget = draft.target
            attachedIssues = draft.issues
            composerDidChange()
        }
    }

    private func registerEditUndo(_ previous: (draft: Draft, selection: NSRange), action: String, separateGroup: Bool = true) {
        let userAction = separateGroup && !draftUndo.isUndoing && !draftUndo.isRedoing
        if userAction {
            draftUndo.groupsByEvent = false
            draftUndo.beginUndoGrouping()
        }
        draftUndo.registerUndo(withTarget: self) { view in
            MainActor.assumeIsolated { view.applyDraft(previous.draft, selection: previous.selection, action: action) }
        }
        draftUndo.setActionName(action)
        if userAction {
            draftUndo.endUndoGrouping()
            draftUndo.groupsByEvent = true
            followingDraftAction = true
            RunLoop.afterCurrentEvent { [weak self] in
                self?.finishSynchronousTyping()
                self?.followingDraftAction = false
            }
        }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard textView === composer else { return true }
        if performingInput { return true }
        if attachedIssues != nil, !draftUndo.isUndoing, !draftUndo.isRedoing, let replacementString,
           range.location < (replyTarget?.range.length ?? 0) || (replacementString.isEmpty && range.length == composer.string.utf16.count) {
            var next = currentDraft
            next.text = (next.text as NSString).replacingCharacters(in: range, with: replacementString)
            let cursor = NSRange(location: range.location + replacementString.utf16.count, length: 0)
            applyDraft(next, selection: cursor, action: next.text.isEmpty ? "清空" : "編輯", separateGroup: false)
            return false
        }
        if let target = replyTarget, range.location < target.range.length { replyTarget = nil }
        // 同一個事件內接續輸入時，AppKit 的自動分組可能還在等事件結束。
        if followingDraftAction, draftUndo.groupingLevel == 0 {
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

    fileprivate var editingAttachedDraft: Bool { attachedIssues != nil && !performingInput }

    // 原生還原以文字範圍定位。若組字可能清掉單據或收件人，第一個組字事件就必須能還原整份草稿。
    fileprivate func editDraft(replacing range: NSRange?, _ edit: () -> Void) {
        guard editingAttachedDraft, !draftUndo.isUndoing, !draftUndo.isRedoing else { return edit() }
        if !usesCompositionSnapshot, !composer.hasMarkedText(), let range,
           range.length == composer.string.utf16.count || range.location < (replyTarget?.range.length ?? 0) {
            composer.breakUndoCoalescing()
            finishSynchronousTyping()
            registerEditUndo((currentDraft, composer.selectedRange()), action: "編輯")
            usesCompositionSnapshot = true
        }
        guard usesCompositionSnapshot else { return edit() }
        performingInput = true
        draftUndo.disableUndoRegistration()
        edit()
        draftUndo.enableUndoRegistration()
        performingInput = false
        preservingHistoryPosition { composerDidChange() }
    }

    func textDidChange(_ notification: Notification) {
        guard !performingInput else { return }
        preservingHistoryPosition { composerDidChange() }
    }

    private func composerDidChange() {
        finishSynchronousTyping()
        if !composer.hasMarkedText() {
            usesCompositionSnapshot = false
            if composer.string.isEmpty, !draftUndo.isUndoing, !draftUndo.isRedoing { attachedIssues = nil }
            if let target = replyTarget, !composer.string.hasPrefix(target.prefix) { replyTarget = nil }
        }
        actionError = nil
        updateComposer()
    }

    func send() {
        guard let selection, sendButton.isEnabled, !composer.hasMarkedText(), !projectChanged else { return }
        preservingHistoryPosition {
            do {
                guard let source else { return }
                try source.send(composer.string, preferred: replyTarget?.id, issues: attachedIssues?.urls)
                replaceDraft(with: .empty)
                drafts[selection] = nil
                actionError = nil
            } catch {
                actionError = discussionID != nil && source?.persistenceError != nil ? nil : error.localizedDescription
            }
            updateComposer()
        }
    }

    private func saveDraft() {
        if let selection { drafts[selection] = composer.string.isEmpty ? nil : currentDraft }
    }

    private func updateComposer() {
        guard selection != nil else { return }
        let hasIssue = attachedIssues != nil
        if hasIssue == standardInputHeight.isActive {
            if hasIssue {
                standardInputHeight.isActive = false
                NSLayoutConstraint.activate(issueLayout)
            } else {
                NSLayoutConstraint.deactivate(issueLayout)
                standardInputHeight.isActive = true
            }
        }
        issueReminder.isHidden = !hasIssue
        let wrongProject = projectChanged
        let preview = source?.sendPreview(composer.string, preferred: replyTarget?.id)
        let tooLong = composer.string.count > BotPrompt.messageLimit
        recipient.stringValue = preview?.name.map { "\($0)先回覆" } ?? ""
        recipient.isHidden = recipient.stringValue.isEmpty
        discussionAllowance.isHidden = discussionID == nil
        discussionStatus.stringValue = source?.discussionStatus ?? ""
        discussionStatus.isHidden = discussionStatus.stringValue.isEmpty
        sendButton.isEnabled = !wrongProject && preview?.reason == nil && !tooLong
            && !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let projectHint = wrongProject ? "這個 Bot 已經換了專案，請清空後重新交辦。" : nil
        let retryHint = discussionID == nil ? nil : source?.messages.last.flatMap { source?.buttons(for: $0).first?.reason }
        let hint = actionError ?? preview?.reason ?? (tooLong ? BotActionError.longMessage.localizedDescription : retryHint)
        feedback.stringValue = [projectHint, hint == source?.discussionStatus ? nil : hint,
                                source?.persistenceError].compactMap { $0 }.joined(separator: "\n")
        feedback.isHidden = feedback.stringValue.isEmpty
    }

    private func render(_ turns: [BotMessage], name: String, reset: Bool) {
        workingLabel = nil
        let jobs = source?.jobs ?? []
        let rows = BotChatTimeline.rows(messages: turns, works: jobs, members: members)
        let bots = Dictionary((source?.directParticipants ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var old = reset ? [:] : Dictionary(grouping: rendered.reversed(), by: \.id)
        rendered = rows.enumerated().map { index, row in
            let previous = old[row.id]?.popLast()
            let result: RenderedRow
            if case .turn(let turn, let member) = row.content {
                let bot = bots[turn.botID]
                let senderName = turn.sender.kind == .user ? nil : turn.sender.name
                let author = turn.responder?.name ?? member?.name ?? bot?.name ?? senderName ?? name
                let identity = BotChatTurn.Identity(name: author,
                    avatar: member?.avatar ?? bot?.avatar ?? .legacyAvatar(for: turn.botID), member: member)
                let mention = member.flatMap { turn.content.range(of: "@\($0.name)", options: .anchored) }
                    .map { NSRange($0, in: turn.content) }
                let message = previous?.turn ?? BotChatTurn(turn, identity: identity, mention: mention, showsHandoff: discussionID != nil,
                    onReply: botID != nil ? nil : { [weak self] in self?.reply(to: $0) })
                message.updateIdentity(identity, mention: mention)
                let oldTurn: BotMessage? = if case .turn(let message, _) = previous?.content { message } else { nil }
                let buttons = source?.buttons(for: turn) ?? []
                if oldTurn != turn || previous?.buttons != buttons {
                    let count = message.parseCount
                    message.update(turn, delegate: self, actions: buttons.map { actionButton($0, for: turn) })
                    markdownParseCount += message.parseCount - count
                }
                if turn.state == .working {
                    if discussionID != nil, self.startedAt == nil || buttons.first?.reason != nil {
                        message.showTurnStatus(source?.discussionStatus ?? turn.state.botStatusText, running: startedAt != nil)
                    } else { workingLabel = message.status }
                }
                result = RenderedRow(id: row.id, content: row.content, view: message.row, turn: message, buttons: buttons)
            } else {
                result = workRow(row, previous: previous)
            }
            result.view.thread = row.thread
            if case .notice = row.content {
                let nextIsTurn = if index + 1 < rows.count, case .turn = rows[index + 1].content { true } else { false }
                result.view.threadSpacing = nextIsTurn ? 18 : Spacing.small
            }
            return result
        }
        messages.show(rendered.isEmpty ? [empty] : rendered.map(\.view))
    }

    private func workRow(_ row: BotChatTimeline.Row, previous: RenderedRow?) -> RenderedRow {
        let actions: Set<BotWork.Action>
        if case .decision(let job, _) = row.content {
            actions = (source?.workActions(job.id) ?? []).intersection([.openReview, .resume])
        } else {
            actions = []
        }
        if let previous, previous.content == row.content, previous.actions == actions { return previous }
        let view: BotChatHistoryItem
        switch row.content {
        case .turn:
            preconditionFailure("Bot 回合由 render 建立")
        case .heading(let heading):
            let cell = previous?.view as? BotChatWorkRows.Heading ?? BotChatWorkRows.Heading { [weak self, id = row.thread] in
                if let id { self?.onOpenWork?(id) }
            }
            cell.update(heading)
            view = cell
        case .notice(let text, let original):
            let isMessage = if case .message = row.id { true } else { false }
            view = BotChatWorkRows.notice(text, original: original, isMessage: isMessage)
        case .decision(let job, let reason):
            let cell = previous?.view as? BotChatWorkRows.Decision ?? BotChatWorkRows.Decision { [weak self, id = job.id] in
                self?.onOpenWork?(id)
            } perform: { [weak self, id = job.id] in
                self?.onWorkAction?($0, id)
            }
            cell.update(job, reason: reason, actions: actions)
            view = cell
        }
        return RenderedRow(id: row.id, content: row.content, view: view, actions: actions)
    }

    private var historyBottomEdge: CGFloat {
        if attachedIssues != nil, let last = rendered.last?.view { return last.frame.maxY }
        return history.documentView?.bounds.height ?? 0
    }

    private func historyPosition(anchoringText: Bool = false) -> HistoryPosition {
        let clip = history.contentView
        let followsBottom = historyBottomEdge - clip.bounds.maxY < 2
        let anchor = followsBottom ? nil : messages.anchor(at: clip.bounds.minY)
        let text = anchoringText && (anchor?.bounds.height ?? 0) > clip.bounds.height
            ? rendered.first(where: { $0.view === anchor })?.turn?.replyTextView : nil
        return HistoryPosition(origin: clip.bounds.origin, followsBottom: followsBottom,
                               bottomInset: max(0, min(clip.bounds.maxY, messages.bounds.height) - historyBottomEdge),
                               clipHeight: clip.bounds.height, anchor: anchor,
                               anchorTop: anchor?.frame.minY, text: text.flatMap { TextReadingPosition(view: $0, clip: clip) })
    }

    private func rememberHistoryBeforeResize(to size: NSSize) {
        guard selection != nil, frame.size != size, positionBeforeResize == nil else { return }
        positionBeforeResize = historyPosition(anchoringText: frame.width != size.width)
        needsLayout = true
    }

    private func preservingHistoryPosition(forceBottom: Bool = false, restoring: HistoryPosition? = nil, _ update: () -> Void) {
        let previous = restoring ?? positionBeforeResize ?? historyPosition()
        update()
        // 訊息與輸入區的高度都會影響歷史區能捲到的底部。
        layoutSubtreeIfNeeded()
        messages.arrange(width: history.contentView.bounds.width)
        restoreHistoryPosition(previous, forceBottom: forceBottom)
    }

    private func restoreHistoryPosition(_ position: HistoryPosition, forceBottom: Bool = false) {
        history.layoutSubtreeIfNeeded()
        let clip = history.contentView
        let inset = !forceBottom && position.clipHeight == clip.bounds.height ? position.bottomInset : 0
        let bottom = max(0, min(messages.bounds.height, historyBottomEdge + inset) - clip.bounds.height)
        var y = position.origin.y
        if let textY = position.text?.origin(in: clip) {
            y = textY
        } else if let anchor = position.anchor, anchor.superview === messages, let formerTop = position.anchorTop {
            y += anchor.frame.minY - formerTop
        }
        clip.scroll(to: NSPoint(x: position.origin.x, y: forceBottom || position.followsBottom ? bottom : max(0, min(y, bottom))))
        history.reflectScrolledClipView(clip)
    }

    private func actionButton(_ item: BotChatSource.Button, for turn: BotMessage) -> NSButton {
        let button = BotUI.button(item.action.title) { [weak self] in
            guard let self else { return }
            actionError = nil
            do { try source?.perform(item.action, on: turn) }
            catch { actionError = discussionID != nil && source?.persistenceError != nil ? nil : error.localizedDescription }
            preservingHistoryPosition { updateComposer() }
        }
        button.isEnabled = item.reason == nil
        button.toolTip = item.reason
        button.setAccessibilityHelp(item.reason)
        return button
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

extension IssueComposerTextView {
    private func editingBotDraft(replacing range: NSRange? = nil, _ edit: () -> Void) {
        if let chat = delegate as? BotChatView { chat.editDraft(replacing: range, edit) } else { edit() }
    }

    override var string: String {
        get { super.string }
        set {
            guard (delegate as? BotChatView)?.editingAttachedDraft == true else { super.string = newValue; return }
            insertText(newValue, replacementRange: NSRange(location: 0, length: super.string.utf16.count))
        }
    }

    override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let affected = replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange
        editingBotDraft(replacing: affected) { super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange) }
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        editingBotDraft { super.insertText(text, replacementRange: replacementRange) }
    }

    override func deleteBackward(_ sender: Any?) {
        editingBotDraft { super.deleteBackward(sender) }
    }

    override func unmarkText() {
        editingBotDraft { super.unmarkText() }
    }
}
