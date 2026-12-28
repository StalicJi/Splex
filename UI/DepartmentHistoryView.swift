import AppKit
import Combine

@MainActor
final class DepartmentHistoryView: NSView, NSTextViewDelegate {
    private enum DeliveryStatus: Equatable {
        case held, afterResume, unconfirmed, blockedByDraft, unsent

        var label: String {
            switch self {
            case .held: "保留中，尚未送出"
            case .afterResume: "繼續後送出"
            case .unconfirmed: "沒有確認收到"
            case .blockedByDraft: "你在它的窗格打過字，立即送出會連那些字一起送"
            case .unsent: "未送出"
            }
        }

        @MainActor var color: NSColor { self == .afterResume ? TechAccent.text : .secondaryLabelColor }
    }

    private struct DeliveryDetail: Equatable {
        let recipient: DepartmentID?
        let status: DeliveryStatus
        var actions: [DepartmentAction] = []
    }

    private struct Row: Equatable {
        let entry: DepartmentConversationEntry
        let recipients: [DepartmentID]
        let deliveries: [DeliveryDetail]
        var senderMarkNumber: Int? = nil
        let canRevealSender: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            if let a = lhs.entry.message, let b = rhs.entry.message {
                return a.id == b.id && a.sender == b.sender && a.kind == b.kind && a.body == b.body
                    && a.createdAt == b.createdAt && a.needsUserDecision == b.needsUserDecision
                    && lhs.recipients == rhs.recipients && lhs.deliveries == rhs.deliveries
                    && lhs.senderMarkNumber == rhs.senderMarkNumber
                    && lhs.canRevealSender == rhs.canRevealSender
            }
            return lhs.entry == rhs.entry
        }
    }

    private struct ReadingPosition {
        let rowIndex: Int
        let offset: CGFloat
    }

    @MainActor
    private struct HistoryFonts {
        let body: NSFont
        let metadata: NSFont
        let author: NSFont
        let time: NSFont
        let timeWidth: CGFloat
        let enlarged: Bool

        init(_ pointSize: Int) {
            let size = CGFloat(pointSize)
            let delta = size - ReadingType.bodySize
            body = NSFont.systemFont(ofSize: size)
            metadata = NSFont.systemFont(ofSize: Typography.text.pointSize + delta)
            author = NSFont.systemFont(ofSize: Typography.textEmphasized.pointSize + delta, weight: .semibold)
            time = NSFont.monospacedSystemFont(ofSize: Typography.data.pointSize + delta, weight: .regular)
            timeWidth = ceil(42 * time.pointSize / Typography.data.pointSize)
            enlarged = delta > 0
        }
    }

    private struct MessageText {
        let byline: NSView
        let body: NSTextField
    }

    @MainActor
    private struct ComposerSpacing {
        let gap: CGFloat
        let insets: NSEdgeInsets
        var verticalPadding: CGFloat { insets.top + insets.bottom + gap }

        static let regular = Self(gap: 6, insets: NSEdgeInsets(top: 8, left: 12, bottom: 10, right: 12))
        static let tight = Self(gap: 2, insets: NSEdgeInsets(top: 2, left: 12, bottom: 2, right: 12))
    }

    private struct ScalableView {
        let view: NSView
        var messageText: MessageText? = nil
        let applyFonts: (HistoryFonts) -> Void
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
    private let emptyMessage = DepartmentViews.label("", color: .secondaryLabelColor)
    private let emptyAction = DepartmentButton("")
    private let paper = DepartmentSurface(fill: Chrome.panel, radius: 8)
    private lazy var header = DepartmentViews.row([badge, participants, topic, DepartmentViews.spacer(), progress, pause])
    private lazy var footer = DepartmentViews.row([footerBadge, footerStatus, DepartmentViews.spacer(), footerCount])
    private let readingZoom: ReadingZoom
    private var zoomObservation: AnyCancellable?
    private var fonts: HistoryFonts
    private var rowViews: [ScalableView] = []
    private var renderedRows: [Row] = []
    private var renderedParticipants: [DepartmentParticipant] = []
    private var renderedEnded = false
    private lazy var newMessageBar = DepartmentViews.row([DepartmentViews.spacer(), newMessages])
    private var drafts: [DepartmentConversationID: Draft] = [:]
    private var conversation: DepartmentConversation?
    private var configuringHistory = false
    private var followsBottom = true
    private var readingPosition: ReadingPosition?
    private var previousViewport = NSSize.zero
    private var previousDocument = NSSize.zero
    private var deliveryFeedback: [DepartmentConversationID: DepartmentDeliveryAddress] = [:]
    private var composerError: String?
    private let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm"
        return format
    }()

    var onAction: ((DepartmentAction, DepartmentActionContext) -> Void)?
    var onSend: ((DepartmentConversationID, DepartmentRecipient, String) throws -> Void)?
    var onClose: (() -> Void)?

    init(readingZoom: ReadingZoom = ReadingZoom()) {
        self.readingZoom = readingZoom
        fonts = HistoryFonts(readingZoom.pointSize)
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("department-history")
        setAccessibilityLabel("往來紀錄")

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
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollDidMove), name: NSScrollView.didLiveScrollNotification, object: scroll)
        scroll.setContentHuggingPriority(.init(1), for: .vertical)

        let live = newMessageBar
        live.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        live.identifier = NSUserInterfaceItemIdentifier("department-new-messages")
        newMessages.onPress = { [weak self] in self?.revealNewest() }
        live.isHidden = true

        let composerArea = makeComposer()
        footer.edgeInsets = NSEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        footerStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        form.onScrollKey = { [weak self] in self?.scrollFromKeyboard($0) ?? false }
        for section in [paper, footerSurface] {
            form.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -16).isActive = true
        }

        emptyAction.identifier = NSUserInterfaceItemIdentifier("department-empty-add")
        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = Spacing.gutter
        empty.addArrangedSubview(emptyMessage)
        empty.addArrangedSubview(emptyAction)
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
        applyComposerFonts()
        zoomObservation = readingZoom.$pointSize
            .dropFirst()
            .throttle(for: .milliseconds(120), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] size in self?.applyZoom(size) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 視窗也會詢問沒有焦點的 View，所以先確認往來紀錄正蓋住內容區。
        guard window != nil, !isHiddenOrHasHiddenAncestor, let action = ReadingZoom.Action(event: event) else {
            return super.performKeyEquivalent(with: event)
        }
        readingZoom.apply(action)
        return true
    }

    private func applyZoom(_ size: Int) {
        guard fonts.body.pointSize != CGFloat(size) else { return }
        configuringHistory = true
        defer { configuringHistory = false }
        fonts = HistoryFonts(size)
        applyComposerFonts()
        for row in rowViews { row.applyFonts(fonts) }
        layoutSubtreeIfNeeded()
        restoreScrollPosition()
    }

    func configure(
        _ conversation: DepartmentConversation?, allPaused: Bool, count: Int, pending: Int,
        blocked: Set<DepartmentDeliveryAddress>, visiblePanes: Set<DepartmentID>, canAddDepartment: Bool
    ) {
        let changedTab = self.conversation?.id != conversation?.id
        let hadFocus = window?.firstResponder === composer
        self.conversation = conversation
        let closed = conversation?.state == .ended
        form.isHidden = conversation == nil
        empty.isHidden = conversation != nil
        updateEmptyState(departmentCount: count, canAddDepartment: canAddDepartment)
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
        pause.setSpacedSymbol(paused ? "play.fill" : "pause.fill")
        pause.isProminent = paused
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
            composerError = nil
            updateFeedback()
        } else {
            for (index, person) in conversation.participants.enumerated() {
                recipient.setLabel(person.name, forSegment: index)
            }
        }
        if (changedTab && hadFocus) || (closed && hadFocus) { focusHistory() }
        let blockedByMessage = Dictionary(grouping: blocked, by: \.messageID)
        let displayed = conversation.entries.map { entry in
            guard let message = entry.message else { return Row(entry: entry, recipients: [], deliveries: [], canRevealSender: false) }
            let pendingDrafts = Set(blockedByMessage[message.id, default: []].map(\.recipientID))
            let recipients: [DepartmentID]
            let deliveries: [DeliveryDetail]
            switch message.destination {
            case .user(_, let held):
                recipients = []
                deliveries = held ? [DeliveryDetail(recipient: nil, status: .held)] : []
            case .departments(let states):
                recipients = conversation.participants.map(\.id).filter { states[$0] != nil }
                deliveries = recipients.compactMap { id in
                    guard let state = states[id] else { return nil }
                    return deliveryDetail(id: id, state: state, author: message.sender, paused: paused,
                                          blocked: pendingDrafts.contains(id), closed: closed)
                }
            }
            let author = if case .department(let id) = message.sender {
                conversation.participants.first { $0.id == id }
            } else {
                nil as DepartmentParticipant?
            }
            return Row(entry: entry, recipients: recipients, deliveries: deliveries,
                       senderMarkNumber: author?.markNumber,
                       canRevealSender: message.needsUserDecision && author.map { visiblePanes.contains($0.id) } == true)
        }
        replaceRows(displayed, changedTab: changedTab)
    }

    private func updateEmptyState(departmentCount: Int, canAddDepartment: Bool) {
        let action: DepartmentAction
        switch departmentCount {
        case 0:
            emptyMessage.stringValue = "先新增部門，就能在這裡開啟往來紀錄。"
            action = .newDepartment
        case 1:
            emptyMessage.stringValue = "還需要第二個部門，才能開始對話。"
            action = .newDepartment
        default:
            emptyMessage.stringValue = "還沒有對話。新增對話後，部門的往來會顯示在這裡。"
            action = .newConversation
        }
        emptyAction.title = action.title
        emptyAction.setAccessibilityLabel(action.title)
        emptyAction.isEnabled = action == .newConversation || canAddDepartment
        emptyAction.onPress = { [weak self] in self?.onAction?(action, .selection) }
    }

    private func deliveryDetail(
        id: DepartmentID, state: DepartmentDeliveryState, author: DepartmentSender, paused: Bool,
        blocked: Bool, closed: Bool
    ) -> DeliveryDetail? {
        let held: DeliveryStatus = author == .user ? .afterResume : .held
        switch state {
        case .held:
            return DeliveryDetail(recipient: id, status: held)
        case .waiting where paused:
            return DeliveryDetail(recipient: id, status: held)
        case .unconfirmed:
            return DeliveryDetail(recipient: id, status: .unconfirmed, actions: closed ? [] : [.retry, .assumeDelivered])
        case .waiting where blocked:
            return DeliveryDetail(recipient: id, status: .blockedByDraft, actions: [.sendNow])
        case .unsent:
            return DeliveryDetail(recipient: id, status: .unsent)
        default:
            return nil
        }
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
        followsBottom = true
        readingPosition = nil
        setNewMessages(false)
        layoutSubtreeIfNeeded()
        scrollToBottom()
    }

    func showFeedback(for address: DepartmentDeliveryAddress, in conversation: DepartmentConversation) {
        guard isAwaitingDelivery(address, in: conversation) else { return }
        deliveryFeedback[address.conversationID] = address
        if self.conversation?.id == address.conversationID { updateFeedback() }
    }

    func reconcileDeliveryFeedback(in conversations: [DepartmentConversation]) {
        guard !deliveryFeedback.isEmpty else { return }
        let previous = deliveryFeedback
        deliveryFeedback = previous.filter { id, address in
            guard let conversation = conversations.first(where: { $0.id == id }) else { return false }
            return isAwaitingDelivery(address, in: conversation)
        }
        if deliveryFeedback != previous { updateFeedback() }
    }

    private func isAwaitingDelivery(_ address: DepartmentDeliveryAddress, in conversation: DepartmentConversation) -> Bool {
        guard conversation.id == address.conversationID, conversation.state != .ended,
              let message = conversation.messages.first(where: { $0.id == address.messageID }) else { return false }
        let state = message.deliveryState(for: address.recipientID)
        return state == .waiting || state == .sending
    }

    func clearFeedback(in id: DepartmentConversationID) {
        guard deliveryFeedback.removeValue(forKey: id) != nil else { return }
        if conversation?.id == id { updateFeedback() }
    }

    private func updateFeedback() {
        let hasDeliveryFeedback = conversation.map { deliveryFeedback[$0.id] != nil } ?? false
        let deliveryMessage = hasDeliveryFeedback ? "目前仍未送出。請確認部門已閒置，再試一次。" : nil
        let feedback = composerError ?? deliveryMessage
        guard errorLabel.stringValue != (feedback ?? "") || errorLabel.isHidden != (feedback == nil) else { return }
        errorLabel.stringValue = feedback ?? ""
        errorLabel.isHidden = feedback == nil
        needsLayout = true
    }

    private let composerArea = NSStackView()
    private let editor = NSScrollView()
    private lazy var editorHeight = editor.heightAnchor.constraint(equalToConstant: 48)
    private let recipientTitle = DepartmentViews.label("插話給", font: Typography.textEmphasized)
    private lazy var composerTarget = DepartmentViews.row([recipientTitle, recipient, DepartmentViews.spacer(), hint])
    private lazy var separateHintWidth = hint.widthAnchor.constraint(equalTo: composerTarget.widthAnchor)

    private func makeComposer() -> NSStackView {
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
        composer.wrapsPlaceholder = true
        composer.delegate = self
        composer.setAccessibilityLabel("插話內容")
        composer.onCommandReturn = { [weak self] in self?.submit() }
        composer.onCancel = { [weak self] in self?.focusHistory() }
        editor.documentView = composer
        editor.drawsBackground = false
        editor.hasVerticalScroller = true
        editor.autohidesScrollers = true
        editorHeight.isActive = true
        let input = DepartmentSurface(fill: Chrome.titlebar,
                                      stroke: Chrome.hairline(increasesContrast: Chrome.increasesContrast), radius: 7)
        DepartmentViews.pin(editor, in: input, inset: 1)

        recipient.segmentStyle = .rounded
        recipient.trackingMode = .selectOne
        recipient.controlSize = .small
        recipient.target = self
        recipient.action = #selector(recipientChanged)
        recipient.setAccessibilityLabel("插話對象")
        send.isProminent = true
        send.onPress = { [weak self] in self?.submit() }
        send.toolTip = "插話（⌘↩）"
        errorLabel.isHidden = true
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.wrapForZoom(true)
        composerArea.orientation = .vertical
        composerArea.alignment = .width
        setComposerSpacing(.regular)
        for section in [composerTarget, DepartmentViews.row([input, send]), errorLabel] {
            composerArea.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: composerArea.widthAnchor, constant: -24).isActive = true
        }
        send.isEnabled = false
        return composerArea
    }

    private func applyComposerFonts() {
        composer.font = fonts.body
        composer.needsDisplay = true
        hint.font = fonts.metadata
        errorLabel.font = fonts.body
        participants.setContentCompressionResistancePriority(fonts.enlarged ? .defaultLow : .defaultHigh, for: .horizontal)
        updateComposerLayout()
    }

    private func updateComposerLayout() {
        let lineHeight = composer.layoutManager?.defaultLineHeight(for: fonts.body) ?? fonts.body.pointSize
        let verticalInset = 2 * composer.textContainerInset.height
        let twoLines = ceil(2 * lineHeight + verticalInset)
        let placeholder = composer.placeholderHeight(forWidth: editor.contentSize.width)
        let minimum = 48 + (fonts.body.pointSize - ReadingType.bodySize) * 2
        let preferred = max(minimum, twoLines, ceil(placeholder + verticalInset))
        let targetWidth = bounds.width - form.edgeInsets.left - form.edgeInsets.right
            - composerArea.edgeInsets.left - composerArea.edgeInsets.right
        let height: CGFloat
        if fonts.enlarged, targetWidth > 0 {
            height = compactComposerHeight(preferred: preferred, twoLines: twoLines, targetWidth: targetWidth)
        } else {
            setComposerSpacing(.regular)
            positionComposerHint(onSeparateLine: false, visible: true)
            height = preferred
        }
        if editorHeight.constant != height { editorHeight.constant = height }
        composer.showsPlaceholder = height >= ceil(placeholder + verticalInset)
    }

    private func compactComposerHeight(preferred: CGFloat, twoLines: CGFloat, targetWidth: CGFloat) -> CGFloat {
        let title = recipientTitle.intrinsicContentSize
        let control = recipient.intrinsicContentSize
        let hintText = hint.attributedStringValue
        let singleLine = hintText.size()
        let separate = title.width + control.width + 3 * composerTarget.spacing + ceil(singleLine.width) + 4 > targetWidth
        let targetHeight = max(title.height, control.height)
        let regular = ComposerSpacing.regular
        let hintCost: CGFloat
        if separate {
            let availableWidth = max(1, targetWidth - 4)
            let wrapped = hintText.boundingRect(
                with: NSSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
            hintCost = ceil(wrapped.height) + regular.gap
        } else {
            hintCost = max(0, ceil(singleLine.height) - targetHeight)
        }

        // 按照收件者控制項、內距與其他固定內容計算文字框的可用高度。
        let liveHeight = newMessageBar.isHidden ? 0 : newMessageBar.fittingSize.height
        let sharedHeight = bounds.height - form.edgeInsets.top - form.edgeInsets.bottom - form.spacing
            - header.fittingSize.height - footer.fittingSize.height - liveHeight - 2
        guard sharedHeight > 0 else { return preferred }
        let errorHeight = errorLabel.isHidden ? 0 : errorLabel.bounds.height + regular.gap
        let editorBudget = floor(sharedHeight - minimumReadableHistoryHeight() - targetHeight
                                 - regular.verticalPadding - errorHeight - 2)
        // 先把文字框縮到兩行。仍放不下時才移除提示，把空間讓給訊息。
        let showHint = hintCost == 0 || editorBudget - hintCost >= twoLines
        let oneLine = twoLines / 2 + composer.textContainerInset.height
        let spacing: ComposerSpacing = !showHint && editorBudget < oneLine ? .tight : .regular
        setComposerSpacing(spacing)
        positionComposerHint(onSeparateLine: separate, visible: showHint)
        let room = editorBudget + regular.verticalPadding - spacing.verticalPadding - (showHint ? hintCost : 0)
        return min(preferred, max(20, room))
    }

    private func setComposerSpacing(_ spacing: ComposerSpacing) {
        if composerArea.spacing == spacing.gap && composerArea.edgeInsets.top == spacing.insets.top { return }
        composerArea.spacing = spacing.gap
        composerArea.edgeInsets = spacing.insets
    }

    private func positionComposerHint(onSeparateLine: Bool, visible: Bool) {
        let separate = composerArea.arrangedSubviews.contains(hint)
        if separate != onSeparateLine {
            separateHintWidth.isActive = false
            (separate ? composerArea : composerTarget).removeArrangedSubview(hint)
            hint.removeFromSuperview()
            if onSeparateLine {
                composerArea.insertArrangedSubview(hint, at: 1)
            } else {
                composerTarget.addArrangedSubview(hint)
            }
        }
        if hint.isHidden == visible { hint.isHidden = !visible }
        let needsWidth = onSeparateLine && visible
        if separateHintWidth.isActive != needsWidth { separateHintWidth.isActive = needsWidth }
    }

    private func minimumReadableHistoryHeight() -> CGFloat {
        guard !rowViews.isEmpty else { return 0 }
        let index = readingPosition?.rowIndex ?? rowViews.count - 1
        let rows = rowViews.prefix(index + 1)
        guard let row = rows.last(where: { $0.messageText != nil }) ?? rowViews.first(where: { $0.messageText != nil }),
              let text = row.messageText, text.body.bounds.height > 0 else { return 0 }
        let byline = text.byline.convert(text.byline.bounds, to: row.view)
        let body = text.body.convert(text.body.bounds, to: row.view)
        let distance = row.view.isFlipped ? body.minY - byline.minY : byline.maxY - body.maxY
        let firstLine = composer.layoutManager?.defaultLineHeight(for: fonts.body) ?? fonts.body.pointSize
        // 跟隨底端時，訊息底部的留白也會佔用可見範圍。
        return ceil(distance + firstLine + (followsBottom ? 13 : 0))
    }

    @objc private func recipientChanged() { storeDraft() }

    func undoManager(for view: NSTextView) -> UndoManager? { composerUndo }

    func textDidChange(_ notification: Notification) {
        storeDraft()
        composerError = nil
        if let id = conversation?.id { clearFeedback(in: id) }
        updateFeedback()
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
            composerError = nil
            clearFeedback(in: conversation.id)
            updateFeedback()
            refreshSend()
        } catch {
            composerError = error.localizedDescription
            updateFeedback()
        }
    }

    private var isAtBottom: Bool {
        guard let document = scroll.documentView else { return true }
        return document.bounds.height - scroll.contentView.bounds.maxY <= 3
    }

    private func replaceRows(_ rows: [Row], changedTab: Bool) {
        let participants = conversation?.participants ?? []
        let ended = conversation?.state == .ended
        let sameParticipantNames = renderedParticipants.elementsEqual(participants) {
            $0.id == $1.id && $0.name == $1.name
        }
        let needsRebuild = changedTab || !sameParticipantNames || renderedEnded != ended
        guard rows != renderedRows || needsRebuild else { return }
        renderedParticipants = participants
        renderedEnded = ended
        if changedTab {
            followsBottom = true
            readingPosition = nil
        }
        let hasNew = !changedTab && rows.count > renderedRows.count
        if hasNew && isAtBottom {
            followsBottom = true
            readingPosition = nil
        }
        configuringHistory = true
        defer { configuringHistory = false }
        guard let conversation else {
            for index in rowViews.indices.reversed() { removeRow(at: index) }
            renderedRows = []
            setNewMessages(false)
            return
        }
        for index in rowViews.indices.reversed() where index >= rows.count || needsRebuild {
            removeRow(at: index)
        }
        for (index, row) in rows.enumerated() {
            if !needsRebuild, renderedRows.indices.contains(index), row == renderedRows[index] { continue }
            if index < rowViews.count { removeRow(at: index) }
            let rowView = makeRow(row, in: conversation)
            if fonts.body.pointSize != ReadingType.bodySize { rowView.applyFonts(fonts) }
            rowViews.insert(rowView, at: index)
            history.insertArrangedSubview(rowView.view, at: index)
            rowView.view.widthAnchor.constraint(equalTo: history.widthAnchor).isActive = true
        }
        renderedRows = rows
        setNewMessages(!followsBottom && (hasNew || hasNewMessages))
        layoutSubtreeIfNeeded()
        restoreScrollPosition()
        window?.recalculateKeyViewLoop()
    }

    private func removeRow(at index: Int) {
        let view = rowViews.remove(at: index).view
        history.removeArrangedSubview(view)
        view.removeFromSuperview()
    }

    override func layout() {
        guard !configuringHistory, !form.isHidden else {
            super.layout()
            if !form.isHidden && !composerArea.isHidden { updateComposerLayout() }
            return
        }
        configuringHistory = true
        defer { configuringHistory = false }
        super.layout()
        scroll.layoutSubtreeIfNeeded()
        if !composerArea.isHidden { updateComposerLayout() }
        restoreScrollPosition()
    }

    private func restoreScrollPosition() {
        if followsBottom {
            scrollToBottom()
        } else if let readingPosition, let document = scroll.documentView {
            if rowViews.indices.contains(readingPosition.rowIndex) {
                let row = rowViews[readingPosition.rowIndex].view
                let frame = row.convert(row.bounds, to: document)
                setScrollOrigin(frame.minY + min(readingPosition.offset, max(0, frame.height - 1)))
            }
        }
        rememberScrollGeometry()
    }

    private func scrollToBottom() {
        guard let document = scroll.documentView else { return }
        rememberScrollGeometry()
        setScrollOrigin(document.bounds.height)
    }

    private func setScrollOrigin(_ y: CGFloat) {
        guard let document = scroll.documentView else { return }
        let clip = scroll.contentView
        let bottom = max(0, document.bounds.height - clip.bounds.height)
        let origin = max(0, min(y, bottom))
        guard clip.bounds.minY != origin else { return }
        clip.scroll(to: NSPoint(x: 0, y: origin))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func scrollFromKeyboard(_ key: UInt16) -> Bool {
        guard scroll.documentView != nil else { return false }
        let clip = scroll.contentView.bounds
        let page = max(20, clip.height - 20)
        let target: CGFloat
        switch key {
        case 115: target = 0
        case 119: revealNewest(); return true
        case 116: target = clip.minY - page
        case 121: target = clip.minY + page
        case 126: target = clip.minY - 20
        case 125: target = clip.minY + 20
        default: return false
        }
        setScrollOrigin(target)
        scrollDidMove()
        return true
    }

    private func rememberScrollGeometry() {
        previousViewport = scroll.contentView.bounds.size
        previousDocument = scroll.documentView?.bounds.size ?? .zero
    }

    private func setNewMessages(_ visible: Bool) { newMessageBar.isHidden = !visible }

    @objc private func scrollBoundsChanged() {
        guard !configuringHistory else { return }
        // 重排也會改變 clip bounds。讓 layout 用重排前記下的訊息復原位置。
        let resized = scroll.contentView.bounds.size != previousViewport
            || scroll.documentView?.bounds.size != previousDocument
        if resized {
            needsLayout = true
        } else {
            scrollDidMove()
        }
    }

    @objc private func scrollDidMove() {
        guard !configuringHistory, let document = scroll.documentView else { return }
        rememberScrollGeometry()
        followsBottom = isAtBottom
        if followsBottom {
            readingPosition = nil
            if hasNewMessages {
                setNewMessages(false)
                needsLayout = true
            }
            return
        }

        let clipTop = scroll.contentView.bounds.minY
        // 紀錄依時間向後追加；同一段對話中，原本的列位置會對應同一則訊息。
        for (index, row) in rowViews.enumerated() {
            let frame = row.view.convert(row.view.bounds, to: document)
            if frame.maxY > clipTop {
                readingPosition = ReadingPosition(rowIndex: index, offset: max(0, clipTop - frame.minY))
                break
            }
        }
    }

    private func makeRow(_ row: Row, in conversation: DepartmentConversation) -> ScalableView {
        switch row.entry {
        case .system(let notice):
            let body: String
            let showsPause: Bool
            switch notice.kind {
            case .manualPause:
                body = "你暫停了這段對話"
                showsPause = true
            case .allPaused:
                body = "你暫停了所有對話"
                showsPause = true
            case .automaticPause:
                body = notice.body
                showsPause = true
            case .stoppedWithoutMessage, nil:
                body = notice.body
                showsPause = false
            }
            let text = DepartmentViews.label("\(dateFormat.string(from: notice.createdAt))  \(body)", color: .secondaryLabelColor)
            let left = DepartmentViews.line()
            let right = DepartmentViews.line()
            let mark = StatusBadge()
            mark.indicator = showsPause ? DepartmentViews.pause : nil
            let divider = DepartmentViews.row([left] + (showsPause ? [mark] : []) + [text, right])
            left.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
            let inset = NSView()
            DepartmentViews.pin(divider, in: inset, inset: 10)
            return ScalableView(view: DepartmentViews.column([inset, DepartmentViews.line()], spacing: 0)) { fonts in
                text.font = fonts.metadata
                text.wrapForZoom(fonts.enlarged)
                text.alignment = fonts.enlarged ? .center : .natural
            }
        case .message(let message):
            return messageView(message, row: row, in: conversation)
        }
    }

    private func messageView(
        _ message: DepartmentMessage, row state: Row, in conversation: DepartmentConversation
    ) -> ScalableView {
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
        let timeWidth = time.widthAnchor.constraint(equalToConstant: 42)
        timeWidth.isActive = true
        let mark = DepartmentMarkView(number: state.senderMarkNumber, size: 24)
        let who = DepartmentViews.label("", font: Typography.textEmphasized)
        let author = NSMutableAttributedString(
            string: sender, attributes: [.font: Typography.textEmphasized,
                                         .foregroundColor: userMessage ? TechAccent.text : NSColor.labelColor])
        author.append(NSAttributedString(string: "  →  \(destination)", attributes: [
            .font: Typography.textEmphasized, .foregroundColor: NSColor.labelColor,
        ]))
        who.attributedStringValue = author
        let type = DepartmentViews.label(kind, color: .secondaryLabelColor)
        let inline = state.recipients.count <= 1 && state.deliveries.count == 1
            && state.deliveries[0].actions.isEmpty && state.deliveries[0].status != .unconfirmed
            ? state.deliveries.first : nil
        let status = inline.map { DepartmentViews.label($0.status.label, color: $0.status.color) }
        let byline = DepartmentHistoryByline(author: who, kind: type, status: status)
        let body = DepartmentViews.wrapped(message.body, selectable: true)
        body.identifier = NSUserInterfaceItemIdentifier("department-message-body")
        var sections: [ScalableView] = []
        if message.needsUserDecision, case .department(let author) = message.sender, conversation.state != .ended {
            let context = DepartmentActionContext.message(conversation.id, message.id)
            let reveal = button(.goToTerminal, .department(author))
            reveal.isEnabled = state.canRevealSender
            let waiting = StatusBadge()
            waiting.status = .waiting
            let label = DepartmentViews.wrapped("合併和 push 只有你能核准")
            let approval = DepartmentMessageActionsView(
                label: label, badge: waiting,
                buttons: [button(.reply, context), reveal, button(.handled, context)], buttonSpacing: 4)
            let card = DepartmentSurface(fill: Chrome.hover, stroke: Chrome.hairline(increasesContrast: Chrome.increasesContrast), radius: 6)
            DepartmentViews.pin(approval, in: card, inset: 6)
            sections.append(ScalableView(view: card) { fonts in
                label.font = fonts.body
                approval.headingFontDidChange()
            })
        }
        if inline == nil {
            sections += state.deliveries.map { deliveryView($0, message: message, in: conversation) }
        }
        let text = DepartmentViews.column([byline, body] + sections.map(\.view), spacing: 5)
        let content = NSView()
        for view in [time, mark, text] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            time.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            time.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            mark.topAnchor.constraint(equalTo: time.topAnchor),
            mark.leadingAnchor.constraint(equalTo: time.trailingAnchor, constant: 8),
            mark.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -8),
            text.topAnchor.constraint(equalTo: time.topAnchor),
            text.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            text.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        let panel = DepartmentSurface(fill: userMessage ? TechAccent.color.withAlphaComponent(0.07) : nil)
        DepartmentViews.pin(DepartmentViews.column([content, DepartmentViews.line()], spacing: 0), in: panel)
        return ScalableView(view: panel, messageText: MessageText(byline: byline, body: body)) { fonts in
            time.font = fonts.time
            timeWidth.constant = fonts.timeWidth
            who.font = fonts.author
            let styledAuthor = NSMutableAttributedString(attributedString: author)
            styledAuthor.addAttribute(.font, value: fonts.author, range: NSRange(location: 0, length: styledAuthor.length))
            who.attributedStringValue = styledAuthor
            type.font = fonts.metadata
            status?.font = fonts.metadata
            byline.useEnlargedFonts(fonts.enlarged)
            body.font = fonts.body
            for section in sections { section.applyFonts(fonts) }
        }
    }

    private func deliveryView(
        _ detail: DeliveryDetail, message: DepartmentMessage, in conversation: DepartmentConversation
    ) -> ScalableView {
        let department = conversation.participants.first { $0.id == detail.recipient }
        let status = department.map { "\($0.name) · \(detail.status.label)" } ?? detail.status.label
        let label = DepartmentViews.wrapped(status, color: detail.status.color)
        let actions: [DepartmentButton] = department.map { person in
            let context = DepartmentActionContext.delivery(.init(
                conversationID: conversation.id, messageID: message.id, recipientID: person.id))
            return detail.actions.map { button($0, context) }
        } ?? []
        guard !actions.isEmpty else {
            return ScalableView(view: DepartmentViews.row([label, DepartmentViews.spacer()], spacing: 5)) {
                label.font = $0.body
            }
        }
        let actionView = DepartmentMessageActionsView(label: label, buttons: actions, buttonSpacing: 5)
        return ScalableView(view: actionView) { fonts in
            label.font = fonts.body
            actionView.headingFontDidChange()
        }
    }

    private func button(_ action: DepartmentAction, _ context: DepartmentActionContext) -> DepartmentButton {
        let button = DepartmentButton(action.title) { [weak self] in self?.onAction?(action, context) }
        button.tag = action.rawValue
        if action == .sendNow {
            button.toolTip = DepartmentAction.immediateSendDraftWarning
        }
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

@MainActor
private final class DepartmentHistoryByline: NSStackView {
    private let labels: [NSTextField]
    private let spacer = DepartmentViews.spacer()
    private var inlineWidth: CGFloat = 0
    private lazy var labelWidthLimits = labels.map { $0.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor) }

    init(author: NSTextField, kind: NSTextField, status: NSTextField?) {
        labels = [author, kind] + [status].compactMap { $0 }
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = Spacing.small
        for view in [author, kind, spacer] + [status].compactMap({ $0 }) { addArrangedSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func useEnlargedFonts(_ enlarged: Bool) {
        for label in labels {
            label.wrapForZoom(enlarged)
            label.setContentCompressionResistancePriority(enlarged ? .defaultLow : .defaultHigh, for: .horizontal)
        }
        inlineWidth = enlarged
            ? labels.reduce(0) { $0 + ceil($1.attributedStringValue.size().width) + 4 }
                + spacing * CGFloat(labels.count)
            : 0
        needsLayout = true
    }

    override func layout() {
        let stacked = inlineWidth > 0 && bounds.width > 0 && bounds.width < inlineWidth
        if stacked != (orientation == .vertical) {
            orientation = stacked ? .vertical : .horizontal
            alignment = stacked ? .leading : .centerY
            spacer.isHidden = stacked
            if stacked { NSLayoutConstraint.activate(labelWidthLimits) }
            else { NSLayoutConstraint.deactivate(labelWidthLimits) }
        }
        super.layout()
    }
}

private extension NSTextField {
    func wrapForZoom(_ wraps: Bool) {
        let mode: NSLineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        guard lineBreakMode != mode else { return }
        cell?.usesSingleLineMode = !wraps
        cell?.wraps = wraps
        maximumNumberOfLines = wraps ? 0 : 1
        lineBreakMode = mode
        invalidateIntrinsicContentSize()
    }
}

@MainActor
private final class DepartmentMessageActionsView: NSView {
    private let heading: NSStackView
    private let label: NSTextField
    private let badgeWidth: CGFloat
    private var headingWidth: CGFloat
    private let actions = NSView()
    private let buttons: [DepartmentButton]
    private let buttonWidths: [CGFloat]
    private let buttonSpacing: CGFloat
    private let spacing: CGFloat
    private lazy var actionsWidth = actions.widthAnchor.constraint(equalToConstant: 0)
    private lazy var inlineConstraints: [NSLayoutConstraint] = {
        let fitHeight = heightAnchor.constraint(equalToConstant: 0)
        fitHeight.priority = .fittingSizeCompression
        return [
            heading.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -2 * spacing),
            heading.centerYAnchor.constraint(equalTo: centerYAnchor),
            actions.centerYAnchor.constraint(equalTo: centerYAnchor),
            heading.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            actions.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            fitHeight,
        ]
    }()
    private lazy var stackedConstraints = [
        heading.trailingAnchor.constraint(equalTo: trailingAnchor),
        heading.topAnchor.constraint(equalTo: topAnchor),
        actions.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: spacing),
        actions.bottomAnchor.constraint(equalTo: bottomAnchor),
    ]
    private var actionConstraints: [NSLayoutConstraint] = []
    private var lines: [Range<Int>] = []
    private var stacked = false

    init(label: NSTextField, badge: StatusBadge? = nil, buttons: [DepartmentButton], buttonSpacing: CGFloat) {
        self.label = label
        heading = DepartmentViews.row([badge, label].compactMap { $0 }, spacing: Spacing.small)
        let badgeWidth = badge == nil ? 0 : StatusBadge.size + Spacing.small
        self.badgeWidth = badgeWidth
        headingWidth = ceil(label.attributedStringValue.size().width) + 4 + badgeWidth
        self.buttons = buttons
        buttonWidths = buttons.map { ceil($0.intrinsicContentSize.width) }
        self.buttonSpacing = buttonSpacing
        spacing = badge == nil ? buttonSpacing : Spacing.small
        super.init(frame: .zero)
        for view in [heading, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for button in buttons {
            button.translatesAutoresizingMaskIntoConstraints = false
            actions.addSubview(button)
        }
        actionsWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: trailingAnchor),
            actions.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            actionsWidth,
        ] + inlineConstraints)
        arrange(for: .infinity)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func headingFontDidChange() {
        headingWidth = ceil(label.attributedStringValue.size().width) + 4 + badgeWidth
        needsLayout = true
    }

    override func layout() {
        if bounds.width > 0 { arrange(for: bounds.width) }
        super.layout()
    }

    private func lineWidth(_ line: Range<Int>) -> CGFloat {
        buttonWidths[line].reduce(0, +) + CGFloat(line.count - 1) * buttonSpacing
    }

    private func arrange(for width: CGFloat) {
        let allButtons = buttons.indices
        let stacked = headingWidth + spacing * 2 + lineWidth(allButtons) > width
        var lines: [Range<Int>] = []
        var start = 0
        if stacked {
            for index in allButtons.dropFirst() where lineWidth(start..<(index + 1)) > width {
                lines.append(start..<index)
                start = index
            }
        }
        lines.append(start..<buttons.count)
        if stacked != self.stacked {
            NSLayoutConstraint.deactivate(self.stacked ? stackedConstraints : inlineConstraints)
            self.stacked = stacked
            NSLayoutConstraint.activate(stacked ? stackedConstraints : inlineConstraints)
        }
        guard lines != self.lines else { return }
        self.lines = lines
        NSLayoutConstraint.deactivate(actionConstraints)
        actionConstraints = []
        actionsWidth.constant = lines.map(lineWidth).max() ?? 0
        var top = actions.topAnchor
        var gap: CGFloat = 0
        for line in lines {
            let first = buttons[line.lowerBound]
            let last = buttons[line.upperBound - 1]
            actionConstraints += [
                first.topAnchor.constraint(equalTo: top, constant: gap),
                last.trailingAnchor.constraint(equalTo: actions.trailingAnchor),
            ]
            for index in line {
                let button = buttons[index]
                actionConstraints.append(button.widthAnchor.constraint(equalToConstant: buttonWidths[index]))
                if index > line.lowerBound {
                    actionConstraints += [
                        button.leadingAnchor.constraint(equalTo: buttons[index - 1].trailingAnchor, constant: buttonSpacing),
                        button.centerYAnchor.constraint(equalTo: first.centerYAnchor),
                    ]
                }
            }
            top = first.bottomAnchor
            gap = buttonSpacing
        }
        actionConstraints.append(actions.bottomAnchor.constraint(equalTo: top))
        NSLayoutConstraint.activate(actionConstraints)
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
