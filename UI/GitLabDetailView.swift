import AppKit

/// 文字動作按鈕（留言的「重試」「在瀏覽器看全部留言」「回覆」）：無外框、預設 `TechAccent.text` 文字；
/// 「還有 N 則較早的回覆」這類次要的連結用灰字。
@MainActor
final class GitLabTextButton: NSButton {
    override var isEnabled: Bool {
        didSet { applyTitleColor() }
    }

    private let label: String
    private let color: NSColor

    init(title: String, action: Selector?, target: AnyObject? = nil, color: NSColor = TechAccent.text) {
        label = title
        self.color = color
        super.init(frame: .zero)
        self.title = title
        self.action = action
        self.target = target
        isBordered = false
        alignment = .left
        setButtonType(.momentaryChange)
        applyTitleColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabTextButton 不支援從 Interface Builder 建立")
    }

    private func applyTitleColor() {
        attributedTitle = NSAttributedString(string: label, attributes: [
            .font: Typography.text,
            .foregroundColor: isEnabled ? color : NSColor.tertiaryLabelColor,
        ])
    }
}

/// 輸入框要顯示的東西（草稿、送出狀態、展開哪個討論串），由 `GitLabViewController` 依目前的單算好交來。
struct IssueReplyContext: Equatable {
    var expandedThreadID: String?
    var drafts: [IssueReplyTarget: String]
    var states: [IssueReplyTarget: IssuePostState]
    var canPost: Bool

    static let empty = IssueReplyContext(expandedThreadID: nil, drafts: [:], states: [:], canPost: false)
}

/// 詳細內容：由上到下是標題、單號與摘要、小標、動作、描述和最近留言，整個在右欄內捲動。
/// 內容置中且受 `GitLabLayout.detailContentMaximumWidth` 限制；標題與內文用閱讀字級（`ReadingType`）。
/// 換選取時重建上半部並捲回頂端；只有留言狀態或相對時間變動時，只重建留言段，不動捲動位置。
/// 新增留言框與回覆框各只有一個、一直留著，重建留言時把同一個物件放回對的位置，打字中才不會被換掉；
/// 只有換來源時重建（輸入框建立時就決定來源）。
@MainActor
final class GitLabDetailView: NSView, NSTextViewDelegate {
    enum CopyKind { case prompt, link }

    static let defaultCopiedFeedbackDuration: TimeInterval = 1.5
    private static let copiedTitle = "已拷貝"
    private static let promptTitle = "拷貝成 prompt"
    private static let openTitle = "在瀏覽器開啟"
    private static let linkTitle = "拷貝連結"

    let scrollView = NSScrollView()
    var onRetryNotes: (() -> Void)?
    var onPost: ((IssueReplyTarget, String) -> Void)?
    var onExpandThread: ((String?) -> Void)?
    var onDraftChange: ((IssueReplyTarget, String) -> Void)?
    var onComposerCancel: ((IssueReplyTarget) -> Void)?
    var onAdoptSuggestion: (() -> Void)?
    var copiedFeedbackDuration = GitLabDetailView.defaultCopiedFeedbackDuration
    /// 回覆框在組字中時延後的留言段重建；字確定後控制器再畫一次補上。
    private(set) var hasDeferredNotesRebuild = false

    private let openURL: (URL) -> Void
    private let documentView = GitLabFlippedView()
    private let contentStack = NSStackView()
    private let itemStack = NSStackView()
    private let notesStack = NSStackView()
    private let suggestionStack = NSStackView()
    private let suggestionTitle = NSTextField(labelWithString: "")
    private let suggestionBody = NSTextField(wrappingLabelWithString: "")
    private let suggestionReview = NSTextField(wrappingLabelWithString: "")
    private let suggestionButton = NSButton(title: "套用 AI 草稿", target: nil, action: nil)
    private let suggestionActions = NSStackView()
    private let taskButton = NSButton(title: "開任務…", target: nil, action: #selector(GitLabActions.openIssueTask(_:)))
    private let botButton = IssueBotButton(title: "交給 Bot", target: nil, action: #selector(GitLabActions.showIssueBotMenu(_:)))
    private let promptButton = NSButton(title: GitLabDetailView.promptTitle, target: nil,
                                        action: #selector(GitLabActions.copyGitLabPrompt(_:)))
    private let openButton = NSButton(title: GitLabDetailView.openTitle, target: nil,
                                      action: #selector(GitLabActions.openGitLabItemInBrowser(_:)))
    private let linkButton = NSButton(title: GitLabDetailView.linkTitle, target: nil,
                                      action: #selector(GitLabActions.copyGitLabLink(_:)))
    private lazy var actionRow = GitLabFlowView(views: [taskButton, botButton, promptButton, openButton, linkButton], spacing: Spacing.small)
    let handoffs = IssueHandoffListView()
    private var revertWorkItems: [CopyKind: DispatchWorkItem] = [:]

    private var shownItem: GitLabItem?
    private var shownMe: GitLabUser?
    private var shownBaseURL: URL?
    private var shownByline: String?
    private var shownNotes: NotesRenderKey?

    private var newCommentComposer: IssueComposerView?
    private var replyComposer: IssueComposerView?
    private var composerSource: IssueSource?
    private var threadCards: [IssueThreadCard] = []
    private var replies = IssueReplyContext.empty
    /// 留言段目前是不是讀好的討論串；讀取中或失敗時還不知道展開中的討論串在不在。
    private var notesAreLoaded = false

    /// 留言的內容加上卡片上顯示的相對時間；時間字串真的變了（「剛剛」→「1 分鐘前」）才要重建，不是每跨一分鐘就重建。
    private struct NotesRenderKey: Equatable {
        let state: GitLabBoard.NotesState
        let times: [String]

        init(state: GitLabBoard.NotesState, now: Date) {
            self.state = state
            guard case .loaded(let notes) = state else {
                times = []
                return
            }
            times = notes.threads.flatMap(\.notes).map { GitLabDisplayText.timeAgo($0.createdAt, now: now) }
        }
    }

    init(openURL: @escaping (URL) -> Void) {
        self.openURL = openURL
        super.init(frame: .zero)
        configureScrollView()
        configureStacks()
        configureButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabDetailView 不支援從 Interface Builder 建立")
    }

    private func configureScrollView() {
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        // 固定顯示的捲軸若會自動收起，欄位窄時會和文字折行互相觸發，排版停不下來而當掉。
        scrollView.autohidesScrollers = false
        scrollView.documentView = documentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        documentView.translatesAutoresizingMaskIntoConstraints = false
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            documentView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: clip.topAnchor),
        ])
    }

    private func configureStacks() {
        for stack in [contentStack, itemStack, notesStack] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.translatesAutoresizingMaskIntoConstraints = false
        }
        contentStack.spacing = Spacing.section
        itemStack.spacing = Spacing.small
        notesStack.spacing = Spacing.small
        documentView.addSubview(contentStack)
        // 右欄窄時只留基本邊距，寬時讓閱讀欄兩側留白相同。
        let fillWidth = contentStack.widthAnchor.constraint(
            equalTo: documentView.widthAnchor, constant: -2 * Spacing.gutter)
        fillWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: documentView.centerXAnchor),
            contentStack.widthAnchor.constraint(lessThanOrEqualTo: documentView.widthAnchor, constant: -2 * Spacing.gutter),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: GitLabLayout.detailContentMaximumWidth),
            fillWidth,
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: Spacing.gutter),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -Spacing.section),
        ])
    }

    private func configureButtons() {
        for button in [taskButton, botButton, promptButton, openButton, linkButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = Typography.text
            button.target = nil
        }
        taskButton.font = Typography.textEmphasized
        botButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        botButton.imagePosition = .imageTrailing
        botButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
        botButton.cell?.setAccessibilityLabel("交給 Bot")
        botButton.setAccessibilityLabel("交給 Bot")
        botButton.setAccessibilityHelp("開啟交給 Bot 的選單")
        promptButton.isBordered = false
        openButton.isBordered = false
        linkButton.isBordered = false
        handoffs.orientation = .vertical
        handoffs.alignment = .leading
        handoffs.spacing = Spacing.tight
        handoffs.isHidden = true
        suggestionStack.orientation = .vertical
        suggestionStack.alignment = .leading
        suggestionStack.spacing = Spacing.small
        suggestionTitle.font = Typography.textEmphasized
        suggestionBody.font = .systemFont(ofSize: ReadingType.bodySize)
        suggestionBody.isSelectable = true
        suggestionReview.font = Typography.text
        suggestionReview.textColor = .secondaryLabelColor
        suggestionReview.isSelectable = true
        suggestionButton.controlSize = .small
        suggestionButton.target = self
        suggestionButton.action = #selector(adoptSuggestion(_:))
        let suggestionSpacer = NSView()
        suggestionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        suggestionActions.setViews([suggestionButton, suggestionSpacer], in: .leading)
        setViews([suggestionTitle, suggestionBody, suggestionReview, suggestionActions], in: suggestionStack)
        suggestionStack.isHidden = true
        setViews([itemStack, suggestionStack, notesStack], in: contentStack)
    }

    // MARK: - 顯示

    func show(item: GitLabItem?, me: GitLabUser?, notes: GitLabBoard.NotesState?, baseURL: URL?, now: Date) {
        documentView.isHidden = item == nil
        guard let item else {
            shownItem = nil
            return
        }
        prepareComposers(for: item.source)
        let byline = GitLabDisplayText.byline(for: item, me: me, now: now)
        let isNewSelection = item.id != shownItem?.id || item.source != shownItem?.source
        // 留言的 Markdown 與「你」依單、使用者與網址而定；byline 的相對時間只影響上半部。
        let notesInputsChanged = isNewSelection || item != shownItem || me != shownMe || baseURL != shownBaseURL
        let itemChanged = notesInputsChanged || byline != shownByline
        if isNewSelection { resetCopyFeedback() }
        if itemChanged {
            rebuildItem(item, byline: byline, baseURL: baseURL)
            shownItem = item
            shownMe = me
            shownBaseURL = baseURL
            shownByline = byline
        }

        let notesKey = NotesRenderKey(state: notes ?? .loading, now: now)
        if notesInputsChanged || notesKey != shownNotes || hasDeferredNotesRebuild {
            // 重建會把回覆框搬到新卡片，焦點會掉到視窗、注音組字跟著中斷；同一張單就等字確定再重建。
            if !isNewSelection, replyComposer?.textView.hasMarkedText() == true {
                hasDeferredNotesRebuild = true
            } else {
                rebuildNotes(notesKey.state, item: item, me: me, baseURL: baseURL, now: now)
                shownNotes = notesKey
            }
        }
        if isNewSelection { scrollToTop() }
    }

    private func scrollToTop() {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// 範圍判斷中畫面上的單不一定是動作會作用的單。
    func setActionsEnabled(_ isEnabled: Bool, canOpenTask: Bool) {
        for button in [promptButton, openButton, linkButton] { button.isEnabled = isEnabled }
        for button in [taskButton, botButton] {
            button.isEnabled = isEnabled && canOpenTask
            button.toolTip = isEnabled && !canOpenTask ? "這張單沒有可用的網址" : nil
        }
    }

    func showHandoffs(_ records: [IssueHandoffRecord]) {
        handoffs.show(records)
        if itemStack.arrangedSubviews.contains(actionRow) {
            itemStack.setCustomSpacing(records.isEmpty ? Spacing.section : Spacing.small, after: actionRow)
        }
    }

    func showCopied(_ kind: CopyKind) {
        let button = self.button(for: kind)
        button.title = Self.copiedTitle
        actionRow.needsLayout = true
        revertWorkItems[kind]?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.revert(kind) }
        revertWorkItems[kind] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + copiedFeedbackDuration, execute: workItem)
    }

    private func revert(_ kind: CopyKind) {
        revertWorkItems[kind] = nil
        button(for: kind).title = originalTitle(of: kind)
        actionRow.needsLayout = true
    }

    private func resetCopyFeedback() {
        for kind in [CopyKind.prompt, .link] {
            revertWorkItems[kind]?.cancel()
            revert(kind)
        }
    }

    private func button(for kind: CopyKind) -> NSButton {
        kind == .prompt ? promptButton : linkButton
    }

    private func originalTitle(of kind: CopyKind) -> String {
        kind == .prompt ? Self.promptTitle : Self.linkTitle
    }

    // MARK: - 上半部：單的內容

    private func rebuildItem(_ item: GitLabItem, byline: String, baseURL: URL?) {
        let title = NSTextField(wrappingLabelWithString: item.title)
        title.font = ReadingType.title
        title.isSelectable = true
        var views: [NSView] = [title]

        let reference = Typography.dataLabel(item.ref)
        reference.setContentHuggingPriority(.required, for: .horizontal)
        let kind = NSTextField(labelWithString: " · \(item.kind.title)")
        kind.font = Typography.text
        kind.textColor = .secondaryLabelColor
        let bylineLabel = NSTextField(wrappingLabelWithString: byline)
        bylineLabel.font = Typography.text
        bylineLabel.textColor = .secondaryLabelColor
        bylineLabel.isSelectable = true
        bylineLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var headingViews: [NSView] = [reference, kind]
        if item.isClosed { headingViews.append(GitLabClosedBadge()) }
        let heading = NSStackView(views: headingViews + [bylineLabel])
        heading.alignment = .firstBaseline
        heading.spacing = 0
        for view in headingViews.dropFirst() {
            heading.setCustomSpacing(Spacing.small, after: view)
        }
        views.append(heading)

        let tags = Self.makeTags(for: item)
        if !tags.isEmpty { views.append(GitLabFlowView(tags: tags)) }

        // 動作按鈕緊接在單的資訊之後，打開就看得到，不必捲過描述與留言。
        views += [actionRow, handoffs]
        let separator = Self.makeSeparator()
        views.append(separator)
        views.append(Typography.subsectionTitle("描述"))
        views.append(descriptionView(for: item, baseURL: baseURL))
        setViews(views, in: itemStack)
        // 分隔線上下的距離和留言段一致：上方 16pt、下方 8pt。
        itemStack.setCustomSpacing(Spacing.section, after: handoffs)
        itemStack.setCustomSpacing(handoffs.isHidden ? Spacing.section : Spacing.small, after: actionRow)
    }

    private func descriptionView(for item: GitLabItem, baseURL: URL?) -> NSView {
        guard let description = item.description,
              !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let empty = NSTextField(labelWithString: "沒有描述。")
            empty.font = Typography.text
            empty.textColor = .secondaryLabelColor
            return empty
        }
        return makeMarkdownView(description, item: item, baseURL: baseURL)
    }

    private static func makeTags(for item: GitLabItem) -> [GitLabTagView] {
        var tags: [GitLabTagView] = item.labels.map { GitLabTagView(text: NSAttributedString(
            string: $0, attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor])) }
        if let milestone = item.milestone, !milestone.isEmpty {
            // 寫出「里程碑」，不然和標籤長得一樣分不出來（期限也是這樣寫「期限 11/20」）。
            tags.append(GitLabTagView(text: NSAttributedString(
                string: "里程碑 \(milestone)", attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor])))
        }
        if let due = item.dueDate.flatMap(GitLabDisplayText.dueDate) {
            tags.append(GitLabTagView(text: dueText(due)))
        }
        return tags
    }

    /// 「期限 11/20」：說明文字用 Text，日期是資料用 Data。
    private static func dueText(_ due: String) -> NSAttributedString {
        let prefix = "期限 "
        let result = NSMutableAttributedString(
            string: prefix, attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor])
        result.append(NSAttributedString(
            string: String(due.dropFirst(prefix.count)),
            attributes: [.font: Typography.data, .foregroundColor: NSColor.labelColor]))
        return result
    }

    // MARK: - 下半部：留言

    private func rebuildNotes(
        _ state: GitLabBoard.NotesState, item: GitLabItem, me: GitLabUser?, baseURL: URL?, now: Date
    ) {
        var views: [NSView] = [Self.makeSeparator()]
        var shownCount: Int?
        var footerViews: [NSView] = []
        var bodyViews: [NSView] = []
        let replyHadFocus = replyComposer.map(isFocused) ?? false
        hasDeferredNotesRebuild = false
        threadCards = []
        notesAreLoaded = false

        switch state {
        case .loading:
            bodyViews = [Self.secondaryLabel("讀取留言中…")]
        case .failed(let error):
            let message = NSTextField(wrappingLabelWithString: error.presentation(for: item.source).message)
            message.font = Typography.text
            message.textColor = .secondaryLabelColor
            message.isSelectable = true
            let retry = GitLabTextButton(title: "重試", action: #selector(retryNotes(_:)), target: self)
            bodyViews = [message, retry]
        case .loaded(let notes):
            notesAreLoaded = true
            if notes.threads.isEmpty {
                bodyViews = [Self.secondaryLabel(notes.hasMore ? "最近 100 筆動態裡沒有留言。" : "還沒有留言。")]
            } else {
                shownCount = notes.threads.count
                threadCards = makeThreadCards(notes.threads, item: item, me: me, baseURL: baseURL, now: now)
                bodyViews = threadCards.map(\.view)
            }
            if notes.hasMore {
                footerViews = [GitLabTextButton(title: "在瀏覽器看全部留言", action: #selector(openAllNotes(_:)), target: self)]
            }
        }

        views.append(notesHeader(count: shownCount))
        views += bodyViews + footerViews
        setNotesViews(views) { placeReplyComposer(hadFocus: replyHadFocus) }
    }

    private func notesHeader(count: Int?) -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        var views: [NSView] = [Typography.subsectionTitle("最近留言"), spacer]
        if let count { views.append(Typography.dataLabel(String(count))) }
        let header = NSStackView(views: views)
        header.spacing = Spacing.small
        return header
    }

    /// 一個討論串一張卡片（比照 GitLab）；GitHub 每則留言是一個不能回覆的討論串，所以也是一則一張。
    private func makeThreadCards(
        _ threads: [IssueThread], item: GitLabItem, me: GitLabUser?, baseURL: URL?, now: Date
    ) -> [IssueThreadCard] {
        let style = IssueThreadCard.Style(me: me, now: now) { [unowned self] markdown in
            makeMarkdownView(markdown, item: item, baseURL: baseURL)
        }
        return threads.compactMap { thread in
            guard let card = IssueThreadCard(thread: thread, style: style) else { return nil }
            card.onReply = { [weak self] in self?.expandThread(thread.id) }
            card.onOpenHiddenReplies = { [weak self] in self?.openAllNotes(nil) }
            return card
        }
    }

    @objc private func retryNotes(_ sender: Any?) {
        onRetryNotes?()
    }

    @objc private func openAllNotes(_ sender: Any?) {
        guard let url = shownItem.flatMap({ URL(string: $0.webURL) }) else { return }
        openURL(url)
    }

    // MARK: - 輸入框

    func applySuggestion(_ result: IssueDraftResult?, block: IssueSuggestionAdoptBlock?) {
        suggestionStack.isHidden = result == nil || result == .noReplyNeeded
        suggestionBody.isHidden = true
        suggestionReview.isHidden = true
        suggestionActions.isHidden = true
        switch result {
        case .ready(let draft):
            suggestionTitle.stringValue = "AI 草稿 · \(draft.provider.title)"
            suggestionBody.stringValue = draft.body
            suggestionBody.isHidden = false
            suggestionReview.stringValue = "待你確認：\(draft.toConfirm)"
            suggestionReview.isHidden = draft.toConfirm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            suggestionActions.isHidden = false
            suggestionButton.isEnabled = block == nil
            suggestionButton.toolTip = switch block {
            case .notesNotLoaded: "留言載入後才能套用"
            case .notesFailed: "留言讀取失敗，按「重試」後才能套用"
            case .scopePending: "正在確認這個 Workspace 對應的專案"
            case .threadGone: "這個討論串已不在最近留言中，請在瀏覽器回覆"
            case .composerHasDraft: "輸入框已有草稿，送出或清空後才能套用"
            case .sending: "正在送出，完成後才能套用"
            case .uncertain: "先確認上一則有沒有送出，再套用"
            case .unavailable: "請選取有 AI 草稿的單據"
            case nil: "帶入輸入框，確認後再送出"
            }
        case .waitingForUsage: suggestionTitle.stringValue = "AI 草稿等待可用的 token 配額"
        case .busy: suggestionTitle.stringValue = "AI 草稿排隊中"
        case .failed: suggestionTitle.stringValue = "AI 草稿暫時無法產生"
        case .none, .noReplyNeeded: break
        }
    }

    @objc private func adoptSuggestion(_ sender: Any?) { onAdoptSuggestion?() }

    func focusAdoptedReply() {
        if let replyComposer, replyComposer.superview != nil {
            layoutSubtreeIfNeeded()
            replyComposer.scrollToVisible(replyComposer.bounds)
            replyComposer.focus()
        } else {
            focusNewComment()
        }
    }

    /// 只更新輸入框（文字、狀態、回覆框放在哪張卡片），不重建留言卡片。
    func applyReplies(_ context: IssueReplyContext) {
        replies = context
        if let newCommentComposer {
            newCommentComposer.text = context.drafts[.newComment] ?? ""
            newCommentComposer.apply(context.states[.newComment] ?? .idle, canPost: context.canPost)
        }
        if let replyComposer, let id = context.expandedThreadID {
            replyComposer.text = context.drafts[.thread(id)] ?? ""
            replyComposer.apply(context.states[.thread(id)] ?? .idle, canPost: context.canPost)
        }
        placeReplyComposer(hadFocus: false)
    }

    /// 選單「新增留言…」：捲到留言區最下面，焦點放進新增留言框。
    func focusNewComment() {
        guard let composer = newCommentComposer, composer.window != nil else { return }
        layoutSubtreeIfNeeded()
        composer.scrollToVisible(composer.bounds)
        composer.focus()
    }

    private func prepareComposers(for source: IssueSource) {
        guard source != composerSource else { return }
        newCommentComposer?.removeFromSuperview()
        replyComposer?.removeFromSuperview()
        composerSource = source

        let newComment = IssueComposerView(kind: .newComment, source: source)
        newComment.onSend = { [weak self] in self?.onPost?(.newComment, $0) }
        newComment.onTextChange = { [weak self] in self?.onDraftChange?(.newComment, $0) }
        newComment.onCancel = { [weak self] in self?.onComposerCancel?(.newComment) }
        newCommentComposer = newComment

        let reply = IssueComposerView(kind: .reply, source: source)
        reply.onSend = { [weak self] text in self?.withExpandedThread { self?.onPost?(.thread($0), text) } }
        reply.onTextChange = { [weak self] text in self?.withExpandedThread { self?.onDraftChange?(.thread($0), text) } }
        reply.onCancel = { [weak self] in self?.withExpandedThread { self?.onComposerCancel?(.thread($0)) } }
        replyComposer = reply
        // 換來源一定換單，接著會重建留言段，新的輸入框在那時放進畫面。
        shownNotes = nil
    }

    private func withExpandedThread(_ body: (String) -> Void) {
        if let id = replies.expandedThreadID { body(id) }
    }

    /// 「回覆」：交給控制器記下展開哪一串（它會接著呼叫 `applyReplies`），再把焦點放進回覆框。
    private func expandThread(_ id: String?) {
        onExpandThread?(id)
        guard let replyComposer, replyComposer.window != nil else { return }
        layoutSubtreeIfNeeded()
        replyComposer.scrollToVisible(replyComposer.bounds)
        replyComposer.focus()
    }

    /// 回覆框放進展開中的討論串卡片（取代「回覆」），其餘卡片換回按鈕。
    /// 留言重新讀取中或讀取失敗時，回覆框先留在留言區（新增留言框上面），焦點與輸入法組字才不會因為離開視窗而中斷；
    /// 讀好了但討論串不見了才拿掉（控制器接著收起）。
    private func placeReplyComposer(hadFocus: Bool) {
        guard let replyComposer else { return }
        let expanded = replies.expandedThreadID.flatMap { id in threadCards.first { $0.threadID == id } }
        if let expanded {
            expanded.showReplyComposer(replyComposer)
            replyComposer.textView.setAccessibilityLabel("回覆 \(expanded.openingAuthor) 開頭的討論串")
        } else if replies.expandedThreadID != nil, !notesAreLoaded {
            keepInNotes(replyComposer)
        } else {
            replyComposer.removeFromSuperview()
        }
        for card in threadCards where card !== expanded { card.showReplyComposer(nil) }
        // 換到另一個父 View 時 AppKit 可能交出焦點；原本有焦點、也沒被別人拿走就還給它。
        if hadFocus, replyComposer.window != nil, isFocusFree { replyComposer.focus() }
    }

    private func keepInNotes(_ composer: IssueComposerView) {
        guard composer.superview !== notesStack else { return }
        let index = newCommentComposer.flatMap { notesStack.arrangedSubviews.firstIndex(of: $0) }
            ?? notesStack.arrangedSubviews.count
        notesStack.insertArrangedSubview(composer, at: index)
        composer.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
    }

    private func isFocused(_ composer: IssueComposerView) -> Bool {
        window != nil && window?.firstResponder === composer.textView
    }

    /// 焦點沒有在畫面上的其他 View（被移走的 View 交出焦點後，視窗自己或已離開視窗的 View 會留著當 first responder）。
    private var isFocusFree: Bool {
        guard let window else { return false }
        guard let responder = window.firstResponder else { return true }
        return responder === window || (responder as? NSView)?.window !== window
    }

    /// 留言段的內容換掉，但新增留言框一直留在最下面（同一個物件，不拿下來）。
    /// 先放新的 View、`placeComposers` 把回覆框搬進新卡片，最後才拿掉舊的，回覆框從頭到尾都在視窗裡。
    private func setNotesViews(_ views: [NSView], placeComposers: () -> Void) {
        let oldViews = notesStack.arrangedSubviews.filter { $0 !== newCommentComposer && $0 !== replyComposer }
        for (index, view) in views.enumerated() {
            notesStack.insertArrangedSubview(view, at: index)
            view.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
        }
        if let composer = newCommentComposer, composer.superview !== notesStack {
            notesStack.addArrangedSubview(composer)
            composer.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
        }
        placeComposers()
        for view in oldViews {
            notesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if let composer = newCommentComposer, let index = notesStack.arrangedSubviews.firstIndex(of: composer), index > 0 {
            notesStack.setCustomSpacing(Spacing.gutter, after: notesStack.arrangedSubviews[index - 1])
        }
    }

    // MARK: - 共用零件

    private func makeMarkdownView(_ markdown: String, item: GitLabItem, baseURL: URL?) -> NSView {
        let textView = GitLabTextView()
        textView.delegate = self
        let attributed = baseURL.map { GitLabMarkdown.render(
            markdown, projectURL: item.projectURL, baseURL: $0, projectID: item.projectID, source: item.source) }
            ?? NSAttributedString(string: markdown, attributes: [.font: Typography.text])
        textView.textStorage?.setAttributedString(Self.readingStyled(attributed))
        return textView
    }

    /// `GitLabMarkdown` 用外框字級排版；在檢視層換成閱讀字級：
    /// 字級放大（保留粗體、斜體與等寬，標題依層級放大）、加大行距（保留清單縮排，表格除外），
    /// 連結改回連結色才看得出能點；字變大後表格寬度要重新量。
    static func readingStyled(_ text: NSAttributedString) -> NSAttributedString {
        let styled = NSMutableAttributedString(attributedString: text)
        applyReadingStyle(to: styled)
        return styled
    }

    static func applyReadingStyle(to styled: NSMutableAttributedString) {
        let whole = NSRange(location: 0, length: styled.length)
        struct FontStyle: Hashable {
            let font: NSFont?
            let level: Int?
        }
        var fonts: [FontStyle: NSFont] = [:]
        styled.enumerateAttributes(in: whole) { attributes, range, _ in
            let style = FontStyle(font: attributes[.font] as? NSFont, level: attributes[GitLabMarkdown.headingLevelKey] as? Int)
            let font = fonts[style] ?? readingFont(from: style.font, headingLevel: style.level)
            fonts[style] = font
            styled.addAttribute(.font, value: font, range: range)
        }
        styled.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
            let base = (value as? NSParagraphStyle) ?? .default
            guard let style = base.mutableCopy() as? NSMutableParagraphStyle else { return }
            // 行距多出的空間會加在行的上方，表格格內是單行時文字會偏下，所以表格不加大行距。
            // 標題底線、引用直線這類一般的 NSTextBlock 照樣加。
            guard !(style.textBlocks.first is NSTextTableBlock) else { return }
            style.lineHeightMultiple = ReadingType.lineHeightMultiple
            styled.addAttribute(.paragraphStyle, value: style, range: range)
        }
        styled.enumerateAttribute(.link, in: whole) { value, range, _ in
            if value != nil { styled.addAttribute(.foregroundColor, value: NSColor.linkColor, range: range) }
        }
        GitLabMarkdown.fitTableWidths(in: styled)
    }

    private static func readingFont(from font: NSFont?, headingLevel: Int?) -> NSFont {
        guard let font else { return .systemFont(ofSize: ReadingType.bodySize) }
        let isMonospaced = font.fontDescriptor.symbolicTraits.contains(.monoSpace)
        // 等寬字比同列的字小 1pt 才看起來等高（和內文 13／等寬 12 同一個道理）。
        let textSize = headingLevel.map { ReadingType.headingSize(level: $0) } ?? ReadingType.bodySize
        let size = isMonospaced ? textSize - 1 : textSize
        return NSFont(descriptor: font.fontDescriptor, size: size) ?? font
    }

    private static func secondaryLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func makeSeparator() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        return separator
    }

    private func setViews(_ views: [NSView], in stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in views {
            stack.addArrangedSubview(view)
            // 靠左對齊的垂直 stack 不會自己撐滿寬度；每個子 View 都撐滿，換行與分隔線才有正確的寬度。
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    // MARK: - NSTextViewDelegate

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return false }
        // 內容來自不受信任的 Markdown；只開網頁連結，file://、smb://、自訂 scheme 一律吞掉。
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" { openURL(url) }
        return true
    }
}

@MainActor
final class GitLabFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 描述與留言內容：唯讀、可選取、沒有自己的捲動，高度跟著內容走。
@MainActor
final class GitLabTextView: NSTextView {
    private var reportedHeight: CGFloat = 0

    init() {
        // 手動組 TextKit 1：下面用 layoutManager 量內容高度。
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        isRichText = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = .zero
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        translatesAutoresizingMaskIntoConstraints = false
        linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        setContentHuggingPriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabTextView 不支援從 Interface Builder 建立")
    }

    override var intrinsicContentSize: NSSize {
        guard let container = textContainer, let layoutManager else { return super.intrinsicContentSize }
        if bounds.width > 0 { container.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: container)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(layoutManager.usedRect(for: container).height))
    }

    override func layout() {
        super.layout()
        // 寬度變了，同樣的文字會折成不同行數；高度跟著變才不會截掉或留白。
        let height = intrinsicContentSize.height
        guard height != reportedHeight else { return }
        reportedHeight = height
        invalidateIntrinsicContentSize()
    }
}

/// 標籤、里程碑、期限的小標：1pt `separatorColor` 細框，比照 Git 標籤的樣式；不用 GitLab 標籤的顏色。
@MainActor
final class GitLabTagView: NSView {
    private static let horizontalInset: CGFloat = 4
    private static let verticalInset: CGFloat = 1
    private let label: NSTextField

    /// 標籤自己排版（不用 Auto Layout），放進寬度還沒定的容器時才不會和 0 寬度衝突。
    var preferredSize: NSSize {
        // 混用兩種字型時 intrinsicContentSize 會算得比實際繪製窄，尾端的日期被截掉；以儲存格的尺寸為準。
        let content = label.cell?.cellSize ?? label.intrinsicContentSize
        return NSSize(width: ceil(max(content.width, label.intrinsicContentSize.width)) + 2 * Self.horizontalInset,
                      height: ceil(max(content.height, label.intrinsicContentSize.height)) + 2 * Self.verticalInset)
    }

    init(text: NSAttributedString) {
        label = NSTextField(labelWithAttributedString: text)
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.borderWidth = 1
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabTagView 不支援從 Interface Builder 建立")
    }

    override func layout() {
        super.layout()
        label.frame = bounds.insetBy(dx: Self.horizontalInset, dy: Self.verticalInset)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// 小標與動作按鈕的換行容器；高度由寬度決定，所以排版時回報新的固有高度。
@MainActor
final class GitLabFlowView: NSView {
    private let spacing: CGFloat
    private var reportedHeight: CGFloat = 0

    convenience init(tags: [GitLabTagView]) {
        self.init(views: tags, spacing: Spacing.tight)
    }

    init(views: [NSView], spacing: CGFloat) {
        self.spacing = spacing
        super.init(frame: .zero)
        for view in views { addSubview(view) }
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabFlowView 不支援從 Interface Builder 建立")
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: place(width: bounds.width > 0 ? bounds.width : 10_000, apply: false))
    }

    override func layout() {
        super.layout()
        let height = place(width: bounds.width, apply: true)
        guard height != reportedHeight else { return }
        reportedHeight = height
        invalidateIntrinsicContentSize()
    }

    /// 由左到右排，放不下就換行；回傳需要的總高度。
    @discardableResult
    private func place(width: CGFloat, apply: Bool) -> CGFloat {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: [(view: NSView, x: CGFloat, size: NSSize, baseline: CGFloat)] = []
        func placeRow() {
            let baseline = row.map(\.baseline).max() ?? 0
            if apply {
                for item in row {
                    item.view.frame = NSRect(origin: NSPoint(x: item.x, y: y + baseline - item.baseline), size: item.size)
                }
            }
            y += baseline + (row.map { $0.size.height - $0.baseline }.max() ?? 0)
            row.removeAll(keepingCapacity: true)
        }
        for view in subviews {
            let size = (view as? GitLabTagView)?.preferredSize ?? view.fittingSize
            let button = view as? NSButton
            // 有框按鈕的底色畫到邊緣，留出無框按鈕文字原有的左側空間。
            let inset: CGFloat = button?.isBordered == true ? 2 : 0
            if !row.isEmpty, x + inset + size.width > width {
                placeRow()
                y += spacing
                x = 0
            }
            row.append((view, x + inset, size, button?.firstBaselineOffsetFromTop ?? 0))
            x += inset + size.width + spacing
        }
        placeRow()
        return y
    }
}
