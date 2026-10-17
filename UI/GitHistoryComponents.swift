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

@MainActor
enum GitStyle {
    static let code = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let codeBold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let lineNumber = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    /// 等寬字一個字元的寬度，用來估算 diff 最長一行需要的欄寬。
    static let codeCharacterWidth = ("M" as NSString).size(withAttributes: [.font: code]).width
    static let rowHeight: CGFloat = 22

    static func color(for status: GitFileChange.Status) -> NSColor {
        switch status {
        case .added: .systemGreen
        case .deleted: .systemRed
        case .renamed, .copied: .systemBlue
        case .modified, .typeChanged, .other: .systemOrange
        }
    }

    /// 分支圖的 lane 顏色；第一條（通常是主線）用橘色，跟 Fork 一樣。系統色在淺色／深色外觀下都清楚。
    private static let lanePalette: [NSColor] = [
        .systemOrange, .systemBlue, .systemGreen, .systemPurple, .systemPink, .systemTeal, .systemYellow, .systemRed,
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

/// commit 上的分支／tag 標籤（Fork 風格）：lane 顏色的外框加淡色底。
/// 目前分支前面加 ✓，遠端分支加雲朵，tag 加標籤圖示。顏色在 `updateLayer` 時解析，會跟著淺色／深色外觀更新。
@MainActor
final class GitBadgeView: NSView {
    private let tint: NSColor

    init(_ decoration: GitDecoration, tint: NSColor) {
        self.tint = tint
        super.init(frame: .zero)
        let symbol: String? = switch (decoration.kind, decoration.isHead) {
        case (.localBranch, true), (.detachedHead, _): "checkmark"
        case (.remoteBranch, _): "cloud"
        case (.tag, _): "tag"
        case (.localBranch, false): nil
        }
        let label = NSTextField(labelWithString: decoration.name)
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        var views: [NSView] = [label]
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let icon = NSImageView(image: image)
            icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
            icon.contentTintColor = tint
            views.insert(icon, at: 0)
        }
        let stack = NSStackView(views: views)
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 1, left: 5, bottom: 1, right: 5)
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
        layer?.cornerRadius = 4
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
            layer?.backgroundColor = tint.withAlphaComponent(0.2).cgColor
            layer?.borderColor = tint.cgColor
        }
    }
}

/// commit 清單最左邊的分支圖：一列畫上半段、下半段的線與圓點，上下列的線剛好接在一起。
@MainActor
final class GitGraphCellView: NSView {
    static let laneWidth: CGFloat = 12
    static let horizontalInset: CGFloat = 6
    private static let dotRadius: CGFloat = 3.5

    private let row: GitGraphRow
    /// HEAD 所在的 commit 畫空心圓，一眼看出目前在哪裡。
    private let isHead: Bool

    init(row: GitGraphRow, isHead: Bool) {
        self.row = row
        self.isHead = isHead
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

/// 清單與詳情之間可拖曳的水平分隔線。拖曳時回報垂直位移（往下為正），由呼叫端調整高度。
/// 不用 NSSplitView：它在 Auto Layout 中會自動轉換子 View 的排版方式，巢狀時位置與實際內容對不上。
@MainActor
final class GitDividerView: NSView {
    static let thickness: CGFloat = 5

    var onDrag: ((CGFloat) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: (bounds.height - 1) / 2, width: bounds.width, height: 1).fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.deltaY)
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

/// Fork 風格的檔案狀態方塊：狀態色實心底加白色字母（M／A／D／R）。
@MainActor
final class GitStatusBadge: NSView {
    private let status: GitFileChange.Status

    init(_ status: GitFileChange.Status) {
        self.status = status
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 14).isActive = true
        heightAnchor.constraint(equalToConstant: 14).isActive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitStatusBadge 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        GitStyle.color(for: status).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        let text = NSAttributedString(string: status.letter, attributes: [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white,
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
