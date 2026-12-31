import AppKit

/// 顯示唯讀檔案內容。檔案換名後以路徑重新查詢，沒有開著的描述子需要保留。
@MainActor
final class FilePaneView: NSView, NSTextViewDelegate, NSLayoutManagerDelegate {
    let header = FilePaneHeaderView()
    let scroll: NSScrollView = FilePaneScrollView()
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
    private var queuedPreparation: RenderPreparation?
    private var rendered: RenderInput?
    private var renderedPreview: GitLabMarkdown.Prepared?
    private var requested: RenderInput?
    private var viewportToRestore: CGPoint?
    private var documentStorage: NSTextStorage?
    private static let viewportLayoutThreshold = 64 * 1024
    private static let restorationLayoutBatch = 16_384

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

    private struct RenderPreparation: Sendable {
        let input: RenderInput
        let task: Task<Prepared, Never>

        init(_ input: RenderInput) {
            self.input = input
            task = Task.detached(priority: .userInitiated) { () -> Prepared in
                switch input.mode {
                case .preview: .preview(GitLabMarkdown.prepare(input.text, trimOnlyBareWebLinks: true))
                case .source: .source(FilePaneSourceLayout(input.text, path: input.path))
                }
            }
        }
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
        queuedPreparation?.task.cancel()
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
            clearDocument()
            viewportToRestore = contents.viewport == .zero ? nil : contents.viewport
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
        clearDocument()
        contents = FilePaneContents()
        tabID = nil
        state = nil
    }

    private func clearDocument() {
        rendered = nil
        renderedPreview = nil
        viewportToRestore = nil
        if scroll.isFindBarVisible, containsKeyboardFocus {
            window?.makeFirstResponder(nil)
        }
        scroll.isFindBarVisible = false
        scroll.contentView.scroll(to: .zero)
        replaceText(NSTextStorage(), lineStarts: [], sparseLayout: false, preservingSelection: false)
    }

    private func saveViewport() {
        guard let tabID, let state else { return }
        onSaveViewport?(viewportToRestore ?? scroll.contentView.bounds.origin, tabID, state.path)
    }

    func stop() {
        observing?.cancel()
        observing = nil
        cancelRendering()
        requested = nil
    }

    private func cancelRendering() {
        rendering?.cancel()
        rendering = nil
        renderRequest = nil
        preparing = nil
        queuedPreparation?.task.cancel()
        queuedPreparation = nil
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
            cancelRendering()
            rendered = nil
            renderedPreview = nil
            viewportToRestore = nil
            scroll.contentView.scroll(to: .zero)
            replaceText(NSTextStorage(), lineStarts: [], sparseLayout: false)
            return
        }
        // 同一檔案連續改寫時，先顯示處理中的版本，再接最近收到的版本。
        if let preparing, preparing.path == input.path, preparing.mode == input.mode {
            // 離屏排版期間先解析下一版，只保留最新一份待處理的內容。
            queuedPreparation?.task.cancel()
            queuedPreparation = input == preparing ? nil : RenderPreparation(input)
            return
        }
        cancelRendering()
        guard input != rendered else { return }
        startRender(input)
    }

    private func startRender(_ input: RenderInput) {
        let request = UUID()
        renderRequest = request
        preparing = input
        let preparation: Task<Prepared, Never>
        if let queuedPreparation, queuedPreparation.input == input {
            preparation = queuedPreparation.task
        } else {
            queuedPreparation?.task.cancel()
            preparation = RenderPreparation(input).task
        }
        queuedPreparation = nil
        rendering = Task { [weak self] in
            let prepared = await withTaskCancellationHandler {
                await preparation.value
            } onCancel: {
                preparation.cancel()
            }
            guard !Task.isCancelled, let self, renderRequest == request else { return }
            let attributed: NSAttributedString?
            let sparseLayout = input.text.utf8.count > Self.viewportLayoutThreshold
            let lineStarts: [Int]
            switch prepared {
            case .preview(let markdown):
                if let renderedPreview, replacePreviewTail(from: renderedPreview, to: markdown) {
                    attributed = nil
                } else {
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
                }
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
            if let attributed {
                await present(NSTextStorage(attributedString: attributed), lineStarts: lineStarts, sparseLayout: sparseLayout)
            }
            guard renderRequest == request else { return }
            rendered = input
            if sparseLayout, case .preview(let preview) = prepared {
                renderedPreview = preview
            } else {
                renderedPreview = nil
            }
            preparing = nil
            renderRequest = nil
            rendering = nil
            if let requested, requested != input { startRender(requested) }
        }
    }

    private func replacePreviewTail(from previous: GitLabMarkdown.Prepared, to next: GitLabMarkdown.Prepared) -> Bool {
        guard viewportToRestore == nil, scroll.contentView.bounds.minY > 0,
              let change = GitLabMarkdown.changedFinalParagraph(from: previous, to: next),
              let storage = text.textStorage, let layout = text.layoutManager, let container = text.textContainer else { return false }
        let length = change.old.utf16.count
        let start = storage.length - length
        guard length > 0, start > 0, storage.mutableString.substring(from: start) == change.old else { return false }

        // 只有 Markdown 前面的解析結果完全相同，且末段在目前畫面外，才沿用已完成的排版。
        let clip = scroll.contentView
        let visible = text.convert(clip.bounds, from: clip)
            .offsetBy(dx: -text.textContainerOrigin.x, dy: -text.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
        guard glyphs.location != NSNotFound, glyphs.length > 0,
              NSMaxRange(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) < start else { return false }

        let tail = NSRange(location: start, length: length)
        let attributes = storage.attributes(at: start, effectiveRange: nil)
        let replacement = NSAttributedString(string: change.new, attributes: attributes)
        text.replaceDocument(preservingSelection: true, length: start + replacement.length) {
            storage.replaceCharacters(in: tail, with: replacement)
        }
        return true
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

    private func replaceText(
        _ storage: NSTextStorage, lineStarts: [Int], sparseLayout: Bool, preservingSelection: Bool = true
    ) {
        // 換新 storage 會丟棄舊文件的字形快取，避免對已排到深處的舊段落逐一做失效處理。
        text.replaceDocument(preservingSelection: preservingSelection, length: storage.length) {
            text.layoutManager?.replaceTextStorage(storage)
            documentStorage = storage
            text.setLineNumbers(lineStarts, sparseLayout: sparseLayout)
        }
        invalidateGutter(for: lineStarts)
    }

    private func present(_ storage: NSTextStorage, lineStarts: [Int], sparseLayout: Bool) async {
        let clip = scroll.contentView
        if (viewportToRestore ?? clip.bounds.origin).y == 0 {
            replaceText(storage, lineStarts: lineStarts, sparseLayout: sparseLayout)
            return
        }
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = sparseLayout
        layout.backgroundLayoutEnabled = false
        let container = NSTextContainer(size: CGSize(width: text.containerWidth(for: lineStarts.count),
                                                      height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var canAdvance = true

        while !Task.isCancelled {
            // 舊文件仍可操作。每批讀取最新位置與寬度，使用者捲動時不拉回原位。
            let origin = viewportToRestore ?? clip.bounds.origin
            let width = text.containerWidth(for: lineStarts.count)
            if container.size.width != width { container.size.width = width }
            let first = layout.firstUnlaidCharacterIndex()
            let atEnd = !canAdvance || first >= storage.length
            let laidHeight = FilePaneTextView.laidOutHeight(in: container, inset: text.textContainerInset.height)
            if origin.y == 0 || atEnd || laidHeight >= origin.y + clip.bounds.height {
                let height = max(laidHeight, clip.bounds.height)
                let y = min(origin.y, max(0, height - clip.bounds.height))
                let target = CGPoint(x: origin.x, y: y)
                // 若檔案縮短，先把座標限在新版已排好的範圍，再於同一輪掛上離屏結果。
                if clip.bounds.minY > y { clip.scroll(to: target) }
                text.replaceDocument(preservingSelection: true, length: storage.length) {
                    text.attachPreparedContainer(container, lineStarts: lineStarts)
                    documentStorage = storage
                }
                if atEnd || text.frame.height < height {
                    text.setFrameSize(CGSize(width: text.frame.width, height: height))
                }
                clip.scroll(to: target)
                scroll.reflectScrolledClipView(clip)
                viewportToRestore = nil
                layout.delegate = self
                layout.backgroundLayoutEnabled = true
                invalidateGutter(for: lineStarts)
                return
            }
            // 沿新版文字順序分批排版，讓 TextKit 每次只處理下一段已知字元，批次間讓主執行緒處理輸入。
            let count = min(Self.restorationLayoutBatch, storage.length - first)
            layout.ensureLayout(forCharacterRange: NSRange(location: first, length: count))
            canAdvance = layout.firstUnlaidCharacterIndex() > first
            do {
                try await Task.sleep(for: .milliseconds(1))
            } catch {
                return
            }
        }
    }

    private func invalidateGutter(for lineStarts: [Int]) {
        gutter.labels = []
        gutter.isHidden = lineStarts.isEmpty
        needsLayout = true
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
        if scroll.contentView.bounds.minY > 0 { viewportToRestore = nil }
        needsLayout = true
    }

    @objc private func scrollWillStartLiveScroll() { viewportToRestore = nil }

    @objc private func openFileExternally() { openExternally?() }
}

@MainActor
private final class FilePaneScrollView: NSScrollView {
    private var focusObservation: NSKeyValueObservation?
    private weak var previousFocus: NSView?

    override var isFindBarVisible: Bool {
        get { super.isFindBarVisible }
        set {
            let wasVisible = super.isFindBarVisible
            if !newValue, wasVisible {
                let target = focusAfterClosingFindBar
                focusObservation = nil
                previousFocus = nil
                super.isFindBarVisible = false
                if let target, !target.isHiddenOrHasHiddenAncestor, target.window === window {
                    window?.makeFirstResponder(target)
                }
                return
            }
            super.isFindBarVisible = newValue
            if newValue, !wasVisible {
                focusObservation = window?.observe(\.firstResponder, options: [.prior]) { [weak self] window, change in
                    guard change.isPrior else { return }
                    MainActor.assumeIsolated {
                        guard let self, let focus = self.focusView(in: window),
                              !focus.isHiddenOrHasHiddenAncestor, focus.window === window else { return }
                        self.previousFocus = focus
                        RunLoop.afterCurrentEvent { [weak self] in self?.previousFocus = nil }
                    }
                }
            }
        }
    }

    private var focusAfterClosingFindBar: NSView? {
        guard let window, let bar = findBarView else { return nil }
        let focus = focusView(in: window)
        if focus?.isDescendant(of: bar) == true { return documentView }
        // AppKit 可能在隱藏搜尋列前就把焦點交給隱藏的 View，這時接回剛才的焦點。
        guard let focus, focus.isHiddenOrHasHiddenAncestor || focus.window !== window,
              let previousFocus else { return nil }
        return previousFocus.isDescendant(of: bar) ? documentView : previousFocus
    }

    private func focusView(in window: NSWindow) -> NSView? {
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            return editor.delegate as? NSView
        }
        return window.firstResponder as? NSView
    }
}
