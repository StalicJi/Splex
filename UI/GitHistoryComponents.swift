import AppKit

/// Git 歷史檢視共用的小元件：只保留最新結果的請求、唯讀文字面板、ref 標籤與 diff 上色。

/// 同一個區塊一次只有一個進行中的查詢：開始新的查詢就取消舊的，舊的結果回來也不會套用。
/// 快速連按上下鍵換 commit 時，畫面只會顯示最後選取的那一筆。
@MainActor
final class LatestRequest {
    private var task: Task<Void, Never>?

    func start<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value,
        completion: @escaping @MainActor (Result<Value, Error>) -> Void
    ) {
        task?.cancel()
        task = Task { @MainActor in
            let result: Result<Value, Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            completion(result)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// 全幅檢視（Git 歷史、GitLab）標題列右側的按鈕，兩邊共用才長得一樣：
/// 都是無框的 `secondaryLabelColor` 圖示，滑鼠移上去的 tooltip 寫動作與快捷鍵。
@MainActor
enum ContentHeaderButtons {
    static func refresh(target: AnyObject?, action: Selector) -> NSButton {
        icon("arrow.clockwise", label: "重新整理", shortcut: "⌘R", target: target, action: action)
    }

    /// `label` 是關掉之後的去向或動作，例如「回到終端機」「關閉」。
    static func close(label: String, target: AnyObject?, action: Selector) -> NSButton {
        icon("xmark", label: label, shortcut: "Esc", target: target, action: action)
    }

    private static func icon(
        _ symbolName: String, label: String, shortcut: String, target: AnyObject?, action: Selector
    ) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbolName, accessibilityDescription: label)!,
            target: target, action: action)
        // 純圖示按鈕的 title 預設是「按鈕」；清掉，語音名稱另外設定。
        button.title = ""
        button.imagePosition = .imageOnly
        button.bezelStyle = .texturedRounded
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = "\(label)（\(shortcut)）"
        button.setAccessibilityLabel(label)
        return button
    }
}

@MainActor
enum GitStyle {
    static let code = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let codeBold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let lineNumber = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    static let rowHeight: CGFloat = 22

    static func color(for status: GitFileChange.Status) -> NSColor {
        switch status {
        case .added: .systemGreen
        case .deleted: .systemRed
        case .renamed, .copied: .systemBlue
        case .modified, .typeChanged, .other: .systemOrange
        }
    }

    /// 分支圖的 lane 顏色。避開黃、綠、紅：在 Splex 裡它們代表 WAIT／RUN／FAIL 狀態（Color Means State Rule）。
    /// 系統色在淺色／深色外觀下都清楚。
    private static let lanePalette: [NSColor] = [
        .systemTeal, .systemPurple, .systemBlue, .systemPink, .systemIndigo, .systemOrange, .systemBrown, .systemCyan,
    ]

    /// 語法上色的顏色，接近 Xcode 預設主題；系統色在淺色／深色外觀下都清楚。
    static func syntaxColor(_ kind: GitSyntaxToken.Kind) -> NSColor {
        switch kind {
        case .keyword: .systemPink
        case .string: .systemOrange
        case .comment: .secondaryLabelColor
        case .number: .systemPurple
        case .type: .systemBlue
        }
    }

    static func laneColor(_ index: Int) -> NSColor {
        lanePalette[index % lanePalette.count]
    }

    /// 錯誤的說明文字；整頁錯誤與區塊錯誤共用。
    static func message(for error: Error) -> String {
        switch error as? GitError {
        case .notARepository: "這個目錄不是 Git repository。"
        case .gitNotFound(let detail): "找不到 git。\n\(detail)"
        case .commandFailed(let stderr): "無法讀取：\(stderr.components(separatedBy: "\n").first ?? stderr)"
        case nil: "無法讀取：\(error.localizedDescription)"
        }
    }
}

/// 唯讀、可選取文字的捲動面板。`wraps` 為 false 時不換行，用於 diff 與程式碼。
@MainActor
final class GitTextPane {
    let scrollView: NSScrollView
    let textView: NSTextView

    init(wraps: Bool) {
        scrollView = NSTextView.scrollableTextView()
        textView = scrollView.documentView as! NSTextView
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: Spacing.gutter, height: Spacing.small)
        textView.isAutomaticLinkDetectionEnabled = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        if !wraps {
            textView.isHorizontallyResizable = true
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            scrollView.hasHorizontalScroller = true
        }
    }

    func show(_ text: NSAttributedString) {
        textView.textStorage?.setAttributedString(text)
        textView.scroll(.zero)
    }

    /// 讀取中、沒有內容或錯誤時的說明文字。
    func showMessage(_ message: String) {
        show(NSAttributedString(string: message, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
    }
}

/// commit 上的分支／tag 標籤：無彩的細外框加等寬字（One Plate Rule：有色色塊只留給 WAIT）。
/// 目前分支前面加 ✓，遠端分支加雲朵，tag 加標籤圖示。外框色在 `updateLayer` 時解析，會跟著淺色／深色外觀更新。
@MainActor
final class GitBadgeView: NSView {
    init(_ decoration: GitDecoration) {
        super.init(frame: .zero)
        let symbol: String? = switch (decoration.kind, decoration.isHead) {
        case (.localBranch, true), (.detachedHead, _): "checkmark"
        case (.remoteBranch, _): "cloud"
        case (.tag, _): "tag"
        case (.localBranch, false): nil
        }
        let label = NSTextField(labelWithString: decoration.name)
        label.font = Typography.token
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        var views: [NSView] = [label]
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let icon = NSImageView(image: image)
            icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
            icon.contentTintColor = .secondaryLabelColor
            views.insert(icon, at: 0)
        }
        let stack = NSStackView(views: views)
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 1, left: 4, bottom: 1, right: 4)
        // 外層是沒有固有尺寸的 NSView，自己的 hugging 不會生效；由內部 stack 撐住寬度，多的空間才會留給訊息文字。
        stack.setHuggingPriority(.required, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.borderWidth = 1
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitBadgeView 不支援從 Interface Builder 建立")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.tertiaryLabelColor.cgColor
        }
    }
}

/// commit 清單最左邊的分支圖：一列畫上半段、下半段的線與圓點，上下列的線剛好接在一起。
/// 日期分組標題列沒有 commit，只把經過的 lane 畫成直線，線才不會在分組處斷掉。
@MainActor
final class GitGraphCellView: NSView {
    static let laneWidth: CGFloat = 12
    static let horizontalInset: CGFloat = 6
    private static let dotRadius: CGFloat = 3.5

    private let row: GitGraphRow?
    private let passingLanes: [GitGraphRow.Line]
    /// HEAD 所在的 commit 畫空心圓，一眼看出目前在哪裡。
    private let isHead: Bool

    init(row: GitGraphRow, isHead: Bool) {
        self.row = row
        passingLanes = []
        self.isHead = isHead
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// 分組標題列：`nextRow` 是標題下面第一筆 commit，它上半段的起點就是穿過標題列的 lane。
    init(passingAbove nextRow: GitGraphRow) {
        row = nil
        passingLanes = nextRow.upper
        isHead = false
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitGraphCellView 不支援從 Interface Builder 建立")
    }

    override var isFlipped: Bool { true }

    static func width(forLanes lanes: Int) -> CGFloat {
        horizontalInset * 2 + CGFloat(lanes) * laneWidth
    }

    private func x(_ lane: Int) -> CGFloat {
        Self.horizontalInset + (CGFloat(lane) + 0.5) * Self.laneWidth
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else {
            for line in passingLanes {
                stroke(GitGraphRow.Line(from: line.from, to: line.from, color: line.color), fromY: bounds.minY, toY: bounds.maxY)
            }
            return
        }
        let middle = bounds.midY
        for line in row.upper { stroke(line, fromY: bounds.minY, toY: middle) }
        for line in row.lower { stroke(line, fromY: middle, toY: bounds.maxY) }

        let center = NSPoint(x: x(row.lane), y: middle)
        let radius = Self.dotRadius
        let dot = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        let color = GitStyle.laneColor(row.color)
        if isHead {
            NSColor.textBackgroundColor.setFill()
            dot.fill()
            color.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        } else {
            color.setFill()
            dot.fill()
        }
    }

    /// 同一條 lane 畫直線；換 lane 時用 S 形曲線，分岔與匯合看起來是平順的弧線。
    private func stroke(_ line: GitGraphRow.Line, fromY: CGFloat, toY: CGFloat) {
        let path = NSBezierPath()
        path.lineWidth = 2
        path.lineCapStyle = .round
        let start = NSPoint(x: x(line.from), y: fromY)
        let end = NSPoint(x: x(line.to), y: toY)
        path.move(to: start)
        if line.from == line.to {
            path.line(to: end)
        } else {
            let midY = (fromY + toY) / 2
            path.curve(to: end, controlPoint1: NSPoint(x: start.x, y: midY), controlPoint2: NSPoint(x: end.x, y: midY))
        }
        GitStyle.laneColor(line.color).setStroke()
        path.stroke()
    }
}

/// 訊息開頭的 conventional commit 前綴（例如 `Feat(Views):`、`Feat(Function)!:`）用粗體，其餘一般字重。
@MainActor
func gitSubjectTitle(_ subject: String, color: NSColor) -> NSAttributedString {
    // 屬性字串要自己帶截斷方式，label 的 lineBreakMode 不會套用。
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let title = NSMutableAttributedString(string: subject, attributes: [
        .font: Typography.text, .foregroundColor: color, .paragraphStyle: paragraph,
    ])
    if let prefix = subject.range(of: #"^[A-Za-z]+(\([^)]*\))?!?:"#, options: .regularExpression) {
        title.addAttribute(.font, value: NSFont.systemFont(ofSize: 12, weight: .bold), range: NSRange(prefix, in: subject))
    }
    return title
}

/// 變更檔案清單的一列：狀態字母＋路徑。Commit 分頁與 Changes 分頁共用同一種外觀。
@MainActor
func gitFileChangeTitle(_ change: GitFileChange) -> NSAttributedString {
    let title = NSMutableAttributedString(string: change.status.letter + "  ", attributes: [
        .font: Typography.token, .foregroundColor: GitStyle.color(for: change.status),
    ])
    let path = change.oldPath.map { "\($0) → \(change.path)" } ?? change.path
    title.append(NSAttributedString(string: path, attributes: [
        .font: Typography.text, .foregroundColor: NSColor.labelColor,
    ]))
    return title
}

/// 日誌欄與審閱區之間可拖曳的垂直分隔線。拖曳時回報水平位移（往右為正），由呼叫端調整日誌欄寬度。
/// 不用 NSSplitView：它在 Auto Layout 中會自動轉換子 View 的排版方式，巢狀時位置與實際內容對不上。
@MainActor
final class GitDividerView: NSView {
    static let thickness: CGFloat = 5

    var onDrag: ((CGFloat) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: (bounds.width - 1) / 2, y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.deltaX)
    }
}

/// 左側固定寬度的清單＋細分隔線＋右側內容（Changes 與 File Tree 共用）。
/// 不用巢狀 NSSplitView：它會自動轉成 Auto Layout，並把外層的 Git 歷史畫面壓窄。
@MainActor
func layoutSideBySide(in container: NSView, leading: NSView, trailing: NSView, leadingWidth: CGFloat = 280) {
    let divider = NSBox()
    divider.boxType = .separator
    // NSBox 預設 hugging 750，比視窗維持大小的優先權高；被拉滿高度時會把整個視窗縮矮。
    divider.setContentHuggingPriority(.defaultLow, for: .vertical)
    for subview in [leading, divider, trailing] {
        subview.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(subview)
    }
    NSLayoutConstraint.activate([
        leading.topAnchor.constraint(equalTo: container.topAnchor),
        leading.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        leading.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        leading.widthAnchor.constraint(equalToConstant: leadingWidth),
        divider.topAnchor.constraint(equalTo: container.topAnchor),
        divider.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        divider.leadingAnchor.constraint(equalTo: leading.trailingAnchor),
        divider.widthAnchor.constraint(equalToConstant: 1),
        trailing.topAnchor.constraint(equalTo: container.topAnchor),
        trailing.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        trailing.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
        trailing.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    ])
}

/// 作者頭像：姓名第一個字加圓形底色。顏色依姓名決定，同一個人每次都一樣（不用 hashValue，它每次執行都不同）。
@MainActor
final class GitAvatarView: NSView {
    private static let palette: [NSColor] = [
        .systemBlue, .systemTeal, .systemGreen, .systemOrange, .systemPink, .systemPurple, .systemIndigo, .systemBrown,
    ]

    private let fill: NSColor
    private let initial: String

    init(name: String, diameter: CGFloat) {
        let scalarSum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        fill = Self.palette[scalarSum % Self.palette.count]
        initial = name.first.map { String($0).uppercased() } ?? "?"
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: diameter).isActive = true
        heightAnchor.constraint(equalToConstant: diameter).isActive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitAvatarView 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.width * 0.22, yRadius: bounds.height * 0.22).fill()
        let text = NSAttributedString(string: initial, attributes: [
            .font: NSFont.systemFont(ofSize: bounds.height * 0.55, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// 檔案狀態字母（M／A／D／R）：狀態色的等寬粗體字，不畫底色（One Plate Rule）。固定寬度讓檔名上下對齊。
@MainActor
final class GitStatusBadge: NSView {
    private let status: GitFileChange.Status

    init(_ status: GitFileChange.Status) {
        self.status = status
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 10).isActive = true
        heightAnchor.constraint(equalToConstant: 14).isActive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitStatusBadge 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        let text = NSAttributedString(string: status.letter, attributes: [
            .font: Typography.token, .foregroundColor: GitStyle.color(for: status),
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// 依副檔名挑檔案圖示；資料夾一律用資料夾圖示。
@MainActor
func gitFileIcon(forPath path: String, isFolder: Bool) -> NSImage? {
    if isFolder { return NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil) }
    let symbol = switch (path as NSString).pathExtension.lowercased() {
    case "swift": "swift"
    case "ts", "tsx", "js", "jsx", "mjs", "cjs", "json": "curlybraces"
    case "md", "txt", "rst": "doc.text"
    case "png", "jpg", "jpeg", "gif", "svg", "webp", "icns": "photo"
    case "sh", "zsh", "bash": "terminal"
    case "yml", "yaml", "toml", "plist", "xml": "list.bullet.indent"
    case "css", "scss", "html": "paintbrush"
    default: "doc"
    }
    return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
}

/// 審閱區的「變更／檔案樹」分頁：和 Splex Tab 列同一套語法——依內容寬度、選取時無彩淺灰底與 6pt 圓角、
/// 名稱改 600 字重、滑過時淡灰底；名稱後面可以帶等寬的數量（例如「變更 8」）。
@MainActor
final class GitTabBar: NSView {
    var onSelect: ((Int) -> Void)?
    private(set) var selectedIndex = 0
    private var items: [GitTabBarItem] = []

    init(titles: [String]) {
        super.init(frame: .zero)
        items = titles.enumerated().map { index, title in
            let item = GitTabBarItem(title: title)
            item.onPress = { [weak self] in self?.select(index, notify: true) }
            return item
        }
        let stack = NSStackView(views: items)
        stack.spacing = Spacing.hairline
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityChildren(items)
        select(0, notify: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitTabBar 不支援從 Interface Builder 建立")
    }

    /// `notify` 為 true 時通知 `onSelect`（使用者點擊）；程式切換分頁時不通知，避免重複處理。
    func select(_ index: Int, notify: Bool) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
        for (itemIndex, item) in items.enumerated() { item.isSelected = itemIndex == index }
        if notify { onSelect?(index) }
    }

    /// 分頁名稱後面的數量；nil 表示不顯示（例如還沒讀到 commit）。
    func setCount(_ count: Int?, at index: Int) {
        guard items.indices.contains(index) else { return }
        items[index].count = count
    }
}

@MainActor
private final class GitTabBarItem: NSView {
    var onPress: (() -> Void)?
    var isSelected = false {
        didSet {
            label.font = isSelected ? Typography.textEmphasized : Typography.text
            setAccessibilityValue(isSelected)
            needsDisplay = true
        }
    }
    var count: Int? {
        didSet {
            countLabel.stringValue = count.map(String.init) ?? ""
            countLabel.isHidden = count == nil
            setAccessibilityLabel(count.map { "\(title)，\($0)" } ?? title)
        }
    }

    private let title: String
    private let label: NSTextField
    private let countLabel = Typography.dataLabel()
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    init(title: String) {
        self.title = title
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        label.font = Typography.text
        countLabel.isHidden = true
        let stack = NSStackView(views: [label, countLabel])
        stack.spacing = Spacing.tight + 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.small),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.small),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 22),
        ])
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        label.setAccessibilityElement(false)
        countLabel.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitTabBarItem 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor? = isSelected ? .unemphasizedSelectedContentBackgroundColor
            : isHovered ? .quaternaryLabelColor : nil
        guard let fill else { return }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

/// 同一行裡區段之間的細分隔線：12pt 高、1pt 寬，和底部狀態列一樣（Git 頂列、commit 摘要的資訊列）。
@MainActor
final class GitInlineSeparator: NSView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 1).isActive = true
        heightAnchor.constraint(equalToConstant: 12).isActive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitInlineSeparator 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}
