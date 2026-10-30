import AppKit

/// 意見清單 popover 的內容：每則一列，顯示 `路徑:行號`、狀態與意見前兩行；點一列跳到那一行，列尾有 `編輯`、`刪除`。
/// 有附上的檢查失敗時，最上面多一列「✕ 檢查失敗：{名稱}」與「移除」（與簡報面板的勾選框是同一個旗標，spec 8.5）。
@MainActor
final class ReviewCommentList: NSViewController {
    enum State: Equatable {
        /// 位置還對得上。
        case current
        /// 錨定的行號在目前的 diff 裡已經不是留言時的程式碼。
        case moved
        /// 檔案已經不在任務的修改裡。
        case fileGone

        var text: String? {
            switch self {
            case .current: nil
            case .moved: "位置已變動"
            case .fileGone: "檔案已無修改"
            }
        }
    }

    struct Entry: Equatable {
        let comment: ReviewComment
        let state: State
    }

    /// 刪除後由外層換成新的清單。
    private(set) var entries: [Entry]
    /// 附上的檢查失敗名稱；nil 表示沒有那一列。
    private(set) var checkFailureName: String?

    let onReveal: (ReviewComment) -> Void
    private let onRemoveCheckFailure: () -> Void
    private let onEdit: (ReviewComment) -> Void
    private let onDelete: (ReviewComment) -> Void
    private let rowsStack = NSStackView()

    private static let width: CGFloat = 380
    private static let maximumHeight: CGFloat = 320

    init(entries: [Entry], checkFailureName: String? = nil, onRemoveCheckFailure: @escaping () -> Void = {},
         onReveal: @escaping (ReviewComment) -> Void,
         onEdit: @escaping (ReviewComment) -> Void, onDelete: @escaping (ReviewComment) -> Void) {
        self.entries = entries
        self.checkFailureName = checkFailureName
        self.onRemoveCheckFailure = onRemoveCheckFailure
        self.onReveal = onReveal
        self.onEdit = onEdit
        self.onDelete = onDelete
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReviewCommentList 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.spacing = 0
        let scroll = VerticalScrollView(content: rowsStack)
        scroll.prefersContentHeight()
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: Self.width),
            scroll.heightAnchor.constraint(lessThanOrEqualToConstant: Self.maximumHeight),
        ])
        view = scroll
        reloadRows()
    }

    func update(entries: [Entry], checkFailureName: String?) {
        self.entries = entries
        self.checkFailureName = checkFailureName
        if isViewLoaded { reloadRows() }
    }

    private func reloadRows() {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let checkFailureName {
            rowsStack.addArrangedSubview(CheckFailureRowView(name: checkFailureName) { [weak self] in
                self?.onRemoveCheckFailure()
            })
        }
        for (index, entry) in entries.enumerated() {
            if index > 0 || checkFailureName != nil {
                let rule = NSBox()
                rule.boxType = .separator
                rowsStack.addArrangedSubview(rule)
            }
            let comment = entry.comment
            rowsStack.addArrangedSubview(ReviewCommentRowView(
                entry: entry,
                onReveal: { [weak self] in self?.onReveal(comment) },
                onEdit: { [weak self] in self?.onEdit(comment) },
                onDelete: { [weak self] in self?.onDelete(comment) }))
        }
        // `.width` 對齊只讓各列等寬，不保證貼滿清單。
        for row in rowsStack.arrangedSubviews {
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: rowsStack.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: rowsStack.trailingAnchor),
            ])
        }
        // popover 依 preferredContentSize 決定大小；刪除後列數變了要跟著改。
        preferredContentSize = view.fittingSize
    }
}

/// 附上的檢查失敗：符號與顏色沿用 `TaskCheckSummary` 的失敗類別（只有符號與彩色文字，不加色塊）。
@MainActor
private final class CheckFailureRowView: NSView {
    private let onRemove: () -> Void
    private let symbol = NSImageView()

    init(name: String, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        super.init(frame: .zero)
        symbol.image = TaskCheckSummary.symbolImage(for: .failed)
        let label = NSTextField(labelWithString: "檢查失敗：\(name)")
        label.font = Typography.text
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let removeButton = NSButton(title: "移除", target: self, action: #selector(remove))
        removeButton.bezelStyle = .rounded
        removeButton.controlSize = .small
        removeButton.font = Typography.text
        removeButton.setAccessibilityLabel("移除檢查失敗")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [symbol, label, spacer, removeButton])
        row.spacing = Spacing.small
        row.edgeInsets = NSEdgeInsets(top: Spacing.small, left: Spacing.gutter, bottom: Spacing.small, right: Spacing.gutter)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updateSymbolColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CheckFailureRowView 不支援從 Interface Builder 建立")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSymbolColor()
    }

    private func updateSymbolColor() {
        symbol.contentTintColor = TaskCheckSummary.color(for: .failed, isStale: false, in: effectiveAppearance)
    }

    @objc private func remove() { onRemove() }
}

/// 清單的一列。點按鈕以外的地方都算點這一列（跳到那一行）。
@MainActor
private final class ReviewCommentRowView: NSView {
    private let onReveal: () -> Void
    private let onEdit: () -> Void
    private let onDelete: () -> Void

    init(entry: ReviewCommentList.Entry, onReveal: @escaping () -> Void,
         onEdit: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.onReveal = onReveal
        self.onEdit = onEdit
        self.onDelete = onDelete
        super.init(frame: .zero)

        let comment = entry.comment
        let location = Typography.dataLabel(Self.location(of: comment), color: .labelColor)
        location.lineBreakMode = .byTruncatingHead
        location.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let state = NSTextField(labelWithString: entry.state.text ?? "")
        state.font = Typography.text
        state.textColor = .secondaryLabelColor
        state.isHidden = entry.state.text == nil
        let editButton = NSButton(title: "編輯", target: self, action: #selector(editComment))
        let deleteButton = NSButton(title: "刪除", target: self, action: #selector(deleteComment))
        for button in [editButton, deleteButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        // 路徑與狀態貼著左邊，多出來的寬度給中間的空白。
        location.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [location, state, spacer, editButton, deleteButton])
        header.spacing = Spacing.small

        let body = NSTextField(wrappingLabelWithString: Self.preview(of: comment.body))
        body.font = Typography.text
        body.maximumNumberOfLines = 2
        body.lineBreakMode = .byTruncatingTail
        body.cell?.truncatesLastVisibleLine = true
        body.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [header, body])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = Spacing.tight
        stack.edgeInsets = NSEdgeInsets(top: Spacing.small, left: Spacing.gutter, bottom: Spacing.small, right: Spacing.gutter)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // `.width` 對齊只讓各列等寬，不保證貼滿；內文要靠左，所以每列明確貼齊左右內距。
        for row in [header, body] {
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: Spacing.gutter),
                row.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -Spacing.gutter),
            ])
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel([Self.location(of: comment), entry.state.text, comment.body].compactMap { $0 }.joined(separator: "，"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReviewCommentRowView 不支援從 Interface Builder 建立")
    }

    /// `路徑:N`、`路徑:N–M`；舊側加上「原本」。
    private static func location(of comment: ReviewComment) -> String {
        "\(comment.path):\(comment.anchor.side == .old ? "原本 " : "")\(comment.anchor.lineText)"
    }

    private static func preview(of body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false).prefix(2).joined(separator: "\n")
    }

    /// 按鈕自己處理點擊，其餘位置都交給這一列。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onReveal()
    }

    override func accessibilityPerformPress() -> Bool {
        onReveal()
        return true
    }

    @objc private func editComment() { onEdit() }
    @objc private func deleteComment() { onDelete() }
}
