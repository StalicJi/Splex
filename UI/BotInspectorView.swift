import AppKit

@MainActor
final class BotInspectorView: NSView {
    var onEditMemory: (() -> Void)?
    private let memory = BotUI.label("", wraps: true)

    init() {
        super.init(frame: .zero)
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
        let column = BotUI.column([InspectorGroupView(content: memoryColumn), InspectorGroupView(content: permissions)],
                                  spacing: Spacing.gutter)
        for group in column.arrangedSubviews { group.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        BotUI.embed(VerticalScrollView(content: column), in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ bot: Bot) {
        memory.stringValue = bot.memory.isEmpty ? "還沒有記憶" : bot.memory
    }
}
