import AppKit

/// 編輯單則審閱意見的 popover 內容：上方一行標題（`路徑 第 N 行`），下方多行文字框，`儲存`（⌘↩）與 `取消`（Esc）。
///
/// 內容去掉頭尾空白與換行後是空的就不能儲存（按鈕停用，`save()` 也不呼叫 `onSave`）。
@MainActor
final class ReviewCommentEditor: NSViewController, NSTextViewDelegate {
    /// 按 `取消` 時通知外層關閉 popover。
    var onCancel: (() -> Void)?

    private let onSave: (String) -> Void
    private let scrollView = NSTextView.scrollableTextView()
    private let textView: NSTextView
    private let saveButton = CommandReturnButton(title: "儲存", target: nil, action: nil)

    /// 測試用：文字框的內容。
    var text: String {
        get { textView.string }
        set {
            textView.string = newValue
            updateSaveButton()
        }
    }

    /// `onSave` 收到的是去掉頭尾空白與換行的內容。
    init(title: String, body: String, onSave: @escaping (String) -> Void) {
        textView = scrollView.documentView as! NSTextView
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        self.title = title
        textView.string = body
        updateSaveButton()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReviewCommentEditor 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        let titleLabel = NSTextField(labelWithString: title ?? "")
        titleLabel.font = Typography.textEmphasized
        titleLabel.lineBreakMode = .byTruncatingHead
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        textView.font = Typography.text
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.allowsUndo = true
        textView.delegate = self
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.toolTip = "取消（Esc）"
        saveButton.target = self
        saveButton.action = #selector(saveFromButton)
        saveButton.toolTip = "儲存（⌘↩）"
        for button in [cancelButton, saveButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        let buttons = NSStackView(views: [NSView(), cancelButton, saveButton])
        buttons.spacing = Spacing.small

        let stack = NSStackView(views: [titleLabel, scrollView, buttons])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = Spacing.small
        stack.edgeInsets = NSEdgeInsets(
            top: Spacing.gutter, left: Spacing.gutter, bottom: Spacing.gutter, right: Spacing.gutter)
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 380),
            scrollView.heightAnchor.constraint(equalToConstant: 110),
        ])
        // `.width` 對齊只讓各列等寬，不保證貼滿；標題要靠左，所以每列明確貼齊左右內距。
        for row in stack.arrangedSubviews {
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: Spacing.gutter),
                row.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -Spacing.gutter),
            ])
        }
        view = stack
        preferredContentSize = stack.fittingSize
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(textView)
    }

    func save() {
        let body = trimmedText
        guard !body.isEmpty else { return }
        onSave(body)
    }

    private var trimmedText: String {
        textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateSaveButton() {
        saveButton.isEnabled = !trimmedText.isEmpty
    }

    func textDidChange(_ notification: Notification) {
        updateSaveButton()
    }

    /// popover 不會成為 key window，「取消」按鈕的 Esc 快捷鍵收不到；文字框收到的 Esc 直接走取消，
    /// 不交給 NSPopover（它會當成點外面關閉而留下草稿）。輸入法組字中的 Esc 由輸入法先處理，不會到這裡。
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        cancel()
        return true
    }

    @objc private func saveFromButton() { save() }
    @objc private func cancel() { onCancel?() }

    /// popover 標題：`<路徑> 第 N 行`、`<路徑> 第 N–M 行`；舊側是 `<路徑> 原本第 N 行`。
    static func title(for comment: ReviewComment) -> String {
        "\(comment.path) \(comment.anchor.side == .old ? "原本" : "")第 \(comment.anchor.lineText) 行"
    }
}

extension ReviewCommentAnchor {
    /// `N` 或 `N–M`。
    var lineText: String {
        lines.lowerBound == lines.upperBound ? "\(lines.lowerBound)" : "\(lines.lowerBound)–\(lines.upperBound)"
    }
}

/// 以 ⌘↩ 為快捷鍵的按鈕（`儲存`、`貼到 {agent}`）。
///
/// 刻意不設 `keyEquivalent`：快捷鍵是 Return 的按鈕（即使要求 ⌘）會變成視窗的預設按鈕，畫成藍色，
/// 依 macOS 慣例代表「按 Return 就觸發」；第一回應者不處理 Return 時，沒按 ⌘ 的 Return 也真的會觸發它，
/// App 在背景時快捷鍵還會被暫時拿掉。`NSWindow.performKeyEquivalent` 會走訪所有 View，
/// 所以由這裡自己判斷：只有鍵盤焦點在自己視窗時的 ⌘↩ 才算。快捷鍵寫在 tooltip。
final class CommandReturnButton: NSButton {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 只比對 ⌘⌥⌃⇧；Caps Lock、數字鍵盤等旗標不影響。
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // 焦點在編輯 popover 時，⌘↩ 只能儲存，不能落到主視窗的「貼到 {agent}」。
        guard event.type == .keyDown, event.charactersIgnoringModifiers == "\r", modifiers == .command,
              let window, Self.focusedWindow(for: event) === window, isEnabled, !isHiddenOrHasHiddenAncestor
        else { return false }
        performClick(nil)
        return true
    }

    /// 鍵盤焦點所在的視窗。NSPopover 不會成為 key window：按鍵標記的是主視窗，主視窗的 first responder
    /// 卻是 popover 裡的文字框，所以看 first responder 屬於哪個視窗，不看事件標記的視窗。
    private static func focusedWindow(for event: NSEvent) -> NSWindow? {
        guard let receiving = NSApp.window(withWindowNumber: event.windowNumber) else { return nil }
        return (receiving.firstResponder as? NSView)?.window ?? receiving
    }
}
