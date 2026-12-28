import AppKit

/// 輸入框的文字區：自繪 placeholder，並接管 ⌘↩ 與 Esc。
/// ⌘↩ 在選單的「在瀏覽器開啟」之前先被攔下來；Esc 預設會變成 `complete(_:)`，兩條路都導向 `onCancel`。
@MainActor
final class IssueComposerTextView: NSTextView {
    var placeholder = "" { didSet { needsDisplay = true } }
    var wrapsPlaceholder = false
    var showsPlaceholder = true { didSet { if showsPlaceholder != oldValue { needsDisplay = true } } }
    var onCommandReturn: (() -> Void)?
    var onCancel: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard isReturn, flags == .command, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        // 注音組字中不送出還沒確定的字；仍要吃掉這個鍵，不然會接著觸發選單的「在瀏覽器開啟」。
        if !hasMarkedText() { onCommandReturn?() }
        return true
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func complete(_ sender: Any?) { onCancel?() }

    private var placeholderAttributes: [NSAttributedString.Key: Any] {
        [.font: font ?? NSFont.systemFont(ofSize: ReadingType.bodySize),
         .foregroundColor: NSColor.placeholderTextColor]
    }

    private var placeholderIndent: CGFloat {
        textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0)
    }

    func placeholderHeight(forWidth width: CGFloat) -> CGFloat {
        guard wrapsPlaceholder, width > 2 * placeholderIndent else { return 0 }
        return ceil(placeholder.boundingRect(
            with: NSSize(width: width - 2 * placeholderIndent, height: .greatestFiniteMagnitude),
            options: .usesLineFragmentOrigin, attributes: placeholderAttributes).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder, string.isEmpty, !placeholder.isEmpty else { return }
        let origin = NSPoint(x: placeholderIndent, y: textContainerInset.height)
        let width = bounds.width - 2 * origin.x
        if wrapsPlaceholder, width > 0, placeholder.size(withAttributes: placeholderAttributes).width > width {
            let rect = NSRect(origin: origin, size: NSSize(width: width, height: placeholderHeight(forWidth: bounds.width)))
            placeholder.draw(with: rect, options: .usesLineFragmentOrigin, attributes: placeholderAttributes)
        } else {
            placeholder.draw(at: origin, withAttributes: placeholderAttributes)
        }
    }
}

/// 留言與回覆共用的輸入框：多行文字區（3～10 行）、送出／取消按鈕、狀態行與「重試」。
/// 呼叫端只管 `apply(_:canPost:)` 餵狀態、`onSend` 收文字。
@MainActor
final class IssueComposerView: NSView, NSTextViewDelegate {
    enum Kind { case newComment, reply }

    private static let minimumLines: CGFloat = 3
    private static let maximumLines: CGFloat = 10

    let scrollView = NSScrollView()
    let textView = IssueComposerTextView()
    let sendButton: NSButton
    let cancelButton: NSButton?
    let statusLine = NSTextField(labelWithString: "")
    let retryButton = GitLabTextButton(title: "重試", action: nil)

    var onSend: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onTextChange: ((String) -> Void)?

    var text: String {
        get { textView.string }
        set {
            guard textView.string != newValue else { return }
            // 組字中的字不會觸發 textDidChange，草稿只有已確定的部分；寫回的正是這份草稿時不能把組字蓋掉。
            if textView.hasMarkedText() {
                let committed = (textView.string as NSString).replacingCharacters(in: textView.markedRange(), with: "")
                if committed == newValue { return }
            }
            textView.string = newValue
            // 還原紀錄記的是舊內容的位置，照著還原會超出範圍而當掉。
            undoHistory.removeAllActions()
            textView.setSelectedRange(NSRange(location: (newValue as NSString).length, length: 0))
            textDidChangeInternally()
        }
    }

    private let kind: Kind
    private let source: IssueSource
    /// 留言框自己的還原紀錄：不和視窗共用，焦點在別處時按 ⌘Z 才不會改到寫到一半的留言。
    private let undoHistory = UndoManager()
    private let heightConstraint: NSLayoutConstraint
    private var state = IssuePostState.idle
    private var canPost = true

    init(kind: Kind, source: IssueSource) {
        self.kind = kind
        self.source = source
        let sendTitle = kind == .newComment ? "留言" : "回覆"
        sendButton = NSButton(title: sendTitle, target: nil, action: nil)
        cancelButton = kind == .reply ? NSButton(title: "取消", target: nil, action: nil) : nil
        heightConstraint = scrollView.heightAnchor.constraint(equalToConstant: 0)
        super.init(frame: .zero)
        configureTextView()
        configureViews()
        updateHeight()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("IssueComposerView 不支援從 Interface Builder 建立")
    }

    func apply(_ state: IssuePostState, canPost: Bool) {
        self.state = state
        self.canPost = canPost
        refresh()
    }

    func focus() {
        window?.makeFirstResponder(textView)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undoHistory }

    func textDidChange(_ notification: Notification) {
        textDidChangeInternally()
        onTextChange?(text)
    }

    override func layout() {
        super.layout()
        updateHeight()
    }

    private var lineHeight: CGFloat {
        textView.layoutManager?.defaultLineHeight(for: textView.font ?? NSFont.systemFont(ofSize: ReadingType.bodySize)) ?? 16
    }

    private func configureTextView() {
        textView.font = NSFont.systemFont(ofSize: ReadingType.bodySize)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: Spacing.tight, height: Spacing.tight)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.placeholder = kind == .newComment ? "寫留言…（可用 Markdown，⌘↩ 送出）" : "回覆這個討論串…（⌘↩ 送出）"
        textView.setAccessibilityLabel(kind == .newComment ? "新增留言" : "回覆")
        textView.onCommandReturn = { [weak self] in self?.send() }
        textView.onCancel = { [weak self] in self?.onCancel?() }
    }

    private func configureViews() {
        scrollView.documentView = textView
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        heightConstraint.isActive = true

        statusLine.font = Typography.text
        statusLine.textColor = .secondaryLabelColor
        statusLine.lineBreakMode = .byWordWrapping
        statusLine.maximumNumberOfLines = 0
        statusLine.isSelectable = true
        statusLine.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        retryButton.target = self
        retryButton.action = #selector(retry(_:))
        let statusRow = NSStackView(views: [statusLine, retryButton])
        statusRow.spacing = Spacing.small

        for button in [sendButton, cancelButton].compactMap({ $0 }) {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
        }
        sendButton.action = #selector(sendClicked(_:))
        sendButton.keyEquivalent = ""
        cancelButton?.action = #selector(cancelClicked(_:))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        let buttonRow = NSStackView(views: [spacer, cancelButton, sendButton].compactMap { $0 })
        buttonRow.spacing = Spacing.small

        let stack = NSStackView(views: [scrollView, statusRow, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = Spacing.small
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    private func textDidChangeInternally() {
        updateHeight()
        refresh()
        textView.needsDisplay = true
    }

    /// 高度依內容在 3～10 行之間，超過 10 行就在框內捲動。
    private func updateHeight() {
        let inset = textView.textContainerInset.height * 2
        var content = lineHeight
        if let manager = textView.layoutManager, let container = textView.textContainer {
            manager.ensureLayout(for: container)
            content = max(content, manager.usedRect(for: container).height)
        }
        let minimum = lineHeight * Self.minimumLines + inset
        let maximum = lineHeight * Self.maximumLines + inset
        let height = min(max(content + inset, minimum), maximum)
        if abs(heightConstraint.constant - height) > 0.5 {
            heightConstraint.constant = height
            // 限制式改動不保證已掛進視窗的版面立刻失效，明確標記，讓下一次 layoutSubtreeIfNeeded 一定套用新高度
            needsLayout = true
            invalidateIntrinsicContentSize()
        }
    }

    private func refresh() {
        let isSending = state == .sending
        textView.isEditable = !isSending
        cancelButton?.isEnabled = !isSending
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        sendButton.isEnabled = !isSending && canPost && hasText
        let idleTitle = kind == .newComment ? "留言" : "回覆"
        sendButton.title = isSending ? "送出中…" : idleTitle

        var message: String?
        var retryShown = false
        switch state {
        case .failed(let error):
            message = error.postFailureMessage(for: source)
            retryShown = true
        case .uncertain:
            message = GitLabError.postOutcomeUnknown.postFailureMessage(for: source)
        case .idle, .sending:
            break
        }
        statusLine.stringValue = message ?? ""
        statusLine.isHidden = message == nil
        retryButton.isHidden = !retryShown
        retryButton.isEnabled = hasText && canPost
    }

    private func send() {
        guard sendButton.isEnabled else { return }
        onSend?(text)
    }

    @objc private func sendClicked(_ sender: Any?) { send() }
    @objc private func cancelClicked(_ sender: Any?) { onCancel?() }
    @objc private func retry(_ sender: Any?) { onSend?(text) }
}
