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
        role.font = Typography.token
        let time = turn.time.formatted(date: .omitted, time: .shortened)
        let timestamp = BotChatColors.secondaryLabel(time)
        timestamp.font = Typography.data
        timestamp.toolTip = turn.time.formatted(date: .abbreviated, time: .shortened)
        let header = NSStackView(views: [avatar, author, role, badge, status, timestamp, NSView()])
        header.distribution = .fill
        header.alignment = .centerY
        header.spacing = Spacing.small
        if let onReply, let member = identity.member {
            let button = BotUI.button("回覆") { onReply(member.id) }
            button.isBordered = false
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
            let step = BotChatColors.secondaryLabel("\(turn.sender.name) · \(turn.content)")
            step.font = Typography.token
            sections.insert(step, at: 0)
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
            role.isHidden = roleName.isEmpty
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
