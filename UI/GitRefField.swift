import AppKit

/// Git 日誌標題列的輸入框：平時是一行文字（目前檢視的分支），點下去變成可以打字的輸入框，不畫框線。
/// 只管顯示與鍵盤，打了什麼、要跳去哪裡由 `GitHistoryViewController` 決定。
@MainActor
final class GitRefField: NSView, NSTextFieldDelegate {
    /// 點了平時的文字，想開始打字。
    var onBegin: (() -> Void)?
    var onChange: ((String) -> Void)?
    /// ↑ 是 -1，↓ 是 1。
    var onMove: ((Int) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    /// 失去焦點。
    var onLoseFocus: (() -> Void)?

    let textField = NSTextField()
    private lazy var button = NSButton(title: "", target: self, action: #selector(pressed))
    private let searchIcon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
    private(set) var isEditing = false

    /// 平時顯示的文字，例如 `⎇ main`。
    private(set) var title = ""

    init() {
        super.init(frame: .zero)
        button.isBordered = false
        button.alignment = .left
        button.lineBreakMode = .byTruncatingMiddle
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = Typography.data
        textField.placeholderString = "分支或 commit 編號"
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.isAutomaticTextCompletionEnabled = false
        textField.delegate = self
        textField.setAccessibilityLabel("搜尋分支或 commit 編號")
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        for subview in [button, searchIcon, textField] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            subview.setContentHuggingPriority(.init(1), for: .horizontal)
            subview.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            searchIcon.leadingAnchor.constraint(equalTo: leadingAnchor),
            searchIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 14),
            textField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: Spacing.tight),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setEditing(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitRefField 不支援從 Interface Builder 建立")
    }

    /// - Parameter spokenName: VoiceOver 念的名稱。
    func setTitle(_ title: String, spokenName: String) {
        self.title = title
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Typography.data, .foregroundColor: NSColor.linkColor,
        ])
        button.setAccessibilityLabel(spokenName)
    }

    override var toolTip: String? {
        didSet { button.toolTip = toolTip }
    }

    func beginEditing() {
        if !isEditing {
            textField.stringValue = ""
            setEditing(true)
        }
        window?.makeFirstResponder(textField)
    }

    /// 先標成沒在編輯再讓出焦點，`onLoseFocus` 才不會又被呼叫一次。
    func endEditing() {
        guard isEditing else { return }
        setEditing(false)
        if textField.currentEditor() != nil { window?.makeFirstResponder(nil) }
    }

    private func setEditing(_ editing: Bool) {
        isEditing = editing
        button.isHidden = editing
        searchIcon.isHidden = !editing
        textField.isHidden = !editing
    }

    @objc private func pressed() {
        onBegin?()
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        onChange?(textField.stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if isEditing { onLoseFocus?() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): onMove?(1)
        case #selector(NSResponder.moveUp(_:)): onMove?(-1)
        case #selector(NSResponder.insertNewline(_:)): onSubmit?()
        case #selector(NSResponder.cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }
}
