import AppKit

/// 顯示唯讀檔案內容。檔案換名後以路徑重新查詢，沒有開著的描述子需要保留。
@MainActor
final class FilePaneView: NSView, NSTextViewDelegate, NSLayoutManagerDelegate {
    let header = FilePaneHeaderView()
    let scroll = NSScrollView()
    let text = FilePaneTextView(frame: .zero)
    let gutter = FilePaneGutter()
    private let notice = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "用預設 App 開啟", target: nil, action: nil)
    private let noteArea = NSView()
    private var state: FilePaneState?
    private var tabID: TabID?
    private var active = false
    private var contents = FilePaneContents()
    private var observing: Task<Void, Never>?
    private var rendering: Task<Void, Never>?
    private var renderRequest: UUID?
    private var preparing: RenderInput?
    private var rendered: RenderInput?
    private var requested: RenderInput?
    private var viewportToRestore: CGPoint?
    private var documentStorage: NSTextStorage?
    private static let viewportLayoutThreshold = 64 * 1024
    private static let restorationLayoutBatch = 4_096

    var onActivate: (() -> Void)?
    var onFollowLink: ((URL) -> Void)?
    var onSnapshot: ((FilePaneSnapshot, TabID, String) -> Void)?
    var onSaveViewport: ((CGPoint, TabID, String) -> Void)?
    var openExternally: (() -> Void)?
    var reader = FilePaneReader()

    var background: NSColor { MainWindowSurface.windowPanel }
    override var isFlipped: Bool { true }

    var containsKeyboardFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        if responder.isDescendant(of: self) { return true }
        // AppKit 可能把輸入框共用的 field editor 放在窗格外，改用其擁有者判斷。
        guard let editor = responder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSView else { return false }
        return field.isDescendant(of: self)
    }

    private struct RenderInput: Equatable, Sendable {
        let path: String
        let text: String
        let mode: FilePaneState.Mode
    }

    private enum Prepared: Sendable {
        case preview(GitLabMarkdown.Prepared)
        case source(FilePaneSourceLayout)
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        applyAppearance()

        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.importsGraphics = false
        text.drawsBackground = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.containerSize = CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = NSSize(width: Spacing.gutter, height: Spacing.gutter)
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.delegate = self
        text.layoutManager?.delegate = self
        text.onActivate = { [weak self] in self?.onActivate?() }
        text.setAccessibilityLabel("檔案內容")

        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.clipsToBounds = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollBoundsDidChange), name: NSView.boundsDidChangeNotification,
            object: scroll.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollWillStartLiveScroll), name: NSScrollView.willStartLiveScrollNotification,
            object: scroll)

        notice.font = Typography.text
        notice.textColor = .secondaryLabelColor
        notice.lineBreakMode = .byTruncatingTail
        noteArea.addSubview(notice)
        openButton.font = Typography.text
        openButton.bezelStyle = .rounded
        openButton.target = self
        openButton.action = #selector(openFileExternally)
        noteArea.addSubview(openButton)
        addSubview(scroll)
        addSubview(gutter)
        addSubview(noteArea)
        addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不支援從 Interface Builder 建立") }

    deinit {
        observing?.cancel()
        rendering?.cancel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        window?.makeFirstResponder(text)
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = background.cgColor
        }
    }

    func configure(
        _ state: FilePaneState, tabID: TabID, focused: Bool, contents: FilePaneContents, visible: Bool
    ) {
        let changedFile = self.tabID != tabID || self.state?.path != state.path
        if changedFile {
            saveViewport()
            stop()
            viewportToRestore = contents.viewport == .zero ? nil : contents.viewport
            requested = nil
            rendered = nil
            scroll.contentView.scroll(to: .zero)
            replaceText(with: NSAttributedString(), lineStarts: [], sparseLayout: false)
            scroll.isFindBarVisible = false
        }
        self.tabID = tabID
        self.state = state
        self.contents = contents
        active = focused
        if visible {
            updateContents()
            start()
        } else {
            stop()
        }
    }

    func leave() {
        saveViewport()
        stop()
        tabID = nil
        state = nil
    }

    private func saveViewport() {
        guard let tabID, let state else { return }
        onSaveViewport?(viewportToRestore ?? scroll.contentView.bounds.origin, tabID, state.path)
    }

    func stop() {
        observing?.cancel()
        observing = nil
        rendering?.cancel()
        rendering = nil
        renderRequest = nil
        preparing = nil
        requested = nil
    }

    private func start() {
        guard observing == nil, let state, let tabID else { return }
        let path = state.path
        let url = state.url
        observing = Task { [weak self, reader] in
            var latest = self?.contents.latest
            while !Task.isCancelled {
                let snapshot = await reader.read(url, latest)
                guard !Task.isCancelled, self != nil else { return }
                if let snapshot {
                    latest = snapshot
                    self?.receive(snapshot, tabID: tabID, path: path)
                }
                do {
                    try await Task.sleep(for: .milliseconds(400))
                } catch {
                    return
                }
            }
        }
    }

    private func receive(_ snapshot: FilePaneSnapshot, tabID: TabID, path: String) {
        contents.update(with: snapshot)
        onSnapshot?(snapshot, tabID, path)
        updateContents()
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = header.height(for: width)
        header.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let actionSize = openButton.fittingSize
        let actionOnSecondRow = !openButton.isHidden && width < 305
        let noteHeight: CGFloat = noteArea.isHidden ? 0 : (actionOnSecondRow ? 54 : 28)
        noteArea.frame = CGRect(x: 0, y: height, width: width, height: noteHeight)
        let available = max(0, width - Spacing.gutter * 2)
        let labelWidth = openButton.isHidden || actionOnSecondRow
            ? available : max(0, available - actionSize.width - Spacing.small)
        notice.frame = CGRect(x: Spacing.gutter, y: noteHeight - 26, width: labelWidth, height: 20)
        let actionX = actionOnSecondRow ? Spacing.gutter : width - Spacing.gutter - actionSize.width
        openButton.frame = CGRect(x: actionX, y: 2, width: min(actionSize.width, available), height: actionSize.height)
        scroll.frame = CGRect(x: 0, y: height + noteHeight, width: width, height: max(0, bounds.height - height - noteHeight))
        updateGutter()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL { onFollowLink?(url) }
        return true
    }

    private func updateContents() {
        guard let state else { return }
        let latest = contents.latest?.content
        let availableText: FilePaneSnapshot.Content? = switch latest {
        case .missing, .unreadable, .unsupported: contents.lastText
        default: latest
        }
        var canPreview = state.isMarkdown
        var mode: FilePaneState.Mode = canPreview ? state.mode : .source
        var input: RenderInput?
        var encodingLabel = ""
        var sourceOnly = false
        if case .text(let string, let encoding, let bytes) = availableText {
            sourceOnly = state.isMarkdown && bytes > FilePaneReader.previewByteLimit
            if sourceOnly {
                canPreview = false
                mode = .source
            }
            if encoding != .utf8 { encodingLabel = encoding.rawValue }
            input = RenderInput(path: state.path, text: string, mode: mode)
        } else if case .tooLarge = latest {
            canPreview = false
        }
        header.update(state, focused: active, canPreview: canPreview, mode: mode)
        let message: String
        switch latest {
        case nil: message = "正在讀取檔案…"
        case .missing: message = "找不到檔案"
        case .unreadable: message = "無法讀取檔案，請檢查權限"
        case .unsupported: message = "檔案已變更為無法顯示的格式"
        case .tooLarge(let size):
            let format = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .binary)
            message = "檔案太大（\(format)）"
        case .text: message = sourceOnly ? "Markdown 超過 512 KB，僅顯示原始碼" : ""
        }
        let annotation = [message, encodingLabel].filter { !$0.isEmpty }.joined(separator: " · ")
        notice.stringValue = annotation
        notice.toolTip = annotation
        noteArea.isHidden = annotation.isEmpty
        if case .tooLarge = latest { openButton.isHidden = false } else { openButton.isHidden = true }
        needsLayout = true
        render(input)
    }

    private func render(_ input: RenderInput?) {
        guard requested != input || (input == nil && rendered != nil) else { return }
        requested = input
        guard let input else {
            rendering?.cancel()
            rendering = nil
            renderRequest = nil
            preparing = nil
            rendered = nil
            viewportToRestore = nil
            scroll.contentView.scroll(to: .zero)
            replaceText(with: NSAttributedString(), lineStarts: [], sparseLayout: false)
            return
        }
        // 同一檔案連續改寫時，先顯示處理中的版本，再接最近收到的版本。
        if let preparing, preparing.path == input.path, preparing.mode == input.mode { return }
        rendering?.cancel()
        preparing = nil
        renderRequest = nil
        if input == rendered {
            if viewportToRestore != nil {
                rendering = Task { [weak self] in await self?.restoreViewport() }
            }
            return
        }
        startRender(input)
    }

    private func startRender(_ input: RenderInput) {
        let request = UUID()
        renderRequest = request
        preparing = input
        let preparation = Task.detached(priority: .userInitiated) { () -> Prepared in
            switch input.mode {
            case .preview: .preview(GitLabMarkdown.prepare(input.text, trimOnlyBareWebLinks: true))
            case .source: .source(FilePaneSourceLayout(input.text, path: input.path))
            }
        }
        rendering = Task { [weak self] in
            let prepared = await withTaskCancellationHandler {
                await preparation.value
            } onCancel: {
                preparation.cancel()
            }
            guard !Task.isCancelled, let self, renderRequest == request else { return }
            let attributed: NSAttributedString
            let sparseLayout = input.text.utf8.count > Self.viewportLayoutThreshold
            let lineStarts: [Int]
            switch prepared {
            case .preview(let markdown):
                var links: [String: URL] = [:]
                let content = GitLabMarkdown.render(markdown) { reference in
                    if let url = links[reference] { return url }
                    let url = URL(string: reference)
                    links[reference] = url
                    return url
                }
                if sparseLayout, !(await yieldPreviewRendering(request)) { return }
                GitLabDetailView.applyReadingStyle(to: content)
                if sparseLayout {
                    wrapLongPreviewParagraphs(in: content)
                    guard await yieldPreviewRendering(request) else { return }
                }
                attributed = content
                lineStarts = []
            case .source(let source):
                let result = NSMutableAttributedString(string: input.text, attributes: [
                    .font: GitStyle.code, .foregroundColor: NSColor.labelColor,
                ])
                result.beginEditing()
                for token in source.tokens {
                    let range = NSRange(location: token.range.lowerBound, length: token.range.count)
                    result.addAttribute(.foregroundColor, value: GitStyle.syntaxColor(token.kind), range: range)
                }
                if !source.longLines.isEmpty {
                    // 極長的行仍可換行，直接按字元斷行以減少窄窗格尋找字詞邊界的成本。
                    let style = NSMutableParagraphStyle()
                    style.lineBreakMode = .byCharWrapping
                    for line in source.longLines {
                        result.addAttribute(.paragraphStyle, value: style,
                                            range: NSRange(location: line.lowerBound, length: line.count))
                    }
                }
                result.endEditing()
                attributed = result
                lineStarts = source.starts
            }
            // 文字變更會讓 TextKit 依可見區重新排版。先把舊的深處座標移開，避免排到新版尚未建立的位置。
            let origin = viewportToRestore ?? scroll.contentView.bounds.origin
            viewportToRestore = origin == .zero ? nil : origin
            if scroll.contentView.bounds.origin != .zero { scroll.contentView.scroll(to: .zero) }
            replaceText(with: attributed, lineStarts: lineStarts, sparseLayout: sparseLayout)
            rendered = input
            await restoreViewport()
            guard renderRequest == request else { return }
            preparing = nil
            renderRequest = nil
            rendering = nil
            if let requested, requested != input { startRender(requested) }
        }
    }

    private func yieldPreviewRendering(_ request: UUID) async -> Bool {
        // 大份預覽的組版與閱讀樣式分開執行，讓鍵盤事件可在掛上 TextKit 前進來。
        do {
            try await Task.sleep(for: .milliseconds(1))
        } catch {
            return false
        }
        return renderRequest == request
    }

    private func wrapLongPreviewParagraphs(in content: NSMutableAttributedString) {
        let text = content.mutableString
        var offset = 0
        while offset < text.length {
            let range = text.paragraphRange(for: NSRange(location: offset, length: 0))
            if range.length > FilePaneSourceLayout.characterWrappingLimit {
                let style = content.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle
                if let wrapped = (style ?? .default).mutableCopy() as? NSMutableParagraphStyle {
                    wrapped.lineBreakMode = .byCharWrapping
                    content.addAttribute(.paragraphStyle, value: wrapped, range: range)
                }
            }
            offset = NSMaxRange(range)
        }
    }

    private func replaceText(with attributed: NSAttributedString, lineStarts: [Int], sparseLayout: Bool) {
        let selection = text.selectedRange()
        // 換新 storage 會丟棄舊文件的字形快取，避免對已排到深處的舊段落逐一做失效處理。
        let storage = NSTextStorage(attributedString: attributed)
        text.layoutManager?.replaceTextStorage(storage)
        documentStorage = storage
        text.setLineNumbers(lineStarts, sparseLayout: sparseLayout)
        gutter.labels = []
        gutter.isHidden = lineStarts.isEmpty
        if NSMaxRange(selection) <= attributed.length, text.selectedRange() != selection {
            text.setSelectedRange(selection)
        }
        text.needsDisplay = true
        needsLayout = true
    }

    private func restoreViewport() async {
        guard let origin = viewportToRestore, let layout = text.layoutManager,
              let storage = text.textStorage else { return }
        let clip = scroll.contentView
        let length = storage.length
        var needsYield = false

        while !Task.isCancelled, viewportToRestore == origin {
            let first = layout.firstUnlaidCharacterIndex()
            let atEnd = first >= length
            let laidHeight = text.laidOutHeight
            if atEnd || laidHeight >= origin.y + clip.bounds.height {
                let height = max(laidHeight, clip.bounds.height)
                if atEnd || text.frame.height < height {
                    text.setFrameSize(CGSize(width: text.frame.width, height: height))
                }
                let y = min(origin.y, max(0, height - clip.bounds.height))
                clip.scroll(to: CGPoint(x: origin.x, y: y))
                scroll.reflectScrolledClipView(clip)
                viewportToRestore = nil
                needsLayout = true
                return
            }
            if needsYield {
                needsYield = false
                do {
                    try await Task.sleep(for: .milliseconds(1))
                } catch {
                    return
                }
                continue
            }
            // 沿新版文字順序分批排版，讓 TextKit 每次只處理下一段已知字元，批次間讓主執行緒處理輸入。
            let count = min(Self.restorationLayoutBatch, length - first)
            layout.ensureLayout(forCharacterRange: NSRange(location: first, length: count))
            guard layout.firstUnlaidCharacterIndex() > first else { break }
            needsYield = true
        }
        if !Task.isCancelled { viewportToRestore = nil }
    }

    nonisolated func layoutManager(
        _ layoutManager: NSLayoutManager, didCompleteLayoutFor container: NSTextContainer?, atEnd: Bool
    ) {
        Task { @MainActor [weak self] in
            guard let self, text.showsLineNumbers else { return }
            needsLayout = true
        }
    }

    private func updateGutter() {
        gutter.isHidden = !text.showsLineNumbers
        guard text.showsLineNumbers else { return }
        let clip = scroll.contentView
        var rect = convert(clip.bounds, from: clip)
        rect.size.width = text.gutterWidth
        gutter.frame = rect
        gutter.labels = text.visibleLineNumbers(in: text.convert(clip.bounds, from: clip))
    }

    @objc private func scrollBoundsDidChange() {
        // 讓 AppKit 先完成捲動與文字排版，再取這一輪的可見行號。
        needsLayout = true
    }

    @objc private func scrollWillStartLiveScroll() { viewportToRestore = nil }

    @objc private func openFileExternally() { openExternally?() }
}
