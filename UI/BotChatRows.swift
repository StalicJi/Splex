import AppKit

@MainActor
final class BotChatTurn {
    struct Identity: Equatable {
        let name: String
        let avatar: BotAvatarStyle
        let member: BotGroupMemberPresentation?
    }

    let row: BotChatHistoryRow
    private let author = BotUI.label("")
    let status = BotChatColors.secondaryLabel("")
    private let role = BotChatColors.secondaryLabel("")
    private let rolePlate = NSBox()
    private let avatar: BotAvatar
    private let prompt: BotChatPrompt?
    private let body = BotUI.column(spacing: Spacing.tight)
    private let details = BotUI.column(spacing: Spacing.tight)
    private let badge = StatusBadge()
    private var replyButton: NSButton?
    private var replyBody: BotReplyText?
    var replyTextView: GitLabTextView? { replyBody?.textView }
    private var notes: [NSTextField] = []
    private var identity: Identity?
    private var reply: String?
    private(set) var parseCount = 0

    init(_ turn: BotMessage, identity: Identity, mention: NSRange?, onReply: ((BotID) -> Void)?) {
        avatar = BotAvatar(identity.avatar, size: .message)
        author.font = Typography.textEmphasized
        role.font = NSFont.systemFont(ofSize: 11)
        role.setContentCompressionResistancePriority(.required, for: .horizontal)
        rolePlate.boxType = .custom
        rolePlate.titlePosition = .noTitle
        rolePlate.cornerRadius = 4
        rolePlate.borderWidth = 1
        rolePlate.borderColor = Chrome.hairline(increasesContrast: Chrome.increasesContrast)
        rolePlate.contentViewMargins = NSSize(width: Spacing.tight, height: 1)
        if let content = rolePlate.contentView { BotUI.embed(role, in: content) }
        author.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let time = turn.time.formatted(date: .omitted, time: .shortened)
        let timestamp = BotChatColors.secondaryLabel(time)
        timestamp.font = Typography.data
        timestamp.toolTip = turn.time.formatted(date: .abbreviated, time: .shortened)
        let header = NSStackView(views: [avatar, author, rolePlate, badge, status, timestamp, NSView()])
        header.distribution = .fill
        header.alignment = .centerY
        header.spacing = Spacing.small
        if let onReply, let member = identity.member {
            let button = BotUI.button("回覆") { onReply(member.id) }
            button.isBordered = false
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            header.addArrangedSubview(button)
            replyButton = button
        }
        details.isHidden = true
        var sections: [NSView] = [header, body, details]
        if turn.sender.kind == .user {
            let bubble = BotChatPrompt(turn, mention: mention)
            prompt = bubble
            let alignment = BotUI.column([bubble])
            alignment.alignment = .trailing
            sections.insert(alignment, at: 0)
        } else {
            prompt = nil
        }
        let stack = BotUI.column(sections, spacing: Spacing.small)
        for section in sections {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        row = BotChatHistoryRow(stack)
        row.prepare = { [weak self] width in
            guard let self else { return }
            prompt?.measure(width: width)
            replyBody?.measure(width: width)
            notes.forEach { $0.preferredMaxLayoutWidth = width }
        }
        updateIdentity(identity, mention: mention)
    }

    func updateIdentity(_ next: Identity, mention: NSRange?) {
        if identity != next {
            let changesText = identity?.name != next.name || identity?.member?.roleName != next.member?.roleName
            identity = next
            avatar.show(next.avatar)
            author.stringValue = next.name
            let roleName = next.member?.roleName ?? ""
            role.stringValue = roleName
            rolePlate.isHidden = roleName.isEmpty
            author.toolTip = next.name
            replyButton?.setAccessibilityLabel("回覆 \(next.member?.name ?? next.name)")
            if changesText { row.invalidateMeasurement() }
        }
        prompt?.updateMention(mention)
    }

    func update(_ turn: BotMessage, delegate: NSTextViewDelegate, actions: [NSButton]) {
        if reply != turn.reply {
            reply = turn.reply
            replyBody?.removeFromSuperview()
            replyBody = turn.reply.map { BotReplyText(markdown: $0, delegate: delegate) }
            if let replyBody {
                parseCount += 1
                body.addArrangedSubview(replyBody)
                replyBody.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
            }
        }
        body.isHidden = replyBody == nil
        let duration = turn.duration.map(BotUI.duration)
        status.stringValue = turn.state == .completed && duration != nil && duration != "已完成"
            ? "工作了 \(duration ?? "")" : turn.state.botStatusText
        status.setAccessibilityLabel(turn.state.botStatusText)
        badge.status = turn.state == .working ? .running : nil
        badge.isHidden = turn.state != .working

        details.arrangedSubviews.forEach { $0.removeFromSuperview() }
        notes = [turn.addedToMemory ? "已加到記憶" : nil, turn.note].compactMap { $0 }.map {
            BotChatColors.secondaryLabel($0, wraps: true)
        }
        for label in notes {
            details.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: details.widthAnchor).isActive = true
        }
        for button in actions { details.addArrangedSubview(button) }
        details.isHidden = notes.isEmpty && actions.isEmpty
        row.invalidateMeasurement()
    }
}

@MainActor
private final class BotChatPrompt: NSBox {
    private let label: NSTextField
    private let content: String
    private let font = NSFont.systemFont(ofSize: ReadingType.bodySize)
    private var width: NSLayoutConstraint!
    private var mention: NSRange?

    init(_ turn: BotMessage, mention: NSRange?) {
        content = turn.content
        label = BotUI.label(content, wraps: true)
        super.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        borderType = .lineBorder
        cornerRadius = 12
        borderWidth = 1
        borderColor = Chrome.hairline(increasesContrast: Chrome.increasesContrast)
        fillColor = Chrome.selected
        contentViewMargins = .zero
        label.font = font
        label.isSelectable = true
        label.allowsEditingTextAttributes = false
        label.lineBreakMode = .byWordWrapping
        let time = turn.time.formatted(date: .abbreviated, time: .shortened)
        toolTip = time
        label.toolTip = time
        label.setAccessibilityLabel("你，\(time)，\(content)")
        if let contentView { BotUI.embed(label, in: contentView, inset: Spacing.small) }
        width = widthAnchor.constraint(equalToConstant: 20)
        width.isActive = true
        updateMention(mention)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func updateMention(_ next: NSRange?) {
        guard next != mention else { return }
        mention = next
        let text = NSMutableAttributedString(string: content, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        if let next {
            text.addAttribute(.backgroundColor, value: TechAccent.color.withAlphaComponent(0.2),
                              range: next)
        }
        label.attributedStringValue = text
    }

    func measure(width available: CGFloat) {
        let lineWidth = content.components(separatedBy: .newlines).map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        width.constant = min(floor(available * 0.78), ceil(lineWidth) + Spacing.small * 2 + 4)
        label.preferredMaxLayoutWidth = max(1, width.constant - (Spacing.small + borderWidth) * 2)
    }
}


@MainActor
enum BotChatColors {
    static let secondary = NSColor(name: "BotChatSecondary") { appearance in
        let shade = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.72 : 0.30
        return NSColor(srgbRed: shade, green: shade, blue: shade, alpha: 1)
    }

    static func secondaryLabel(_ text: String, wraps: Bool = false) -> NSTextField {
        let label = BotUI.label(text, wraps: wraps)
        label.textColor = secondary
        return label
    }
}

@MainActor
enum BotChatWorkRows {
    static func heading(_ heading: BotChatTimeline.Heading, open: @escaping (BotWorkID) -> Void) -> BotChatHistoryItem {
        var parts: [NSView] = []
        if let work = heading.work {
            let title = BotUI.button(work.title) { open(work.id) }
            title.font = Typography.textEmphasized
            title.lineBreakMode = .byTruncatingTail
            title.isBordered = false
            title.setAccessibilityLabel("\(work.title)，\(work.status)")
            title.toolTip = heading.dispatch ?? work.title
            let chip = NSStackView(views: [badge(work), title])
            chip.spacing = Spacing.tight
            let plate = box(chip, fill: Chrome.selected, radius: 6,
                            margins: NSSize(width: Spacing.tight, height: 2))
            plate.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            parts.append(plate)
        } else {
            parts.append(BotChatColors.secondaryLabel("工作紀錄已不在"))
        }
        if heading.continued { parts.append(BotChatColors.secondaryLabel("接續")) }
        if let base = heading.base {
            let label = BotChatColors.secondaryLabel("從 \(base.branch) \(base.commit.prefix(7)) 開工")
            label.toolTip = heading.dispatch
            label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            parts.append(label)
        }
        let line = NSStackView(views: parts)
        line.alignment = .centerY
        let stack = BotUI.column([line], spacing: Spacing.tight)
        line.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        let row = BotChatHistoryItem(stack)
        row.toolTip = heading.dispatch
        if heading.base?.hasUncommittedChanges == true {
            addNote("主工作目錄有未提交的修改，開發者拿不到這些修改。", to: stack)
        }
        return row
    }

    static func notice(_ text: String, original: String?, isMessage: Bool) -> BotChatHistoryItem {
        let stack = BotUI.column()
        let row = isMessage ? BotChatHistoryRow(stack) : BotChatHistoryItem(stack)
        row.threadSpacing = Spacing.small
        row.toolTip = original
        addNote(text, to: stack, tooltip: original)
        return row
    }

    static func decision(_ work: BotChatTimeline.Work, reason: String, actions: Set<BotWork.Action>,
                         open: @escaping () -> Void, perform: @escaping (BotWork.Action) -> Void) -> BotChatHistoryItem {
        let title = BotUI.label(work.title, wraps: true)
        title.font = Typography.textEmphasized
        title.setAccessibilityLabel("\(work.title)，\(work.status)")
        let header = NSStackView(views: [badge(work), title])
        header.alignment = .centerY
        let content = BotUI.column([header])
        header.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor).isActive = true
        addNote(reason, to: content)
        let buttons = [.openReview, .resume].filter { actions.contains($0) }.map { action in
            BotUI.button(action.menuAction.groupTitle, accented: action == .openReview) { perform(action) }
        } + [BotUI.button("看工作", action: open)]
        let controls = NSStackView(views: buttons)
        content.addArrangedSubview(controls)
        let plate = box(content, fill: Chrome.hover, radius: 10, margins: NSSize(width: 14, height: 12))
        let stack = BotUI.column([plate])
        plate.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return BotChatHistoryItem(stack)
    }

    private static func badge(_ work: BotChatTimeline.Work) -> StatusBadge {
        let badge = StatusBadge()
        badge.indicator = switch work.state {
        case .planned: SessionStatus.idle.indicator
        case .awaitingDecision: SessionStatus.waiting.indicator
        case .needsAttention: SessionStatus.failed.indicator
        case .finished where work.merged:
            StatusIndicator(token: "DONE", symbolName: TaskCheckSummary.Category.passed.symbolName,
                            spokenName: work.status, tone: .running)
        case .finished: Subagent.State.stopped.indicator
        default: SessionStatus.running.indicator
        }
        return badge
    }

    private static func addNote(_ text: String, to stack: NSStackView, tooltip: String? = nil) {
        let label = BotChatColors.secondaryLabel(text, wraps: true)
        label.toolTip = tooltip
        label.isSelectable = true
        stack.addArrangedSubview(label)
        label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private static func box(_ content: NSView, fill: NSColor, radius: CGFloat, margins: NSSize) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = radius
        box.borderWidth = 1
        box.borderColor = Chrome.hairline(increasesContrast: Chrome.increasesContrast)
        box.fillColor = fill
        box.contentViewMargins = margins
        if let container = box.contentView { BotUI.embed(content, in: container) }
        return box
    }
}
