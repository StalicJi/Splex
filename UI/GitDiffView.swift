import AppKit

/// 某一列有沒有意見：`current` 是位置還對得上，`stale` 是程式碼已經變動（標記畫成灰色）。
enum GitDiffCommentMarker: Equatable {
    case current, stale
}

/// diff 檢視器的留言接點，由審閱畫面實作；Git 歷史不設定，檢視器就沒有雙擊、右鍵選單與 Return 留言。
@MainActor
protocol GitDiffCommenting: AnyObject {
    /// `row` 只帶要畫標記的那一側（另一側為 nil），回傳的標記就畫在那一側的行號格；`rows` 是整份 diff 的列。
    func commentMarker(for row: GitDiffRow, rows: [GitDiffRow], change: GitFileChange) -> GitDiffCommentMarker?
    /// anchorView／anchorRect：popover 要錨定的位置（被點的列）。
    func requestComment(rows: [GitDiffRow], selection: IndexSet, clickedSide: ReviewCommentAnchor.Side?,
                        change: GitFileChange, anchorView: NSView, anchorRect: NSRect)
}

/// 並排／單欄的 diff 檢視器：一列是一組對齊的行，整行底色、灰色補齊塊與行號都畫在列上，左右天然同步捲動。
///
/// 太長的行用水平位移處理：文字欄維持可用寬度，所有文字欄的文字一起左右平移（觸控板、Shift＋滾輪或下方捲軸），
/// 行號欄固定不動；並排時左右兩側同時平移，才能對照。
///
/// Changes 分頁與 Commit 分頁的內嵌 diff 共用。並排或單欄的選擇記在 UserDefaults，所有檢視器一致。
@MainActor
final class GitDiffView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSMenuItemValidation {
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
    /// 文字欄共用的水平位移；位移範圍是最寬一行超出文字欄的部分。
    private let horizontalScroller = NSScroller()
    private(set) var textOffset: CGFloat = 0
    /// 最寬一行（實際量測，中文算全形寬）加左右內距，決定可以平移多少。
    private var widestTextWidth: CGFloat = 0
    private let table = GitDiffTableView()
    private var scrollerHeightConstraint: NSLayoutConstraint?
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var diff: GitDiff?
    /// 目前版面的列；說明文字時為空。
    private(set) var rows: [GitDiffRow] = []
    /// 依副檔名決定的語言；nil 表示不上色。
    private var language: GitSyntaxLanguage?

    /// 設定後才有雙擊（doubleAction）、右鍵選單「加入意見…」與 Return 留言，行號格也才畫意見標記。
    weak var commenting: GitDiffCommenting? {
        didSet {
            guard commenting !== oldValue else { return }
            table.doubleAction = commenting == nil ? nil : #selector(doubleClicked)
            table.menu = commenting == nil ? nil : commentMenu
            table.onReturn = commenting == nil ? nil : { [weak self] in self?.commentOnSelectionFromKeyboard() }
            reloadCommentMarkers()
        }
    }

    /// 這份 diff 屬於哪個檔案；nil 時不能留言。
    var commentChange: GitFileChange? {
        didSet { if commentChange != oldValue { reloadCommentMarkers() } }
    }

    /// 測試用。
    var tableView: NSTableView { table }

    /// 表格取得焦點時呼叫；「全部」範圍用它把該區段捲進可視範圍。
    var onFocus: (() -> Void)? {
        get { table.onFocus }
        set { table.onFocus = newValue }
    }

    /// 外層把 diff 表格加進 Tab 循環（`KeyViewLoop`）用。
    var keyViewLoopMember: any KeyViewLoopMember { table }

    private lazy var commentMenu: NSMenu = {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "加入意見…", action: #selector(addCommentFromMenu), keyEquivalent: "").target = self
        return menu
    }()

    /// 內容改變（載入 diff 或顯示說明文字）時通知，Commit 分頁的內嵌 diff 依此調整高度。
    var onContentChange: (() -> Void)?

    /// 把所有列攤開需要的高度；只有說明文字時是一行文字的高度。
    var contentHeight: CGFloat {
        rows.isEmpty ? 32 : CGFloat(rows.count) * Self.rowHeight + (horizontalScroller.isHidden ? 0 : Self.scrollerHeight)
    }
    private static let scrollerHeight = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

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
        table.backgroundColor = MainWindowSurface.textPanel
        if #available(macOS 11.0, *) { table.style = .plain }
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("差異")
        table.copyText = { [weak self] selection in self?.text(of: selection) ?? "" }
        table.target = self

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.onHorizontalScroll = { [weak self] delta in self?.scrollText(by: delta) }

        horizontalScroller.scrollerStyle = .legacy
        horizontalScroller.controlSize = .regular
        horizontalScroller.isEnabled = true
        horizontalScroller.target = self
        horizontalScroller.action = #selector(horizontalScrollerMoved)
        horizontalScroller.isHidden = true
        horizontalScroller.setAccessibilityLabel("水平捲動")
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = MainWindowSurface.textPanel

        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = Typography.text
        messageLabel.isHidden = true
        for subview in [scrollView, horizontalScroller, messageLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        // 捲軸隱藏時高度 0，表格貼滿；出現時表格讓出底部。
        scrollerHeightConstraint = horizontalScroller.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: horizontalScroller.topAnchor),
            horizontalScroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            horizontalScroller.trailingAnchor.constraint(equalTo: trailingAnchor),
            horizontalScroller.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollerHeightConstraint!,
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
        widestTextWidth = 0
        textOffset = 0
        updateHorizontalScroller()
        table.reloadData()
        messageLabel.stringValue = message
        messageLabel.isHidden = message.isEmpty
        onContentChange?()
    }

    private func rebuildRows() {
        guard let diff, !diff.isBinary else { return }
        // 先換欄位再換 rows：加欄位時 NSTableView 會立刻替畫面上的列建新欄的格子，用的是表格目前的列數；
        // 這時 rows 必須還是舊內容，否則新 rows 較短（切到並排、換成較小的 diff）時會越界崩潰。
        rebuildColumns()
        rows = mode == .sideBySide ? GitDiffLayout.sideBySide(diff) : GitDiffLayout.unified(diff)
        widestTextWidth = Self.widestTextWidth(in: rows.flatMap { [$0.old?.text, $0.new?.text, hunkText($0)] }) + Self.textInset * 2
        textOffset = 0
        updateHorizontalScroller()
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

    // MARK: - 意見

    func row(ofLine number: Int, side: ReviewCommentAnchor.Side) -> Int? {
        rows.firstIndex { (side == .new ? $0.new : $0.old)?.number == number }
    }

    /// 選取那一行並捲到畫面上（意見清單跳轉用）。
    func scrollToLine(_ number: Int, side: ReviewCommentAnchor.Side) {
        guard let row = row(ofLine: number, side: side) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    /// 雙擊、右鍵選單與 Return 共用；選取範圍只有 hunk 標頭、沒有 `commenting` 或 `commentChange` 時不呼叫。
    func requestComment(selection: IndexSet, clickedSide: ReviewCommentAnchor.Side?) {
        guard let commenting, let commentChange, let anchorRow = firstCommentableRow(in: selection) else { return }
        commenting.requestComment(
            rows: rows, selection: selection, clickedSide: clickedSide, change: commentChange,
            anchorView: table, anchorRect: table.rect(ofRow: anchorRow))
    }

    /// 意見新增、刪除或 diff 重新整理後重畫畫面上的標記，不重新載入表格。
    func reloadCommentMarkers() {
        table.enumerateAvailableRowViews { rowView, row in
            guard rows.indices.contains(row) else { return }
            for index in 0..<rowView.numberOfColumns {
                guard let cell = rowView.view(atColumn: index) as? GitDiffCellView,
                      let column = cell.identifier.flatMap({ Column(rawValue: $0.rawValue) }) else { continue }
                cell.commentMarker = commentMarker(for: rows[row], column: column)
            }
        }
    }

    private func firstCommentableRow(in selection: IndexSet) -> Int? {
        selection.first { rows.indices.contains($0) && !rows[$0].isHunkHeader }
    }

    /// 單欄時沒有「點在哪一側」，交給錨點依選取的列決定。
    private func side(ofColumn index: Int) -> ReviewCommentAnchor.Side? {
        guard mode == .sideBySide, table.tableColumns.indices.contains(index),
              let column = Column(rawValue: table.tableColumns[index].identifier.rawValue) else { return nil }
        switch column {
        case .oldNumber, .oldText: return .old
        case .newNumber, .newText: return .new
        case .text: return nil
        }
    }

    /// 行號格才畫標記；只把這一側交給 `commenting` 判斷，標記才會畫在意見錨定的那一側。
    private func commentMarker(for row: GitDiffRow, column: Column) -> GitDiffCommentMarker? {
        guard let commenting, let commentChange, !row.isHunkHeader else { return nil }
        let oneSided: GitDiffRow
        switch column {
        case .oldNumber:
            guard let old = row.old else { return nil }
            oneSided = GitDiffRow(kind: row.kind, old: old, new: nil)
        case .newNumber:
            guard let new = row.new else { return nil }
            oneSided = GitDiffRow(kind: row.kind, old: nil, new: new)
        case .oldText, .newText, .text:
            return nil
        }
        return commenting.commentMarker(for: oneSided, rows: rows, change: commentChange)
    }

    @objc private func doubleClicked() {
        let row = table.clickedRow
        guard rows.indices.contains(row), !rows[row].isHunkHeader else { return }
        requestComment(selection: IndexSet(integer: row), clickedSide: side(ofColumn: table.clickedColumn))
    }

    /// 鍵盤沒有「點在哪一欄」，交給錨點決定：新版優先，只有刪除行時用舊版。
    private func commentOnSelectionFromKeyboard() {
        requestComment(selection: table.selectedRowIndexes, clickedSide: nil)
    }

    @objc private func addCommentFromMenu() {
        requestComment(selection: table.selectedRowIndexes, clickedSide: side(ofColumn: table.clickedColumn))
    }

    /// 右鍵點在選取範圍外的列時，先改成只選那一列，選單才是對著那一列。
    func menuNeedsUpdate(_ menu: NSMenu) {
        let row = table.clickedRow
        guard rows.indices.contains(row), !table.selectedRowIndexes.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(addCommentFromMenu) else { return true }
        return commenting != nil && commentChange != nil && firstCommentableRow(in: table.selectedRowIndexes) != nil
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

    /// 文字欄平分可用寬度（並排時左右各一半），不讓表格本身變寬；太長的行靠水平位移看。
    private func updateTextColumnWidths() {
        let textColumns = columns.filter { $0 == .oldText || $0 == .newText || $0 == .text }
        let numbers = CGFloat(columns.count - textColumns.count) * Self.numberColumnWidth
        let width = (max(scrollView.contentSize.width - numbers, 200) / CGFloat(textColumns.count)).rounded(.down)
        for column in textColumns {
            if let tableColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue)),
               abs(tableColumn.width - width) > 0.5 {
                tableColumn.width = width
            }
        }
        updateHorizontalScroller()
    }

    // MARK: - 水平位移

    private var textColumnWidth: CGFloat {
        let identifier = NSUserInterfaceItemIdentifier((mode == .sideBySide ? Column.newText : Column.text).rawValue)
        return table.tableColumn(withIdentifier: identifier)?.width ?? 0
    }

    private var maximumTextOffset: CGFloat {
        max(widestTextWidth - textColumnWidth, 0)
    }

    /// 用實際字型量測，中文等全形字約是半形的兩倍寬，用字數估算會不夠寬。
    private static func widestTextWidth(in texts: [String?]) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: GitStyle.code]
        return texts.reduce(0) { widest, text in
            guard let text, !text.isEmpty else { return widest }
            return max(widest, (text as NSString).size(withAttributes: attributes).width)
        }
    }

    /// 水平捲動：`delta` 是捲動事件的差值，往右滑（正值）時文字往右移、位移變小。
    func scrollText(by delta: CGFloat) {
        setTextOffset(textOffset - delta)
    }

    /// 是否有行超出文字欄、需要水平捲動。
    var canScrollHorizontally: Bool { !horizontalScroller.isHidden }

    private func setTextOffset(_ offset: CGFloat) {
        let clamped = min(max(offset, 0), maximumTextOffset)
        guard abs(clamped - textOffset) > 0.1 else { return }
        textOffset = clamped
        table.enumerateAvailableRowViews { rowView, _ in
            for index in 0..<rowView.numberOfColumns {
                (rowView.view(atColumn: index) as? GitDiffCellView)?.textOffset = clamped
            }
        }
        updateHorizontalScroller()
    }

    /// 有行超出文字欄時才顯示捲軸；捲軸位置與比例跟著位移更新。
    private func updateHorizontalScroller() {
        let maximum = maximumTextOffset
        let isNeeded = maximum > 0.5 && !rows.isEmpty
        if textOffset > maximum { setTextOffset(maximum) }
        if horizontalScroller.isHidden == isNeeded {
            horizontalScroller.isHidden = !isNeeded
            scrollerHeightConstraint?.constant = isNeeded ? Self.scrollerHeight : 0
            onContentChange?()
        }
        guard isNeeded else { return }
        horizontalScroller.knobProportion = textColumnWidth / max(widestTextWidth, 1)
        horizontalScroller.doubleValue = Double(textOffset / maximum)
    }

    @objc private func horizontalScrollerMoved() {
        let maximum = maximumTextOffset
        let page = textColumnWidth * 0.8
        switch horizontalScroller.hitPart {
        case .knob, .knobSlot: setTextOffset(CGFloat(horizontalScroller.doubleValue) * maximum)
        case .decrementPage: setTextOffset(textOffset - page)
        case .incrementPage: setTextOffset(textOffset + page)
        default: break
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// hunk 標頭不能選取：鍵盤 ↓↑ 會跳過它，進到 diff 第一次按 ↓ 就選到程式碼，接著按 Return 就能留言；
    /// 複製與留言本來就略過標頭。
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && !rows[row].isHunkHeader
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
        cell.configure(content(of: rows[row], column: column), language: language,
                       commentMarker: commentMarker(for: rows[row], column: column))
        cell.textOffset = textOffset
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

/// 內容沒有超出高度時，把垂直捲動交給外層：「全部」清單捲動整頁時不會卡在內嵌的 diff 上。
/// 水平捲動（觸控板左右滑、Shift＋滾輪）交給 `onHorizontalScroll`，由 diff 檢視器平移文字。
@MainActor
private final class PassthroughScrollView: NSScrollView {
    var onHorizontalScroll: ((CGFloat) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        let contentHeight = documentView?.frame.height ?? 0
        let isVertical = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        if !isVertical, let onHorizontalScroll {
            // 滑鼠滾輪的差值是「行」，換算成點數；觸控板本身就是點數。
            onHorizontalScroll(event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 10))
        } else if isVertical, contentHeight <= contentSize.height, let next = nextResponder {
            next.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// 支援 ⌘C 複製選取列，可以留言時 Return（含數字鍵盤的 Enter）＝「加入意見…」的表格。
@MainActor
private final class GitDiffTableView: NSTableView, KeyViewLoopMember {
    var copyText: ((IndexSet) -> String)?
    var pasteboard = NSPasteboard.general
    weak var keyViewLoop: KeyViewLoop?
    var onFocus: (() -> Void)?

    override var nextValidKeyView: NSView? {
        keyViewLoop?.next(after: self) ?? super.nextValidKeyView
    }

    override var previousValidKeyView: NSView? {
        keyViewLoop?.previous(before: self) ?? super.previousValidKeyView
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }
    /// 只有可以留言時才設定；nil 時 Return 照原本交給 NSTableView（Git 歷史）。
    var onReturn: (() -> Void)?

    private static let returnKeyCodes: Set<UInt16> = [36, 76]

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let onReturn, Self.returnKeyCodes.contains(event.keyCode), modifiers.isEmpty {
            onReturn()
        } else {
            super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) {
        guard !selectedRowIndexes.isEmpty, let text = copyText?(selectedRowIndexes) else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// diff 的一格：整格底色加一行等寬字。未修改的行不畫底色，選取列時看得到系統的選取色。
/// 繼承 NSTableCellView 是為了收到 row view 傳下來的 `backgroundStyle`（一般 NSView 收不到）。
@MainActor
final class GitDiffCellView: NSTableCellView {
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
    /// 文字欄的水平位移；行號不平移。
    var textOffset: CGFloat = 0 {
        didSet { if !content.isNumber, textOffset != oldValue { needsDisplay = true } }
    }

    /// 只有行號格會有標記，畫在行號左邊。
    fileprivate(set) var commentMarker: GitDiffCommentMarker? {
        didSet { if commentMarker != oldValue { needsDisplay = true } }
    }

    /// NSTableRowView 依選取狀態設定（列被選取且表格是 key 時為 `.emphasized`）；此時底色是強調色，標記要換色才看得到。
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue, commentMarker != nil { needsDisplay = true } }
    }

    /// 標記的顏色；選取且強調時改用選取文字的顏色（白色），stale 再調淡。
    var commentMarkerColor: NSColor? {
        guard let commentMarker else { return nil }
        let isOnEmphasizedSelection = backgroundStyle == .emphasized
        switch commentMarker {
        case .current:
            return isOnEmphasizedSelection ? .alternateSelectedControlTextColor : TechAccent.color
        case .stale:
            return isOnEmphasizedSelection
                ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.6) : .secondaryLabelColor
        }
    }

    func configure(_ content: Content, language: GitSyntaxLanguage?, commentMarker: GitDiffCommentMarker? = nil) {
        self.content = content
        self.language = language
        self.commentMarker = commentMarker
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if let fill = background {
            fill.setFill()
            bounds.fill()
        }
        drawCommentMarker()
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
        let x = content.isNumber ? bounds.width - size.width - 8 : 8 - textOffset
        text.draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2))
    }

    private static let markerSize: CGFloat = 11

    private func drawCommentMarker() {
        guard let color = commentMarkerColor else { return }
        let configuration = NSImage.SymbolConfiguration(pointSize: Self.markerSize, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "有意見")?
            .withSymbolConfiguration(configuration) else { return }
        let size = image.size
        image.draw(in: NSRect(x: 4, y: (bounds.height - size.height) / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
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
