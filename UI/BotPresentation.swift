import AppKit

enum BotAction: CaseIterable {
    case toggle, create, edit, editMemory, stop, delete
    case createDiscussion, retryDiscussion, continueDiscussion, saveDiscussion
    case createGroup, deleteGroup, toggleGroup, workList, editChecks
    case openReview, openTerminal, resumeWork, stopWork, startWork, deletePlan
    case moveUp, moveDown, replyLatest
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

    static let workSecondaryColor = NSColor(name: nil) { appearance in
        var result = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            result = MainActor.assumeIsolated {
                let background = Chrome.panel.resolvedSRGB
                guard let color = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) else { return .labelColor }
                let blended = background.blended(withFraction: color.alphaComponent, of: color.resolvedSRGB) ?? color
                return blended.adjusted(toContrast: StatusColors.minimumTextContrast, against: background)
            }
        }
        return result
    }

    static func button(_ text: String, accented: Bool = false, action: @escaping () -> Void) -> NSButton {
        let button = BotButton(title: text, target: nil, action: nil)
        button.target = button
        button.action = #selector(BotButton.press)
        button.handler = action
        if accented { button.applyAccent() }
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
    private var accented = false

    override var intrinsicContentSize: NSSize {
        accented ? NSSize(width: 78, height: 24) : super.intrinsicContentSize
    }

    func applyAccent() {
        if !accented {
            accented = true
            isBordered = false
            wantsLayer = true
            layer?.cornerRadius = 7
            setContentCompressionResistancePriority(.required, for: .horizontal)
            setContentCompressionResistancePriority(.required, for: .vertical)
            invalidateIntrinsicContentSize()
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let foreground = Chrome.isDark(effectiveAppearance) ? NSColor(srgbRed: 0, green: 0.1, blue: 0.125, alpha: 1) : .white
            layer?.backgroundColor = TechAccent.text.resolvedSRGB.cgColor
            attributedTitle = NSAttributedString(string: title, attributes: [
                .foregroundColor: foreground, .font: Typography.textEmphasized,
            ])
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if accented { applyAccent() }
    }

    @objc func press() { handler?() }
}

extension BotGroupMemberPresentation {
    init(_ member: BotDiscussionCoordinator.Member, isHost: Bool) {
        self.init(id: member.id, name: member.name, roleName: isHost ? "主持人" : "成員",
                  avatar: member.bot?.avatar ?? .legacyAvatar(for: member.id),
                  agent: member.bot?.agent ?? member.confirmed.agent)
    }

    @MainActor
    static func members(of group: BotDiscussion, in discussion: BotDiscussionCoordinator) -> [Self] {
        discussion.members(group).map { Self($0, isHost: $0.id == group.hostID) }
    }

    @MainActor
    static func members(of group: BotGroup, in work: BotWorkCoordinator) -> [Self] {
        let members = work.members(of: group)
        return [members.lead.map { Self(bot: $0, roleName: "負責人") },
                members.developer.map { Self(bot: $0, roleName: "開發者") }].compactMap { $0 }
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

extension BotWorkTimeline.Status {
    @MainActor
    func badge() -> StatusBadge {
        let badge = StatusBadge()
        badge.indicator = indicator
        return badge
    }

    private var indicator: StatusIndicator {
        switch self {
        case .idle: .idle
        case .running: SessionStatus.running.indicator
        case .waiting: SessionStatus.waiting.indicator
        case .failed: SessionStatus.failed.indicator
        case .stopped: Subagent.State.stopped.indicator
        case .merged:
            StatusIndicator(token: "DONE", symbolName: TaskCheckSummary.Category.passed.symbolName,
                            spokenName: "已合併", tone: .running)
        case .completed: StatusIndicator(token: "DONE", symbolName: "checkmark", spokenName: "完成", tone: .running)
        }
    }

    var spokenName: String { indicator.spokenName }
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
    static let sidebarMoves: [Self] = [.moveUp, .moveDown]

    var groupTitle: String {
        switch self {
        case .createDiscussion: "新增討論小組…"
        case .retryDiscussion: "再試一次"
        case .continueDiscussion: "繼續討論"
        case .saveDiscussion: "再存一次"
        case .createGroup: "新增工作小組…"
        case .deleteGroup: "刪除小組…"
        case .toggleGroup: "展開／收合小組"
        case .workList: "工作清單"
        case .editChecks: "編輯檢查…"
        case .openReview: "開啟審閱"
        case .openTerminal: "前往終端機"
        case .resumeWork: "繼續…"
        case .stopWork: "停止工作"
        case .startWork: "派工"
        case .deletePlan: "刪除工作…"
        case .moveUp: "上移"
        case .moveDown: "下移"
        case .replyLatest: "回覆最近的 Bot 訊息"
        default: ""
        }
    }
}

struct BotSidebarEntry: Equatable {
    struct Summary: Equatable {
        enum Content: Equatable {
            case plain(String)
            case namedStatus(names: String, suffix: String)
        }

        let content: Content
        var time: Date? = nil

        var text: String {
            switch content {
            case .plain(let text): text
            case .namedStatus(let names, let suffix): names + suffix
            }
        }

        @MainActor
        init(text: String, time: Date? = nil) {
            content = .plain(text)
            self.time = time
        }

        init(names: String, suffix: String, time: Date?) {
            content = .namedStatus(names: names, suffix: suffix)
            self.time = time
        }

        @MainActor
        init(conversation: BotConversationID, center: BotCenter, fallback: String, finished: BotWork? = nil) {
            let latest = center.messages(in: conversation).last
            let body = finished?.stateText ?? latest.map {
                ($0.reply ?? $0.content).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            } ?? fallback
            let state = center.status(in: conversation).isWorking ? .working : finished == nil ? latest?.state : nil
            let prefix = state.flatMap { $0 == .completed ? nil : $0.botStatusText }
            self.init(text: prefix.map { $0 + " · " + body } ?? body, time: latest?.time)
        }
    }

    enum Avatar: Equatable {
        case bot(BotAvatarStyle)
        case group([BotGroupMemberPresentation])
    }

    let selection: BotSelection
    let name: String
    let summary: Summary
    let avatar: Avatar
    var selected = false
    var parent: BotGroupID?
    var discussionParent: BotDiscussionID?
    var parentSelection: BotSelection? { discussionParent.map(BotSelection.discussion) ?? parent.map(BotSelection.group) }
    var selectable = true
    var pausedReason: String?
    var role: String?
    var agent: TaskAgent?
    var working = false
    var collapsed: Bool?
    var decisionCount = 0
    var originalSummary: String?
    var selectedMember: String?
    var deletionProblem: String?

    var stamp: String {
        if decisionCount > 0 { return "需要你 \(decisionCount)" }
        return summary.time.map {
            Calendar.current.isDateInToday($0) ? $0.formatted(date: .omitted, time: .shortened)
                : $0.formatted(.dateTime.month().day())
        } ?? ""
    }

    var accessibilityLabel: String {
        let status = pausedReason.map { "暫停 · \($0)" } ?? (working ? "工作中" : role.map { _ in "未在工作" })
        var labels = [name, role, agent?.botDisplayName, status, summary.text, stamp, originalSummary]
        if case .group(let members) = avatar { labels += members.map { "\($0.roleName) \($0.name)" } }
        if let selectedMember { labels.append("含目前的對話：\(selectedMember)") }
        return labels.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
    }

    var toolTip: String {
        let time = summary.time?.formatted(date: .abbreviated, time: .shortened)
        return [name, role, agent?.botDisplayName, pausedReason, summary.text, time, originalSummary]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct BotSidebarGroup {
    struct Member {
        let bot: BotGroupMemberPresentation
        let summary: BotSidebarEntry.Summary
        var workingDirectly = false
        var workingInGroup = false
        var selectable = true
        var pausedReason: String?
    }

    let item: BotSelection
    let name: String
    let members: [Member]
    let summary: BotSidebarEntry.Summary
    let collapsed: Bool
    var decisionCount = 0
    private var deletionProblem: String?

    init(id: BotGroupID, name: String, members: [Member], summary: BotSidebarEntry.Summary,
         collapsed: Bool, decisionCount: Int = 0) {
        self.init(item: .group(id), name: name, members: members, summary: summary,
                  collapsed: collapsed, decisionCount: decisionCount)
    }

    private init(item: BotSelection, name: String, members: [Member], summary: BotSidebarEntry.Summary,
                 collapsed: Bool, decisionCount: Int = 0, deletionProblem: String? = nil) {
        self.item = item
        self.name = name
        self.members = members
        self.summary = summary
        self.collapsed = collapsed
        self.decisionCount = decisionCount
        self.deletionProblem = deletionProblem
    }

    @MainActor
    static func make(_ group: BotDiscussion, center: BotCenter, discussion: BotDiscussionCoordinator) -> Self {
        let latest = discussion.messages(group.id).last
        let state = discussion.state(group.id)
        let roster = discussion.members(group)
        let members = roster.map { member in
            let bot = BotGroupMemberPresentation(member, isHost: member.id == group.hostID)
            let direct = BotSelection.bot(bot.id).conversation
            let summary: BotSidebarEntry.Summary = if let problem = member.problem { .init(text: problem) }
                else { .init(conversation: direct, center: center, fallback: member.projectName) }
            return Member(bot: bot, summary: summary, workingDirectly: center.status(in: direct).isWorking,
                          workingInGroup: latest?.botID == bot.id && discussion.startedAt(group.id) != nil,
                          selectable: member.bot != nil, pausedReason: member.problem)
        }
        let status = state.busy ? discussion.statusText(group.id) : latest.map { $0.reply ?? $0.content } ?? "討論小組"
        return Self(item: .discussion(group.id), name: group.name, members: members,
                    summary: .init(text: status, time: latest?.time), collapsed: group.collapsed,
                    deletionProblem: discussion.restriction(.delete, in: group.id))
    }

    @MainActor
    func entries(selection: BotSelection?, claiming claimed: inout Set<BotSelection>) -> [BotSidebarEntry] {
        // 即使小組已收合，重複成員也保留在第一個小組的清單位置。
        let visibleMembers = members.filter { claimed.insert(.bot($0.bot.id)).inserted }
        let selected = collapsed ? visibleMembers.first { selection == .bot($0.bot.id) } : nil
        let working = collapsed ? visibleMembers.filter(\.workingDirectly) : []
        let visibleSummary: BotSidebarEntry.Summary
        if let selected {
            visibleSummary = .init(text: "目前對話：\(selected.bot.name)", time: selected.summary.time)
        } else if !working.isEmpty {
            let names = working.map(\.bot.name).joined(separator: "、")
            visibleSummary = .init(names: names, suffix: " · 工作中", time: working.compactMap(\.summary.time).max())
        } else {
            visibleSummary = summary
        }

        let group = BotSidebarEntry(selection: item, name: name, summary: visibleSummary,
            avatar: .group(members.map(\.bot)), selected: selection == item || selected != nil,
            collapsed: collapsed, decisionCount: decisionCount,
            originalSummary: selected != nil || !working.isEmpty ? summary.text : nil, selectedMember: selected?.bot.name,
            deletionProblem: deletionProblem)
        guard !collapsed else { return [group] }
        return [group] + visibleMembers.map { member in
            let bot = member.bot
            var entry = BotSidebarEntry(selection: .bot(bot.id), name: bot.name, summary: member.summary,
                avatar: .bot(bot.avatar), selected: selection == .bot(bot.id), selectable: member.selectable,
                pausedReason: member.pausedReason, role: bot.roleName, agent: bot.agent,
                working: member.workingDirectly || member.workingInGroup)
            if case .group(let id) = item { entry.parent = id }
            if case .discussion(let id) = item { entry.discussionParent = id }
            return entry
        }
    }

    @MainActor
    static func make(_ group: BotGroup, center: BotCenter, work: BotWorkCoordinator) -> Self {
        let messages = center.messages(in: group.conversationID)
        let active = messages.last { $0.state == .working }
        let members = BotGroupMemberPresentation.members(of: group, in: work).map { bot in
            let direct = BotSelection.bot(bot.id).conversation
            return Member(bot: bot, summary: .init(conversation: direct, center: center, fallback: ""),
                          workingDirectly: center.status(in: direct).isWorking, workingInGroup: active?.botID == bot.id)
        }
        let finished = messages.last?.workID.flatMap(work.work).flatMap { $0.state == .finished ? $0 : nil }
        let fallback = BotSidebarEntry.Summary(conversation: group.conversationID, center: center,
                                               fallback: "小組", finished: finished)
        let summary = stepSummary(active, members: members, work: work)
            ?? work.works(in: group.id, section: .active).first {
                $0.state == .dispatching || $0.state == .checking
            }.map { .init(text: $0.state.label, time: fallback.time) }
            ?? fallback
        return Self(id: group.id, name: group.name, members: members, summary: summary,
                    collapsed: center.isGroupCollapsed(group.id),
                    decisionCount: work.works(in: group.id, section: .needsDecision).count)
    }

    @MainActor
    private static func stepSummary(_ message: BotMessage?, members: [Member],
                                    work: BotWorkCoordinator) -> BotSidebarEntry.Summary? {
        guard let message, message.sender.kind == .system, let job = message.workID.flatMap(work.work),
              let worker = members.first(where: { $0.bot.id == message.botID }) else { return nil }
        switch job.state {
        case .developing:
            if job.rounds.dropLast().last?.verdict == .returnForChanges {
                return .init(text: "退回修正，第 \(job.rejectionCount) 次", time: message.time)
            }
            return .init(names: worker.bot.name, suffix: "開發中", time: message.time)
        case .reviewing:
            return .init(names: worker.bot.name, suffix: "審查中", time: message.time)
        default:
            return nil
        }
    }
}
