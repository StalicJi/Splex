import AppKit

/// 並排／單欄的 diff 檢視器：一列是一組對齊的行，整行底色、灰色補齊塊與行號都畫在列上，左右天然同步捲動。
///
/// Changes 分頁與 Commit 分頁的內嵌 diff 共用。並排或單欄的選擇記在 UserDefaults，所有檢視器一致。
@MainActor
final class GitDiffView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    enum Mode: String {
        case sideBySide, unified
    }

    static let rowHeight: CGFloat = 18
    private static let modeDefaultsKey = "SplexGitDiffMode"
    private static let numberColumnWidth: CGFloat = 52
    private static let textInset: CGFloat = 8

    /// ⌘C 寫入的剪貼簿；測試時換成獨立的剪貼簿，不影響使用者的系統剪貼簿。
    var pasteboard: NSPasteboard {
        get { table.pasteboard }
        set { table.pasteboard = newValue }
    }

    /// 切換並排／單欄時通知，讓工具列更新按鈕狀態。
    var onModeChange: ((Mode) -> Void)?

    var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: GitDiffView.modeDefaultsKey) ?? "")
        ?? .sideBySide {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeDefaultsKey)
            rebuildRows()
            onModeChange?(mode)
        }
    }

    private let scrollView = PassthroughScrollView()
    private let table = GitDiffTableView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var diff: GitDiff?
    private var rows: [GitDiffRow] = []
    /// 依副檔名決定的語言；nil 表示不上色。
    private var language: GitSyntaxLanguage?

    /// 內容改變（載入 diff 或顯示說明文字）時通知，Commit 分頁的內嵌 diff 依此調整高度。
    var onContentChange: (() -> Void)?

    /// 把所有列攤開需要的高度；只有說明文字時是一行文字的高度。
    var contentHeight: CGFloat {
        rows.isEmpty ? 32 : CGFloat(rows.count) * Self.rowHeight + (scrollView.hasHorizontalScroller ? 16 : 0)
    }
    /// 最長一行的字數，決定文字欄寬。
    private var longestLine = 0

    private enum Column: String {
        case oldNumber, oldText, newNumber, newText, text
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.gridStyleMask = []
        table.backgroundColor = .textBackgroundColor
        if #available(macOS 11.0, *) { table.style = .plain }
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("差異")
        table.copyText = { [weak self] selection in self?.text(of: selection) ?? "" }

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = Typography.text
        messageLabel.isHidden = true
        for subview in [scrollView, messageLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            messageLabel.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.small),
            messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.gutter),
            messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.gutter),
        ])
        rebuildColumns()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitDiffView 不支援從 Interface Builder 建立")
    }

    // MARK: - 內容

    /// `path` 用來決定語法上色的語言。
    func show(_ diff: GitDiff, path: String? = nil) {
        self.diff = diff
        language = path.flatMap(GitSyntaxLanguage.forPath)
        if diff.isBinary {
            showMessage("二進位檔案，不顯示差異。")
            return
        }
        if diff.lines.allSatisfy({ $0.kind == .fileHeader }) {
            showMessage("沒有內容差異（可能只變更了檔案權限）。")
            return
        }
        messageLabel.stringValue = diff.isTruncated ? "diff 過大，已截斷，只顯示前段。" : ""
        messageLabel.isHidden = !diff.isTruncated
        rebuildRows()
    }

    /// 讀取中、沒有內容或錯誤時的說明文字。
    func showMessage(_ message: String) {
        rows = []
        table.reloadData()
        messageLabel.stringValue = message
        messageLabel.isHidden = message.isEmpty
        onContentChange?()
    }

    private func rebuildRows() {
        guard let diff, !diff.isBinary else { return }
        rows = mode == .sideBySide ? GitDiffLayout.sideBySide(diff) : GitDiffLayout.unified(diff)
        longestLine = rows.map { max($0.old?.text.count ?? 0, $0.new?.text.count ?? 0, hunkText($0).count) }.max() ?? 0
        rebuildColumns()
        table.reloadData()
        table.scrollRowToVisible(0)
        onContentChange?()
    }

    // MARK: - 上一個／下一個修改

    func goToNextChange() {
        let top = topVisibleRow
        if let target = rows.indices.first(where: { $0 > top && rows[$0].isHunkHeader }) { scroll(toRow: target) }
    }

    func goToPreviousChange() {
        let top = topVisibleRow
        if let target = rows.indices.last(where: { $0 < top && rows[$0].isHunkHeader }) { scroll(toRow: target) }
    }

    private var topVisibleRow: Int {
        table.rows(in: scrollView.contentView.documentVisibleRect).location
    }

    /// 把 hunk 標頭捲到最上面，保留目前的水平位置。
    private func scroll(toRow row: Int) {
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: table.rect(ofRow: row).minY))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - 欄位

    private var columns: [Column] {
        mode == .sideBySide ? [.oldNumber, .oldText, .newNumber, .newText] : [.oldNumber, .newNumber, .text]
    }

    private func rebuildColumns() {
        table.tableColumns.forEach(table.removeTableColumn)
        for column in columns {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.width = column == .oldNumber || column == .newNumber ? Self.numberColumnWidth : 400
            tableColumn.resizingMask = []
            table.addTableColumn(tableColumn)
        }
        updateTextColumnWidths()
    }

    override func layout() {
        super.layout()
        updateTextColumnWidths()
    }

    /// 並排時左右各佔一半，太長的行直接截掉（跟 Fork 一樣，兩側才能同時看到）；
    /// 單欄時取最長一行與可用寬度的較大值，長行時整個表格水平捲動。
    private func updateTextColumnWidths() {
        scrollView.hasHorizontalScroller = mode == .unified
        let textColumns = columns.filter { $0 == .oldText || $0 == .newText || $0 == .text }
        let numbers = CGFloat(columns.count - textColumns.count) * Self.numberColumnWidth
        let available = max(scrollView.contentSize.width - numbers, 200) / CGFloat(textColumns.count)
        let needed = CGFloat(longestLine) * GitStyle.codeCharacterWidth + Self.textInset * 2
        let width = (mode == .sideBySide ? available : max(available, needed)).rounded(.down)
        for column in textColumns {
            if let tableColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue)),
               abs(tableColumn.width - width) > 0.5 {
                tableColumn.width = width
            }
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let identifier = tableColumn?.identifier, let column = Column(rawValue: identifier.rawValue) else {
            return nil
        }
        let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? GitDiffCellView) ?? {
            let cell = GitDiffCellView()
            cell.identifier = identifier
            return cell
        }()
        cell.configure(content(of: rows[row], column: column), language: language)
        return cell
    }

    private func content(of row: GitDiffRow, column: Column) -> GitDiffCellView.Content {
        if row.isHunkHeader {
            let isText = column == .oldText || column == .newText || column == .text
            return GitDiffCellView.Content(text: isText ? hunkText(row) : "", style: .hunk, isNumber: !isText)
        }
        // 並排時兩側各自上色（一側為空時是補齊塊）；單欄時整列依新增或刪除上色。
        let isContext = row.kind == .context
        let oldStyle: GitDiffCellView.Style = isContext ? .context : (row.old == nil ? .filler : .deleted)
        let newStyle: GitDiffCellView.Style = isContext ? .context : (row.new == nil ? .filler : .added)
        let unifiedStyle: GitDiffCellView.Style = isContext ? .context : (row.new != nil ? .added : .deleted)
        let isSideBySide = mode == .sideBySide
        switch column {
        case .oldNumber:
            return .number(row.old?.number, style: isSideBySide ? oldStyle : unifiedStyle)
        case .newNumber:
            return .number(row.new?.number, style: isSideBySide ? newStyle : unifiedStyle)
        case .oldText:
            return GitDiffCellView.Content(text: row.old?.text ?? "", style: oldStyle, isNumber: false)
        case .newText:
            return GitDiffCellView.Content(text: row.new?.text ?? "", style: newStyle, isNumber: false)
        case .text:
            return GitDiffCellView.Content(text: row.new?.text ?? row.old?.text ?? "", style: unifiedStyle, isNumber: false)
        }
    }

    private func hunkText(_ row: GitDiffRow) -> String {
        if case .hunkHeader(let header) = row.kind { return header }
        return ""
    }

    /// ⌘C：選取列的內容，一列一行；並排模式取新側，沒有新側（刪除）時取舊側；hunk 標頭不複製。
    private func text(of selection: IndexSet) -> String {
        selection.compactMap { index -> String? in
            let row = rows[index]
            return row.isHunkHeader ? nil : (row.new?.text ?? row.old?.text)
        }.joined(separator: "\n")
    }
}

/// 內容沒有超出高度時，把垂直捲動交給外層：Commit 分頁捲動整頁時不會卡在內嵌的 diff 上。
@MainActor
private final class PassthroughScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let contentHeight = documentView?.frame.height ?? 0
        let isVertical = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        if isVertical, contentHeight <= contentSize.height, let next = nextResponder {
            next.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// 支援 ⌘C 複製選取列的表格。
@MainActor
private final class GitDiffTableView: NSTableView {
    var copyText: ((IndexSet) -> String)?
    var pasteboard = NSPasteboard.general

    @objc func copy(_ sender: Any?) {
        guard !selectedRowIndexes.isEmpty, let text = copyText?(selectedRowIndexes) else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// diff 的一格：整格底色加一行等寬字。未修改的行不畫底色，選取列時看得到系統的選取色。
@MainActor
final class GitDiffCellView: NSView {
    enum Style {
        case context, added, deleted, filler, hunk
    }

    struct Content {
        let text: String
        let style: Style
        let isNumber: Bool

        static func number(_ number: Int?, style: Style) -> Content {
            Content(text: number.map(String.init) ?? "", style: style, isNumber: true)
        }
    }

    private var content = Content(text: "", style: .context, isNumber: false)
    private var language: GitSyntaxLanguage?

    func configure(_ content: Content, language: GitSyntaxLanguage?) {
        self.content = content
        self.language = language
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if let fill = background {
            fill.setFill()
            bounds.fill()
        }
        guard !content.text.isEmpty else { return }
        // macOS 14 起 View 預設不裁切，太長的行會畫到隔壁欄；明確限制在這一格裡（target 為 macOS 13，不用 clipsToBounds）。
        NSBezierPath(rect: bounds).setClip()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: content.isNumber ? GitStyle.lineNumber : GitStyle.code,
            .foregroundColor: content.isNumber || content.style == .hunk ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        let text = NSMutableAttributedString(string: content.text, attributes: attributes)
        if let language, !content.isNumber, content.style != .hunk {
            for token in GitSyntaxHighlighter.tokens(in: content.text, language: language) {
                let range = NSRange(location: token.range.lowerBound, length: token.range.count)
                text.addAttribute(.foregroundColor, value: GitStyle.syntaxColor(token.kind), range: range)
            }
        }
        let size = text.size()
        let x = content.isNumber ? bounds.width - size.width - 8 : 8
        text.draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2))
    }

    private var background: NSColor? {
        switch content.style {
        case .context: content.isNumber ? NSColor.secondaryLabelColor.withAlphaComponent(0.06) : nil
        case .added: NSColor.systemGreen.withAlphaComponent(content.isNumber ? 0.3 : 0.2)
        case .deleted: NSColor.systemRed.withAlphaComponent(content.isNumber ? 0.3 : 0.2)
        case .filler: NSColor.secondaryLabelColor.withAlphaComponent(0.12)
        case .hunk: NSColor.systemBlue.withAlphaComponent(0.1)
        }
    }
}
