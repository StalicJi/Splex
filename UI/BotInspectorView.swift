import AppKit

@MainActor
final class BotInspectorView: NSView {
    var onEditMemory: (() -> Void)?
    private let avatar = BotAvatar(.square, size: .profile)
    private let name = BotUI.label("", wraps: true)
    private let context = BotUI.label("", subdued: true, wraps: true)
    private let responsibility = BotUI.label("", wraps: true)
    private let memory = BotUI.label("", wraps: true)

    init() {
        super.init(frame: .zero)
        name.font = Typography.textEmphasized
        let identity = BotUI.column([name, context], spacing: Spacing.tight)
        for field in identity.arrangedSubviews { field.widthAnchor.constraint(equalTo: identity.widthAnchor).isActive = true }
        let heading = NSStackView(views: [avatar, identity])
        heading.alignment = .top
        heading.distribution = .fill
        let profile = BotUI.column([heading, responsibility])
        for field in profile.arrangedSubviews { field.widthAnchor.constraint(equalTo: profile.widthAnchor).isActive = true }

        memory.isSelectable = true
        let edit = BotUI.button("查看與修改…") { [weak self] in self?.onEditMemory?() }
        let memoryColumn = BotUI.column([Typography.sectionHeader("記憶"), memory, edit])
        memory.widthAnchor.constraint(equalTo: memoryColumn.widthAnchor).isActive = true
        let permissions = BotUI.column([Typography.sectionHeader("權限")])
        for permission in ["改檔", "合併", "push"] {
            let row = NSStackView(views: [BotUI.label(permission, subdued: true), NSView(), BotUI.label("不行")])
            permissions.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: permissions.widthAnchor).isActive = true
        }
        let column = BotUI.column([InspectorGroupView(content: profile), InspectorGroupView(content: memoryColumn),
                                   InspectorGroupView(content: permissions)], spacing: Spacing.gutter)
        for group in column.arrangedSubviews { group.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        BotUI.embed(VerticalScrollView(content: column), in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ bot: Bot, projectName: String?) {
        avatar.show(bot.avatar)
        name.stringValue = bot.name
        context.stringValue = "\(bot.agent.botDisplayName) · \(projectName ?? "找不到專案")"
        responsibility.stringValue = bot.responsibility.isEmpty ? "尚未設定職責" : bot.responsibility
        memory.stringValue = bot.memory.isEmpty ? "還沒有記憶" : bot.memory
    }
}

@MainActor
final class BotDiscussionInspector: NSView {
    private let roster = BotUI.column(spacing: Spacing.gutter)
    private var previous: [BotDiscussionCoordinator.Member]?
    private var host: BotID?

    init() {
        super.init(frame: .zero)
        let heading = BotUI.label("這個小組只討論，不會改檔", wraps: true)
        let column = BotUI.column([heading, Typography.sectionHeader("成員"), roster], spacing: Spacing.gutter)
        for row in column.arrangedSubviews { row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        BotUI.embed(VerticalScrollView(content: column), in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ group: BotDiscussion, members: [BotDiscussionCoordinator.Member]) {
        guard members != previous || host != group.hostID else { return }
        previous = members
        host = group.hostID
        roster.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for member in members {
            let identity = BotGroupMemberPresentation(member, isHost: member.id == group.hostID)
            let name = BotUI.label(identity.name, wraps: true)
            name.font = Typography.textEmphasized
            let role = BotUI.label("\(identity.roleName) · \(identity.agent.botDisplayName) · \(member.projectName)",
                                   subdued: true, wraps: true)
            let details = BotUI.column([name, role], spacing: Spacing.tight)
            if let problem = member.problem {
                details.addArrangedSubview(BotUI.label("暫停 · \(problem)", subdued: true, wraps: true))
            }
            for line in details.arrangedSubviews { line.widthAnchor.constraint(equalTo: details.widthAnchor).isActive = true }
            let row = NSStackView(views: [BotAvatar(identity.avatar, size: .profile), details])
            row.alignment = .top
            row.distribution = .fill
            roster.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: roster.widthAnchor).isActive = true
        }
    }
}
