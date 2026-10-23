import AppKit

/// 輸入框取得焦點時通知搜尋列，讓 Pane 知道焦點在搜尋列。
private final class SearchInputField: NSTextField {
    var onBecomeFirstResponder: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onBecomeFirstResponder?() }
        return accepted
    }
}

/// 終端機捲動緩衝搜尋列：只負責把使用者操作轉給 controller，並顯示 controller 回推的狀態。
@MainActor
final class TerminalSearchBar: NSView, NSTextFieldDelegate {
    static let preferredWidth: CGFloat = 280

    /// 輸入框有字時按 Esc：把焦點還給終端機，搜尋列保留。
    var onRequestTerminalFocus: (() -> Void)?
    /// 輸入框取得焦點。
    var onFieldFocus: (() -> Void)?
    /// 預設讀目前事件的修飾鍵；NSApp.currentEvent 無法偽造，測試改注入。
    var modifierFlags: () -> NSEvent.ModifierFlags = { NSApp.currentEvent?.modifierFlags ?? [] }

    var searchField: NSTextField { inputField }
    var counterText: String { counterLabel.stringValue }
    var isOlderEnabled: Bool { olderButton.isEnabled }
    var isNewerEnabled: Bool { newerButton.isEnabled }

    private let controller: TerminalSearchController
    private let inputField = SearchInputField()
    private let counterLabel = Typography.dataLabel()
    private let olderButton = PaneHeaderView.iconButton("chevron.up")
    private let newerButton = PaneHeaderView.iconButton("chevron.down")
    private let closeButton = PaneHeaderView.iconButton("xmark")

    init(controller: TerminalSearchController) {
        self.controller = controller
        super.init(frame: .zero)
        setUp()
        // 加進容器到第一次排版之間，frame 會變成 autoresizing 約束；寬度為 0 會和內容的最小寬度衝突。
        setFrameSize(NSSize(width: Self.preferredWidth, height: fittingSize.height))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 不支援") }

    func update(with state: TerminalSearchState) {
        // 輸入框的字正規化後與狀態相同就不改寫，避免打字時游標跳動、貼上的換行被換掉。
        // 輸入法組字中 stringValue 已含組字文字、但 controlTextDidChange 還沒觸發，和狀態必然不同；
        // 這時改寫會提前確認組字並送出半成品搜尋，所以只更新計數與按鈕。
        if !isComposing, TerminalSearchState.normalizedNeedle(inputField.stringValue) != state.needle {
            inputField.stringValue = state.needle
        }
        counterLabel.stringValue = state.counterText
        olderButton.isEnabled = state.canGoOlder
        newerButton.isEnabled = state.canGoNewer
    }

    private var isComposing: Bool {
        (inputField.currentEditor() as? NSTextView)?.hasMarkedText() == true
    }

    func focusField() {
        guard window?.makeFirstResponder(inputField) == true else { return }
        inputField.currentEditor()?.selectAll(nil)
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        controller.needleDidChange(inputField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            if modifierFlags().contains(.shift) { controller.previous() } else { controller.next() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if inputField.stringValue.isEmpty {
                controller.requestEnd()
            } else {
                onRequestTerminalFocus?()
            }
            return true
        default:
            return false
        }
    }

    // MARK: 外觀

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    /// layer 的 CGColor 不會跟著淺色／深色自己更新，要在目前外觀下重新解析。
    private func applyLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    // MARK: 建構

    private func setUp() {
        wantsLayer = true
        layer?.cornerRadius = PaneCard.cornerRadius
        layer?.borderWidth = 1
        applyLayerColors()

        inputField.placeholderString = "搜尋"
        inputField.font = Typography.text
        inputField.isBordered = false
        inputField.drawsBackground = false
        inputField.focusRingType = .none
        inputField.lineBreakMode = .byClipping
        inputField.cell?.usesSingleLineMode = true
        inputField.delegate = self
        inputField.onBecomeFirstResponder = { [weak self] in self?.onFieldFocus?() }
        inputField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        inputField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        counterLabel.setContentHuggingPriority(.required, for: .horizontal)
        counterLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        configure(olderButton, tooltip: "尋找下一個：往上（⌘G）", label: "往上找", action: #selector(findOlder))
        configure(newerButton, tooltip: "尋找上一個：往下（⇧⌘G）", label: "往下找", action: #selector(findNewer))
        configure(closeButton, tooltip: "結束搜尋（Esc）", label: "結束搜尋", action: #selector(endSearch))

        let stack = NSStackView(views: [inputField, counterLabel, olderButton, newerButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Spacing.tight
        stack.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: Spacing.gutter, bottom: Spacing.tight, right: Spacing.small)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func configure(_ button: NSButton, tooltip: String, label: String, action: Selector) {
        button.toolTip = tooltip
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @objc private func findOlder() { controller.next() }
    @objc private func findNewer() { controller.previous() }
    @objc private func endSearch() { controller.requestEnd() }
}
