import AppKit

enum BotAction: CaseIterable {
    case toggle, create, edit, editMemory, stop, delete
    case createGroup, deleteGroup, workList, editChecks
    case openReview, openTerminal, resumeWork, stopWork, startWork, deletePlan
}

extension TaskAgent {
    var botDisplayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    var botPrivacyExplanation: String {
        switch self {
        case .claude: "對話會傳給 Anthropic，使用你的訂閱額度。它只能讀這個專案，不能改檔。"
        case .codex: "對話會傳給 OpenAI，使用你的訂閱額度。它不能改檔，但讀得到你電腦上的其他檔案。"
        }
    }
}

extension BotMessageState {
    var botStatusText: String {
        switch self {
        case .queued: "等待中"
        case .working: "工作中"
        case .completed: "已完成"
        case .failed: "失敗"
        case .stopped: "已停止"
        case .interrupted: "中斷"
        }
    }

    var offersRetry: Bool {
        switch self {
        case .failed, .stopped, .interrupted: true
        case .queued, .working, .completed: false
        }
    }
}

@MainActor
enum BotUI {
    static func column(_ views: [NSView] = [], spacing: CGFloat = Spacing.small) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    static func label(_ text: String, subdued: Bool = false, wraps: Bool = false) -> NSTextField {
        let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = subdued ? .secondaryLabelColor : .labelColor
        if !wraps { label.lineBreakMode = .byTruncatingTail }
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func button(_ text: String, action: @escaping () -> Void) -> NSButton {
        let button = BotButton(title: text, target: nil, action: nil)
        button.target = button
        button.action = #selector(BotButton.press)
        button.handler = action
        return button
    }

    static func embed(_ child: NSView, in parent: NSView, inset: CGFloat = 0, safeTop: Bool = false) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: safeTop ? parent.safeAreaLayoutGuide.topAnchor : parent.topAnchor,
                                       constant: inset),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }

    static func duration(_ interval: TimeInterval) -> String {
        guard interval.isFinite, let seconds = Int(exactly: max(0, interval).rounded(.down)) else { return "已完成" }
        return seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分 \(seconds % 60) 秒"
    }
}

@MainActor
private final class BotButton: NSButton {
    var handler: (() -> Void)?
    @objc func press() { handler?() }
}

@MainActor
final class BotAvatar: NSView {
    private var initial: String

    init(_ name: String) {
        initial = String(name.prefix(1))
        super.init(frame: .zero)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ name: String) {
        let next = String(name.prefix(1))
        guard initial != next else { return }
        initial = next
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        BotPalette.avatar.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        let text = NSAttributedString(string: initial, attributes: [
            .font: Typography.textEmphasized, .foregroundColor: NSColor.labelColor,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}


enum BotSelection: Hashable {
    case bot(BotID)
    case group(BotGroupID)

    var conversation: BotConversationID {
        switch self {
        case .bot(let id): BotConversationID(id.rawValue)
        case .group(let id): BotConversationID(id.rawValue)
        }
    }
}

extension BotWork.Section {
    var title: String {
        switch self {
        case .needsDecision: "需要你"
        case .active: "進行中"
        case .planned: "已規劃"
        case .finished: "已完成"
        }
    }
}

extension BotWork.Action {
    static let displayOrder: [Self] = [.openReview, .openTerminal, .resume, .stop, .start, .deletePlan]

    var menuAction: BotAction {
        switch self {
        case .openReview: .openReview
        case .openTerminal: .openTerminal
        case .resume: .resumeWork
        case .stop: .stopWork
        case .start: .startWork
        case .deletePlan: .deletePlan
        }
    }
}

extension BotAction {
    var groupTitle: String {
        switch self {
        case .createGroup: "新增小組…"
        case .deleteGroup: "刪除小組…"
        case .workList: "工作清單"
        case .editChecks: "編輯檢查…"
        case .openReview: "開啟審閱"
        case .openTerminal: "前往終端機"
        case .resumeWork: "繼續…"
        case .stopWork: "停止工作"
        case .startWork: "派工"
        case .deletePlan: "刪除已規劃的工作…"
        default: ""
        }
    }
}
