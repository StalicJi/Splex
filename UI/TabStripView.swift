import AppKit

/// Workspace 內的 Tab 列。只有兩個以上 Tab 時由上層顯示。
@MainActor
final class TabStripView: NSView {
    struct Item: Equatable {
        let id: TabID
        let title: String
        let needsAttention: Bool
    }

    var onSelect: ((TabID) -> Void)?
    var onClose: ((TabID) -> Void)?
    var onNewTab: (() -> Void)?

    private let stack = NSStackView()
    private var items: [Item] = []
    private var selectedID: TabID?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TabStripView 不支援從 Interface Builder 建立")
    }

    func update(items: [Item], selectedID: TabID?) {
        guard items != self.items || selectedID != self.selectedID else { return }
        self.items = items
        self.selectedID = selectedID
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            stack.addArrangedSubview(makeTabButton(for: item, isSelected: item.id == selectedID))
        }
        let addButton = NSButton(
            image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Tab") ?? NSImage(),
            target: self, action: #selector(newTab))
        addButton.bezelStyle = .accessoryBarAction
        addButton.toolTip = "新增 Tab（⌘T）"
        stack.addArrangedSubview(addButton)
    }

    private func makeTabButton(for item: Item, isSelected: Bool) -> NSView {
        let title = item.needsAttention ? "● \(item.title)" : item.title
        let selectButton = NSButton(title: title, target: self, action: #selector(selectTab(_:)))
        selectButton.bezelStyle = .accessoryBarAction
        selectButton.setButtonType(.pushOnPushOff)
        selectButton.state = isSelected ? .on : .off
        selectButton.lineBreakMode = .byTruncatingMiddle
        selectButton.identifier = NSUserInterfaceItemIdentifier(item.id.description)
        selectButton.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true

        let closeButton = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "關閉 Tab") ?? NSImage(),
            target: self, action: #selector(closeTab(_:)))
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.isBordered = false
        closeButton.toolTip = "關閉 Tab（⌥⌘W）"
        closeButton.identifier = selectButton.identifier

        let container = NSStackView(views: [selectButton, closeButton])
        container.spacing = 0
        return container
    }

    private func tabID(of sender: Any?) -> TabID? {
        guard let identifier = (sender as? NSView)?.identifier?.rawValue else { return nil }
        return items.first { $0.id.description == identifier }?.id
    }

    @objc private func selectTab(_ sender: Any?) {
        guard let id = tabID(of: sender) else { return }
        onSelect?(id)
    }

    @objc private func closeTab(_ sender: Any?) {
        guard let id = tabID(of: sender) else { return }
        onClose?(id)
    }

    @objc private func newTab() {
        onNewTab?()
    }
}
