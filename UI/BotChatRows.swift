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

    init(_ turn: BotMessage, identity: Identity, mention: NSRange?, showsHandoff: Bool = false, onReply: ((BotID) -> Void)?) {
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
        var handoffLabels: [NSTextField] = []
        if turn.sender.kind == .user {
            let bubble = BotChatPrompt(turn, mention: mention)
            prompt = bubble
            let alignment = BotUI.column([bubble])
            alignment.alignment = .trailing
            sections.insert(alignment, at: 0)
        } else {
            prompt = nil
            if showsHandoff, turn.sender.kind == .bot {
                let from = turn.sender.name
                let to = identity.name
                let heading = BotChatColors.secondaryLabel("\(from) → \(to)", wraps: true)
                heading.setAccessibilityLabel("\(from)交接給\(to)")
                let content = BotUI.label(turn.content, wraps: true)
                content.isSelectable = true
                handoffLabels = [heading, content]
                sections.insert(contentsOf: handoffLabels, at: 0)
            }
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
            handoffLabels.forEach { $0.preferredMaxLayoutWidth = width }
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

    func showTurnStatus(_ text: String, running: Bool) {
        status.stringValue = text
        status.setAccessibilityLabel(text)
        badge.status = running ? .running : nil
        badge.isHidden = !running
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
    final class Heading: BotChatHistoryItem {
        private let title: NSButton
        private let badge = StatusBadge()
        private let missing = BotChatColors.secondaryLabel("工作紀錄已不在")
        private let continued = BotChatColors.secondaryLabel("接續")
        private let base = BotChatColors.secondaryLabel("")
        private let warning: NSTextField
        private let plate: NSBox

        init(open: @escaping () -> Void) {
            let stack = BotUI.column(spacing: Spacing.tight)
            let title = BotUI.button("", action: open)
            self.title = title
            title.font = Typography.textEmphasized
            title.lineBreakMode = .byTruncatingTail
            title.isBordered = false
            let chip = NSStackView(views: [badge, title])
            chip.spacing = Spacing.tight
            plate = box(chip, fill: Chrome.selected, radius: 6, margins: NSSize(width: Spacing.tight, height: 2))
            let name = NSStackView(views: [plate, missing, continued])
            name.alignment = .centerY
            let line = NSStackView(views: [name, base])
            line.alignment = .centerY
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
            warning = addNote("主工作目錄有未提交的修改，開發者拿不到這些修改。", to: stack)
            super.init(stack)
            prepare = { [weak self] width in
                guard let self else { return }
                let chipWidth = title.intrinsicContentSize.width + StatusBadge.size + chip.spacing
                    + 2 * (plate.contentViewMargins.width + plate.borderWidth)
                let nameWidth = chipWidth + (continued.isHidden ? 0 : name.spacing + continued.intrinsicContentSize.width)
                let wraps = !base.isHidden && nameWidth + Spacing.small + base.intrinsicContentSize.width > width
                line.orientation = wraps ? .vertical : .horizontal
                line.alignment = wraps ? .leading : .centerY
                line.spacing = wraps ? Spacing.tight : Spacing.small
            }
        }

        func update(_ heading: BotChatTimeline.Heading) {
            let work = heading.work
            plate.isHidden = work == nil
            missing.isHidden = work != nil
            continued.isHidden = !heading.continued
            if let work {
                title.title = work.title
                title.setAccessibilityLabel("\(work.title)，\(work.status)")
                title.toolTip = heading.dispatch ?? work.title
                badge.indicator = indicator(work)
            }
            base.stringValue = heading.base.map { "從 \($0.branch) \($0.commit.prefix(7)) 開工" } ?? ""
            base.isHidden = heading.base == nil
            base.toolTip = heading.dispatch
            toolTip = heading.dispatch
            warning.isHidden = heading.base?.hasUncommittedChanges != true
            invalidateMeasurement()
        }
    }

    static func notice(_ text: String, original: String?, isMessage: Bool) -> BotChatHistoryItem {
        let stack = BotUI.column()
        let row = isMessage ? BotChatHistoryRow(stack) : BotChatHistoryItem(stack)
        row.toolTip = original
        addNote(text, to: stack, tooltip: original)
        return row
    }

    final class Decision: BotChatHistoryItem {
        private let title = BotUI.label("", wraps: true)
        private let badge = StatusBadge()
        private let note: NSTextField
        private let buttons: [(BotWork.Action, NSButton)]
        private let controls = NSStackView()

        init(open: @escaping () -> Void, perform: @escaping (BotWork.Action) -> Void) {
            title.font = Typography.textEmphasized
            let header = NSStackView(views: [badge, title])
            header.alignment = .centerY
            let content = BotUI.column([header])
            header.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor).isActive = true
            note = addNote("", to: content)
            let actions: [BotWork.Action] = [.openReview, .resume]
            buttons = actions.map { action in
                (action, BotUI.button(action.menuAction.groupTitle, accented: action == .openReview) { perform(action) })
            }
            controls.addArrangedSubview(BotUI.button("看工作", action: open))
            content.addArrangedSubview(controls)
            let plate = box(content, fill: Chrome.hover, radius: 10, margins: NSSize(width: 14, height: 12))
            let stack = BotUI.column([plate])
            plate.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            super.init(stack)
        }

        func update(_ work: BotChatTimeline.Work, reason: String, actions: Set<BotWork.Action>) {
            title.stringValue = work.title
            title.setAccessibilityLabel("\(work.title)，\(work.status)")
            badge.indicator = indicator(work)
            note.stringValue = reason
            var index = 0
            for (action, button) in buttons {
                if actions.contains(action) {
                    if button.superview == nil { controls.insertArrangedSubview(button, at: index) }
                    index += 1
                } else if button.superview != nil {
                    controls.removeArrangedSubview(button)
                    button.removeFromSuperview()
                }
            }
            invalidateMeasurement()
        }
    }

    private static func indicator(_ work: BotChatTimeline.Work) -> StatusIndicator {
        switch work.state {
        case .planned: SessionStatus.idle.indicator
        case .awaitingDecision: SessionStatus.waiting.indicator
        case .needsAttention: SessionStatus.failed.indicator
        case .finished where work.merged:
            StatusIndicator(token: "DONE", symbolName: TaskCheckSummary.Category.passed.symbolName,
                            spokenName: work.status, tone: .running)
        case .finished: Subagent.State.stopped.indicator
        default: SessionStatus.running.indicator
        }
    }

    @discardableResult
    private static func addNote(_ text: String, to stack: NSStackView, tooltip: String? = nil) -> NSTextField {
        let label = BotChatColors.secondaryLabel(text, wraps: true)
        label.toolTip = tooltip
        label.isSelectable = true
        stack.addArrangedSubview(label)
        label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return label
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
