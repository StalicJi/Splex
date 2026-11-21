import AppKit

/// 文字動作按鈕（留言的「重試」「在瀏覽器看全部留言」）：無外框、`controlAccentColor` 文字。
@MainActor
final class GitLabTextButton: NSButton {
    override var isEnabled: Bool {
        didSet { applyTitleColor() }
    }

    private let label: String

    init(title: String, action: Selector?, target: AnyObject? = nil) {
        label = title
        super.init(frame: .zero)
        self.title = title
        self.action = action
        self.target = target
        isBordered = false
        alignment = .left
        setButtonType(.momentaryChange)
        applyTitleColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabTextButton 不支援從 Interface Builder 建立")
    }

    private func applyTitleColor() {
        attributedTitle = NSAttributedString(string: label, attributes: [
            .font: Typography.text,
            .foregroundColor: isEnabled ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor,
        ])
    }
}

/// 詳細內容：由上到下是單號與類型、標題、byline、小標、三顆按鈕、描述、最近留言，整個在右欄內捲動。
/// 內容寬度上限 `GitLabLayout.detailContentMaximumWidth`、靠左；標題與內文用閱讀字級（`ReadingType`）。
/// 換選取時重建上半部並捲回頂端；只有留言狀態或相對時間變動時，只重建留言段，不動捲動位置。
@MainActor
final class GitLabDetailView: NSView, NSTextViewDelegate {
    enum CopyKind { case prompt, link }

    static let defaultCopiedFeedbackDuration: TimeInterval = 1.5
    private static let copiedTitle = "已拷貝"
    private static let promptTitle = "拷貝成 prompt"
    private static let openTitle = "在瀏覽器開啟"
    private static let linkTitle = "拷貝連結"

    let scrollView = NSScrollView()
    var onRetryNotes: (() -> Void)?
    var copiedFeedbackDuration = GitLabDetailView.defaultCopiedFeedbackDuration

    private let openURL: (URL) -> Void
    private let documentView = GitLabFlippedView()
    private let contentStack = NSStackView()
    private let itemStack = NSStackView()
    private let notesStack = NSStackView()
    private let promptButton = NSButton(title: GitLabDetailView.promptTitle, target: nil,
                                        action: #selector(GitLabActions.copyGitLabPrompt(_:)))
    private let openButton = NSButton(title: GitLabDetailView.openTitle, target: nil,
                                      action: #selector(GitLabActions.openGitLabItemInBrowser(_:)))
    private let linkButton = NSButton(title: GitLabDetailView.linkTitle, target: nil,
                                      action: #selector(GitLabActions.copyGitLabLink(_:)))
    private let actionRow = NSStackView()
    private var revertWorkItems: [CopyKind: DispatchWorkItem] = [:]

    private var shownItem: GitLabItem?
    private var shownMe: GitLabUser?
    private var shownBaseURL: URL?
    private var shownByline: String?
    private var shownNotes: NotesRenderKey?

    /// 留言的內容加上「現在」所在的分鐘；時間過了一分鐘，相對時間要重算。
    private struct NotesRenderKey: Equatable {
        let state: GitLabBoard.NotesState
        let minute: Int
    }

    init(openURL: @escaping (URL) -> Void) {
        self.openURL = openURL
        super.init(frame: .zero)
        configureScrollView()
        configureStacks()
        configureButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabDetailView 不支援從 Interface Builder 建立")
    }

    private func configureScrollView() {
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = documentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        documentView.translatesAutoresizingMaskIntoConstraints = false
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            documentView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: clip.topAnchor),
        ])
    }

    private func configureStacks() {
        for stack in [contentStack, itemStack, notesStack] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.translatesAutoresizingMaskIntoConstraints = false
        }
        contentStack.spacing = Spacing.section
        itemStack.spacing = Spacing.small
        notesStack.spacing = Spacing.small
        documentView.addSubview(contentStack)
        // 右欄比上限窄時撐滿（扣掉左右邊距）；比上限寬時停在上限、靠左，長文一行才不會太長。
        let fillWidth = contentStack.widthAnchor.constraint(
            equalTo: documentView.widthAnchor, constant: -2 * Spacing.gutter)
        fillWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: Spacing.gutter),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: documentView.trailingAnchor, constant: -Spacing.gutter),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: GitLabLayout.detailContentMaximumWidth),
            fillWidth,
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: Spacing.gutter),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -Spacing.section),
        ])
    }

    private func configureButtons() {
        for button in [promptButton, openButton, linkButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = Typography.text
            button.target = nil
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        actionRow.setViews([promptButton, openButton, linkButton, spacer], in: .leading)
        actionRow.spacing = Spacing.small
        setViews([itemStack, notesStack], in: contentStack)
    }

    // MARK: - 顯示

    func show(item: GitLabItem?, me: GitLabUser?, notes: GitLabBoard.NotesState?, baseURL: URL?, now: Date) {
        documentView.isHidden = item == nil
        guard let item else {
            shownItem = nil
            return
        }
        let byline = GitLabDisplayText.byline(for: item, me: me, now: now)
        let isNewSelection = item.id != shownItem?.id
        let itemChanged = isNewSelection || item != shownItem || me != shownMe
            || baseURL != shownBaseURL || byline != shownByline
        if isNewSelection { resetCopyFeedback() }
        if itemChanged {
            rebuildItem(item, byline: byline, baseURL: baseURL)
            shownItem = item
            shownMe = me
            shownBaseURL = baseURL
            shownByline = byline
        }

        let notesKey = NotesRenderKey(state: notes ?? .loading, minute: Int(now.timeIntervalSince1970 / 60))
        if itemChanged || notesKey != shownNotes {
            rebuildNotes(notesKey.state, item: item, me: me, baseURL: baseURL, now: now)
            shownNotes = notesKey
        }
        if isNewSelection { scrollToTop() }
    }

    private func scrollToTop() {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// 範圍判斷中（spec 5.4 的待定期間）三顆動作按鈕停用，畫面上的單不一定是動作會作用的單。
    func setActionsEnabled(_ isEnabled: Bool) {
        for button in [promptButton, openButton, linkButton] { button.isEnabled = isEnabled }
    }

    func showCopied(_ kind: CopyKind) {
        let button = self.button(for: kind)
        button.title = Self.copiedTitle
        revertWorkItems[kind]?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.revert(kind) }
        revertWorkItems[kind] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + copiedFeedbackDuration, execute: workItem)
    }

    private func revert(_ kind: CopyKind) {
        revertWorkItems[kind] = nil
        button(for: kind).title = originalTitle(of: kind)
    }

    private func resetCopyFeedback() {
        for kind in [CopyKind.prompt, .link] {
            revertWorkItems[kind]?.cancel()
            revert(kind)
        }
    }

    private func button(for kind: CopyKind) -> NSButton {
        kind == .prompt ? promptButton : linkButton
    }

    private func originalTitle(of kind: CopyKind) -> String {
        kind == .prompt ? Self.promptTitle : Self.linkTitle
    }

    // MARK: - 上半部：單的內容

    private func rebuildItem(_ item: GitLabItem, byline: String, baseURL: URL?) {
        var views: [NSView] = []

        let reference = Typography.dataLabel(item.ref, color: .labelColor)
        reference.setContentHuggingPriority(.required, for: .horizontal)
        let kind = NSTextField(labelWithString: " · \(item.kind.title)")
        kind.font = Typography.text
        kind.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        var headingViews: [NSView] = [reference, kind]
        if item.isClosed { headingViews.append(GitLabClosedBadge()) }
        let heading = NSStackView(views: headingViews + [spacer])
        heading.spacing = 0
        if item.isClosed { heading.setCustomSpacing(Spacing.small, after: kind) }
        views.append(heading)

        let title = NSTextField(wrappingLabelWithString: item.title)
        title.font = ReadingType.title
        title.isSelectable = true
        views.append(title)

        let bylineLabel = NSTextField(wrappingLabelWithString: byline)
        bylineLabel.font = Typography.text
        bylineLabel.textColor = .secondaryLabelColor
        bylineLabel.isSelectable = true
        views.append(bylineLabel)

        let tags = Self.makeTags(for: item)
        if !tags.isEmpty { views.append(GitLabFlowView(tags: tags)) }

        // 動作按鈕緊接在單的資訊之後，打開就看得到，不必捲過描述與留言。
        views.append(actionRow)
        let separator = Self.makeSeparator()
        views.append(separator)
        views.append(Typography.subsectionTitle("描述"))
        views.append(descriptionView(for: item, baseURL: baseURL))
        setViews(views, in: itemStack)
        // 分隔線上下的距離和留言段一致：上方 16pt、下方 8pt。
        itemStack.setCustomSpacing(Spacing.section, after: actionRow)
    }

    private func descriptionView(for item: GitLabItem, baseURL: URL?) -> NSView {
        guard let description = item.description,
              !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let empty = NSTextField(labelWithString: "沒有描述。")
            empty.font = Typography.text
            empty.textColor = .secondaryLabelColor
            return empty
        }
        return makeMarkdownView(description, item: item, baseURL: baseURL)
    }

    private static func makeTags(for item: GitLabItem) -> [GitLabTagView] {
        var tags: [GitLabTagView] = item.labels.map { GitLabTagView(text: NSAttributedString(
            string: $0, attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor])) }
        if let milestone = item.milestone, !milestone.isEmpty {
            // 寫出「里程碑」，不然和標籤長得一樣分不出來（期限也是這樣寫「期限 11/20」）。
            tags.append(GitLabTagView(text: NSAttributedString(
                string: "里程碑 \(milestone)", attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor])))
        }
        if let due = item.dueDate.flatMap(GitLabDisplayText.dueDate) {
            tags.append(GitLabTagView(text: dueText(due)))
        }
        return tags
    }

    /// 「期限 11/20」：說明文字用 Text，日期是資料用 Data。
    private static func dueText(_ due: String) -> NSAttributedString {
        let prefix = "期限 "
        let result = NSMutableAttributedString(
            string: prefix, attributes: [.font: Typography.text, .foregroundColor: NSColor.labelColor])
        result.append(NSAttributedString(
            string: String(due.dropFirst(prefix.count)),
            attributes: [.font: Typography.data, .foregroundColor: NSColor.labelColor]))
        return result
    }

    // MARK: - 下半部：留言

    private func rebuildNotes(
        _ state: GitLabBoard.NotesState, item: GitLabItem, me: GitLabUser?, baseURL: URL?, now: Date
    ) {
        var views: [NSView] = [Self.makeSeparator()]
        var shownCount: Int?
        var footerViews: [NSView] = []
        var bodyViews: [NSView] = []

        switch state {
        case .loading:
            bodyViews = [Self.secondaryLabel("讀取留言中…")]
        case .failed(let error):
            let message = NSTextField(wrappingLabelWithString: error.presentation(for: item.source).message)
            message.font = Typography.text
            message.textColor = .secondaryLabelColor
            message.isSelectable = true
            let retry = GitLabTextButton(title: "重試", action: #selector(retryNotes(_:)), target: self)
            bodyViews = [message, retry]
        case .loaded(let notes):
            if notes.notes.isEmpty {
                bodyViews = [Self.secondaryLabel(notes.hasMore ? "最近 100 筆動態裡沒有留言。" : "還沒有留言。")]
            } else {
                shownCount = notes.notes.count
                bodyViews = noteViews(notes.notes, item: item, me: me, baseURL: baseURL, now: now)
            }
            if notes.hasMore {
                footerViews = [GitLabTextButton(title: "在瀏覽器看全部留言", action: #selector(openAllNotes(_:)), target: self)]
            }
        }

        views.append(notesHeader(count: shownCount))
        views += bodyViews + footerViews
        setViews(views, in: notesStack)
    }

    private func notesHeader(count: Int?) -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        var views: [NSView] = [Typography.subsectionTitle("最近留言"), spacer]
        if let count { views.append(Typography.dataLabel(String(count))) }
        let header = NSStackView(views: views)
        header.spacing = Spacing.small
        return header
    }

    /// 每則留言一張卡片（比照 GitLab）：作者粗體、時間灰字，下面是內文。
    /// 卡片沿用 Inspector 分組卡片的無彩底色與圓角，是 DESIGN.md「內容區不用圓角容器」的例外。
    private func noteViews(_ notes: [GitLabNote], item: GitLabItem, me: GitLabUser?, baseURL: URL?, now: Date) -> [NSView] {
        notes.map { note in
            let meta = NSMutableAttributedString(
                string: GitLabDisplayText.person(note.author, me: me),
                attributes: [.font: Typography.textEmphasized, .foregroundColor: NSColor.labelColor])
            meta.append(NSAttributedString(
                string: " · " + GitLabDisplayText.timeAgo(note.createdAt, now: now),
                attributes: [.font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor]))
            let metaLabel = NSTextField(labelWithAttributedString: meta)
            let body = makeMarkdownView(note.body, item: item, baseURL: baseURL)
            let content = NSStackView(views: [metaLabel, body])
            content.orientation = .vertical
            content.alignment = .leading
            content.spacing = Spacing.small
            // 卡片本身留 8pt，這裡再加 4pt，內文離卡片邊緣 12pt，和 GitLab 的留言框差不多寬鬆。
            content.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: Spacing.tight, bottom: Spacing.tight, right: Spacing.tight)
            body.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -2 * Spacing.tight).isActive = true
            let card = InspectorGroupView(content: content)
            card.setAccessibilityElement(true)
            card.setAccessibilityRole(.group)
            card.setAccessibilityLabel("\(meta.string) 的留言")
            return card
        }
    }

    @objc private func retryNotes(_ sender: Any?) {
        onRetryNotes?()
    }

    @objc private func openAllNotes(_ sender: Any?) {
        guard let url = shownItem.flatMap({ URL(string: $0.webURL) }) else { return }
        openURL(url)
    }

    // MARK: - 共用零件

    private func makeMarkdownView(_ markdown: String, item: GitLabItem, baseURL: URL?) -> NSView {
        let textView = GitLabTextView()
        textView.delegate = self
        let attributed = baseURL.map { GitLabMarkdown.render(markdown, projectURL: item.projectURL, baseURL: $0, source: item.source) }
            ?? NSAttributedString(string: markdown, attributes: [.font: Typography.text])
        textView.textStorage?.setAttributedString(Self.readingStyled(attributed))
        return textView
    }

    /// `GitLabMarkdown` 用外框字級排版；在檢視層換成閱讀字級：
    /// 字級放大（保留粗體、斜體與等寬，標題依層級放大）、加大行距（保留清單縮排，表格除外），
    /// 連結改回連結色才看得出能點；字變大後表格寬度要重新量。
    private static func readingStyled(_ text: NSAttributedString) -> NSAttributedString {
        let styled = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: styled.length)
        styled.enumerateAttributes(in: whole) { attributes, range, _ in
            let level = attributes[GitLabMarkdown.headingLevelKey] as? Int
            styled.addAttribute(.font, value: readingFont(from: attributes[.font] as? NSFont, headingLevel: level), range: range)
        }
        styled.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
            let base = (value as? NSParagraphStyle) ?? .default
            guard let style = base.mutableCopy() as? NSMutableParagraphStyle else { return }
            // 行距多出的空間會加在行的上方，表格格內是單行時文字會偏下，所以表格不加大行距。
            // 標題底線、引用直線這類一般的 NSTextBlock 照樣加。
            guard !(style.textBlocks.first is NSTextTableBlock) else { return }
            style.lineHeightMultiple = ReadingType.lineHeightMultiple
            styled.addAttribute(.paragraphStyle, value: style, range: range)
        }
        styled.enumerateAttribute(.link, in: whole) { value, range, _ in
            if value != nil { styled.addAttribute(.foregroundColor, value: NSColor.linkColor, range: range) }
        }
        GitLabMarkdown.fitTableWidths(in: styled)
        return styled
    }

    private static func readingFont(from font: NSFont?, headingLevel: Int?) -> NSFont {
        guard let font else { return .systemFont(ofSize: ReadingType.bodySize) }
        let isMonospaced = font.fontDescriptor.symbolicTraits.contains(.monoSpace)
        // 等寬字比同列的字小 1pt 才看起來等高（和內文 13／等寬 12 同一個道理）。
        let textSize = headingLevel.map { ReadingType.headingSize(level: $0) } ?? ReadingType.bodySize
        let size = isMonospaced ? textSize - 1 : textSize
        return NSFont(descriptor: font.fontDescriptor, size: size) ?? font
    }

    private static func secondaryLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func makeSeparator() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        return separator
    }

    private func setViews(_ views: [NSView], in stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for view in views {
            stack.addArrangedSubview(view)
            // 靠左對齊的垂直 stack 不會自己撐滿寬度；每個子 View 都撐滿，換行與分隔線才有正確的寬度。
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    // MARK: - NSTextViewDelegate

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return false }
        // 內容來自不受信任的 Markdown；只開網頁連結，file://、smb://、自訂 scheme 一律吞掉。
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" { openURL(url) }
        return true
    }
}

@MainActor
final class GitLabFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 描述與留言內容：唯讀、可選取、沒有自己的捲動，高度跟著內容走。
@MainActor
final class GitLabTextView: NSTextView {
    private var reportedHeight: CGFloat = 0

    init() {
        // 手動組 TextKit 1：下面用 layoutManager 量內容高度。
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        isRichText = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = .zero
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        translatesAutoresizingMaskIntoConstraints = false
        linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        setContentHuggingPriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabTextView 不支援從 Interface Builder 建立")
    }

    override var intrinsicContentSize: NSSize {
        guard let container = textContainer, let layoutManager else { return super.intrinsicContentSize }
        if bounds.width > 0 { container.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: container)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(layoutManager.usedRect(for: container).height))
    }

    override func layout() {
        super.layout()
        // 寬度變了，同樣的文字會折成不同行數；高度跟著變才不會截掉或留白。
        let height = intrinsicContentSize.height
        guard height != reportedHeight else { return }
        reportedHeight = height
        invalidateIntrinsicContentSize()
    }
}

/// 標籤、里程碑、期限的小標：1pt `separatorColor` 細框，比照 Git 標籤的樣式；不用 GitLab 標籤的顏色。
@MainActor
final class GitLabTagView: NSView {
    private static let horizontalInset: CGFloat = 4
    private static let verticalInset: CGFloat = 1
    private let label: NSTextField

    /// 標籤自己排版（不用 Auto Layout），放進寬度還沒定的容器時才不會和 0 寬度衝突。
    var preferredSize: NSSize {
        // 混用兩種字型時 intrinsicContentSize 會算得比實際繪製窄，尾端的日期被截掉；以儲存格的尺寸為準。
        let content = label.cell?.cellSize ?? label.intrinsicContentSize
        return NSSize(width: ceil(max(content.width, label.intrinsicContentSize.width)) + 2 * Self.horizontalInset,
                      height: ceil(max(content.height, label.intrinsicContentSize.height)) + 2 * Self.verticalInset)
    }

    init(text: NSAttributedString) {
        label = NSTextField(labelWithAttributedString: text)
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.borderWidth = 1
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabTagView 不支援從 Interface Builder 建立")
    }

    override func layout() {
        super.layout()
        label.frame = bounds.insetBy(dx: Self.horizontalInset, dy: Self.verticalInset)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// 小標太多時自動換行的容器；高度由寬度決定，所以排版時回報新的固有高度。
@MainActor
final class GitLabFlowView: NSView {
    private static let spacing: CGFloat = Spacing.tight
    private var reportedHeight: CGFloat = 0

    init(tags: [GitLabTagView]) {
        super.init(frame: .zero)
        for tag in tags { addSubview(tag) }
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitLabFlowView 不支援從 Interface Builder 建立")
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: place(width: bounds.width > 0 ? bounds.width : 10_000, apply: false))
    }

    override func layout() {
        super.layout()
        let height = place(width: bounds.width, apply: true)
        guard height != reportedHeight else { return }
        reportedHeight = height
        invalidateIntrinsicContentSize()
    }

    /// 由左到右排，放不下就換行；回傳需要的總高度。
    @discardableResult
    private func place(width: CGFloat, apply: Bool) -> CGFloat {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for case let tag as GitLabTagView in subviews {
            let size = tag.preferredSize
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + Self.spacing
                rowHeight = 0
            }
            if apply { tag.frame = NSRect(origin: NSPoint(x: x, y: y), size: size) }
            x += size.width + Self.spacing
            rowHeight = max(rowHeight, size.height)
        }
        return y + rowHeight
    }
}
