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

/// 終端機捲動緩衝搜尋列，放在標題列 Tab 列的右端：只負責把使用者操作轉給 controller，並顯示 controller 回推的狀態。
///
/// 整個視窗只有一條，用 `bind(to:)` 跟著作用中窗格換綁定；搜尋狀態留在各窗格的 controller，
/// 換回原本的窗格時照原樣顯示。綁定的窗格沒在搜尋時隱藏。
@MainActor
final class TerminalSearchBar: NSView, NSTextFieldDelegate, TerminalSearchPresenting, NSUserInterfaceValidations {
    static let preferredWidth: CGFloat = 320
    /// 視窗太窄時最多縮到這個寬度，只縮輸入框。
    static let minimumWidth: CGFloat = 200
    static let height: CGFloat = TabStripView.height

    /// 比外框的 12pt 大一級，與系統工具列搜尋框的字級一致；標題列上 12pt 太小不好讀。
    private static let fieldFont = NSFont.systemFont(ofSize: 13)
    private static let counterFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    /// 預設讀目前事件的修飾鍵；NSApp.currentEvent 無法偽造，測試改注入。
    var modifierFlags: () -> NSEvent.ModifierFlags = { NSApp.currentEvent?.modifierFlags ?? [] }

    var searchField: NSTextField { inputField }
    var counterText: String { counterLabel.stringValue }
    var isOlderEnabled: Bool { olderButton.isEnabled }
    var isNewerEnabled: Bool { newerButton.isEnabled }
    /// 目前綁定的窗格；nil 表示沒有可搜尋的作用中窗格（例如終端機被 Git 歷史蓋住）。
    private(set) var target: TerminalSearchTarget?

    private let inputField = SearchInputField()
    private let counterLabel = NSTextField(labelWithString: "")
    private let olderButton = TerminalSearchBar.iconButton("chevron.up")
    private let newerButton = TerminalSearchBar.iconButton("chevron.down")
    private let closeButton = TerminalSearchBar.iconButton("xmark")

    init() {
        super.init(frame: .zero)
        setUp()
        isHidden = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applyLayerColors),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 不支援") }

    /// 換成服務另一個窗格，顯示它目前的搜尋狀態。同一個窗格重複綁定只會重新同步狀態。
    func bind(to newTarget: TerminalSearchTarget?) {
        if newTarget?.controller !== target?.controller {
            // 焦點在搜尋框時換了窗格：交還給視窗，由上層把焦點給新的作用中終端機，
            // 不讓接下來打的字跑進另一個窗格的搜尋。
            if isFocusInside { window?.makeFirstResponder(nil) }
            if target?.controller.presenter === self { target?.controller.presenter = nil }
            newTarget?.controller.presenter = self
        }
        target = newTarget
        if let state = newTarget?.controller.state {
            showSearch(state)
        } else {
            if isFocusInside { window?.makeFirstResponder(nil) }
            isHidden = true
        }
    }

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

    /// 編輯中的 first responder 是 field editor，它是輸入框的子 View，所以用 isDescendant 判斷。
    private var isFocusInside: Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false
    }

    func focusField() {
        guard window?.makeFirstResponder(inputField) == true else { return }
        inputField.currentEditor()?.selectAll(nil)
    }

    private func returnFocusToTerminal() {
        guard let terminal = target?.terminalFocusView else { return }
        window?.makeFirstResponder(terminal)
    }

    // MARK: TerminalSearchPresenting

    func showSearch(_ state: TerminalSearchState) {
        update(with: state)
        isHidden = false
    }

    func focusSearchField() {
        focusField()
    }

    func hideSearch() {
        guard !isHidden else { return }
        // 焦點原本在搜尋列裡才還給終端機；在別處（例如 Sidebar）就不搶。
        if isFocusInside { returnFocusToTerminal() }
        isHidden = true
    }

    // MARK: 選單指令

    // 搜尋列在標題列，不在終端機的 responder chain 上；焦點在搜尋框時，
    // 選單的搜尋指令（編輯 > 尋找）與它們的啟用判斷都轉給綁定窗格的終端機。

    @objc func startSearch(_ sender: Any?) { forward(#selector(startSearch(_:)), sender) }
    @objc func findNext(_ sender: Any?) { forward(#selector(findNext(_:)), sender) }
    @objc func findPrevious(_ sender: Any?) { forward(#selector(findPrevious(_:)), sender) }
    @objc func searchSelection(_ sender: Any?) { forward(#selector(searchSelection(_:)), sender) }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        (target?.commandResponder as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? false
    }

    private func forward(_ action: Selector, _ sender: Any?) {
        _ = target?.commandResponder.tryToPerform(action, with: sender)
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        target?.controller.needleDidChange(inputField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            if modifierFlags().contains(.shift) { findNewer() } else { findOlder() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // 有字時按 Esc：把焦點還給終端機，搜尋列保留；沒字時結束搜尋。
            if inputField.stringValue.isEmpty {
                endSearch()
            } else {
                returnFocusToTerminal()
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyLayerColors()
    }

    /// layer 的 CGColor 不會跟著淺色／深色自己更新，要在目前外觀下重新解析。
    @objc private func applyLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Chrome.titlebar.cgColor
            layer?.borderColor = Chrome.hairline(increasesContrast: chromeIncreasesContrast).cgColor
        }
    }

    // MARK: 建構

    private func setUp() {
        wantsLayer = true
        layer?.cornerRadius = PaneCard.cornerRadius
        layer?.borderWidth = 1
        applyLayerColors()

        inputField.placeholderString = "搜尋"
        inputField.font = Self.fieldFont
        inputField.isBordered = false
        inputField.drawsBackground = false
        inputField.focusRingType = .none
        inputField.lineBreakMode = .byClipping
        inputField.cell?.usesSingleLineMode = true
        inputField.delegate = self
        inputField.onBecomeFirstResponder = { [weak self] in self?.target?.onFieldFocus() }
        inputField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        inputField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        counterLabel.font = Self.counterFont
        counterLabel.textColor = .secondaryLabelColor
        counterLabel.setContentHuggingPriority(.required, for: .horizontal)
        counterLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        configure(olderButton, tooltip: "尋找下一個：往上（⌘G）", label: "往上找", action: #selector(findOlder))
        configure(newerButton, tooltip: "尋找上一個：往下（⇧⌘G）", label: "往下找", action: #selector(findNewer))
        configure(closeButton, tooltip: "結束搜尋（Esc）", label: "結束搜尋", action: #selector(endSearch))

        let stack = NSStackView(views: [inputField, counterLabel, olderButton, newerButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Spacing.tight
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.gutter, bottom: 0, right: Spacing.tight)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // 偏好寬度的優先度略高於 Tab 列捲動區的寬度，視窗變窄時 Tab 先開始捲動，搜尋列最後才縮。
        let preferredWidth = widthAnchor.constraint(equalToConstant: Self.preferredWidth)
        preferredWidth.priority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultHigh.rawValue + 1)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            preferredWidth,
            widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumWidth),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private static func iconButton(_ symbol: String) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
            target: nil, action: nil)
        button.isBordered = false
        button.imageScaling = .scaleProportionallyDown
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        button.contentTintColor = .secondaryLabelColor
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    private func configure(_ button: NSButton, tooltip: String, label: String, action: Selector) {
        button.toolTip = tooltip
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @objc private func findOlder() { target?.controller.next() }
    @objc private func findNewer() { target?.controller.previous() }
    @objc private func endSearch() { target?.controller.requestEnd() }
}
