import AppKit

/// 一個 Pane 要顯示的內容。
enum PaneContent {
    /// 執行中的終端機。
    case live(SessionID, TerminalSession)
    /// Session 尚未啟動或已結束，顯示提示與「重新啟動」按鈕。
    case stopped(SessionMetadata?)
}

/// 顯示目前 Tab 的所有 Pane 與分隔線。
///
/// 每個 Pane 畫成一張圓角卡片（標題列＋終端機），卡片之間與四周留 `PaneCard.gap` 的間隙，間隙就是可拖曳的分隔線。
/// Focus Mode（沒有標題列）不畫卡片，終端機滿版貼齊邊緣，窗格之間只留 1pt 分隔線。
///
/// 所有終端機 View 都是這個容器的直接子 View（扁平排版）：切換 Workspace 或 Tab 時只切換顯示與否、
/// 調整 frame，不會把 View 移到別的父 View。這樣 Shell 不受影響，焦點與輸入法狀態也不會遺失。
/// 不在畫面上的終端機會設定 `isVisible = false`，讓引擎暫停繪製。
@MainActor
final class TerminalAreaView: NSView, TerminalSplitBoundsProviding {
    var onDividerDrag: ((SplitTree.Path, Double) -> Void)?
    var onRestartPane: ((PaneID) -> Void)?
    var onPaneAction: ((PaneID, PaneHeaderAction) -> Void)?
    var onFilePaneResize: ((Double) -> Void)?
    /// 把窗格標題列或 Tab 拖到窗格的某一側時，交給它搬移。
    weak var dropHandler: TerminalDropHandling?

    private var hostedSessions: [SessionID: TerminalSession] = [:]
    private var placeholders: [PaneID: SessionPlaceholderView] = [:]
    private var headerViews: [PaneID: PaneHeaderView] = [:]
    /// 暫時用不到的標題列（例如切到別的 Workspace），隱藏起來留給下一個要顯示的窗格，不必重新建立。
    private var spareHeaderViews: [PaneHeaderView] = []
    private var dividerViews: [SplitTree.Path: SplitDividerView] = [:]
    private var unfocusedOverlays: [PaneID: UnfocusedPaneOverlayView] = [:]
    private var cardBorders: [PaneID: PaneBorderView] = [:]
    private let activePaneHalo = AccentHaloView()
    private(set) var filePaneView: FilePaneView?
    private var filePane: FilePaneState?
    private var filePaneFocused = false
    private var filePaneDivider: SplitDividerView?
    private let filePaneBorder = PaneBorderView()
    private var laidOutTerminalBounds: CGRect?
    var terminalBounds: CGRect { laidOutTerminalBounds ?? bounds }
    private var contrastOverride: Bool?
    var increasesContrast: Bool {
        get { contrastOverride ?? chromeIncreasesContrast }
        set {
            contrastOverride = newValue
            needsLayout = true
        }
    }
    private var displayed: (
        layout: SplitTree, panes: [PaneID: PaneContent], headers: [PaneID: PaneHeader], activePane: PaneID
    )?
    /// 最近一次排版的窗格位置，拖曳終端機時用來找放置區。
    private var displayedSplitLayout: SplitLayout?
    /// 拖曳終端機時標出放開後會佔的範圍；只在拖曳中加進畫面。
    private let dropPreview = DropPreviewView()

    /// 卡片與已結束窗格的背景色，通常是終端機主題的背景色；nil 表示使用主視窗的預設底色。卡片之間的間隙會再暗一些。
    ///
    /// 整個終端機區域的外觀跟著這個背景的亮度，而不是系統外觀：深色主題配淺色系統時，
    /// 標題列文字、卡片外框與間隙才會用深色模式的顏色，不會變成深字配深底。
    var paneBackground: NSColor? {
        didSet {
            appearance = paneBackground?.matchingAppearance
            applyBackground()
            placeholders.values.forEach { $0.paneBackground = paneBackground }
            (Array(headerViews.values) + spareHeaderViews).forEach { $0.paneBackground = paneBackground }
            // 非作用中窗格的遮罩顏色在排版時套用，主題改變後要重新排一次。
            needsLayout = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        applyBackground()
        // 終端機只註冊檔案、網址與文字，拖曳終端機時會往上交給這個容器。
        registerForDraggedTypes([TerminalTransfer.pasteboardType])
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    /// layer 的 CGColor 不會跟著淺色／深色模式更新，系統顏色要在外觀改變時重新套用。
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        needsLayout = true
        needsDisplay = true
    }

    private func applyBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (showsCards ? gapColor : paneBackground ?? MainWindowSurface.windowPanel).cgColor
        }
    }

    /// 有標題列時畫成卡片；Focus Mode 不傳標題列，維持滿版。
    private var showsCards: Bool { !(displayed?.headers.isEmpty ?? true) }

    /// 卡片間隙的顏色：比卡片背景暗一階，卡片的邊界才看得出來。深色模式要暗多一點才有差別。
    private var gapColor: NSColor {
        let cardBackground = paneBackground ?? MainWindowSurface.windowPanel
        if Chrome.isDark(effectiveAppearance) {
            return NSColor.black.withAlphaComponent(0.50).composited(over: cardBackground)
        }
        return cardBackground.blended(withFraction: 0.06, of: .black) ?? cardBackground
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TerminalAreaView 不支援從 Interface Builder 建立")
    }

    /// 顯示指定的版面；layout 為 nil 表示目前沒有 Tab。
    /// `headers` 中有資料的窗格會在頂端顯示標題列，終端機排在標題列下方；Focus Mode 時傳空的。
    /// `isLive` 用來找出已結束的終端機，把它們的 View 移除。
    func display(
        layout: SplitTree?,
        panes: [PaneID: PaneContent],
        headers: [PaneID: PaneHeader] = [:],
        activePane: PaneID?,
        isLive: (SessionID) -> Bool
    ) {
        removeEndedSessions(isLive: isLive)
        if let layout, let activePane {
            displayed = (layout, panes, headers, activePane)
        } else {
            displayed = nil
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func setFilePane(
        _ state: FilePaneState?, tabID: TabID?, focused: Bool, contents: FilePaneContents, observe: Bool,
        makeView: () -> FilePaneView
    ) {
        filePane = state
        filePaneFocused = focused
        guard let state, let tabID else {
            if let filePaneView, !filePaneView.isHidden { filePaneView.leave() }
            filePaneView?.isHidden = true
            return
        }
        let fileView: FilePaneView
        if let existing = filePaneView {
            fileView = existing
        } else {
            fileView = makeView()
            filePaneView = fileView
            addSubview(fileView)
        }
        fileView.configure(state, tabID: tabID, focused: focused, contents: contents, visible: observe)
        fileView.isHidden = false
    }

    /// 只更新已顯示的標題列內容（狀態變了），不動版面與終端機。
    func refreshHeaders(_ headers: [PaneID: PaneHeader], activePane: PaneID) {
        guard let current = displayed, !current.headers.isEmpty else { return }
        displayed = (current.layout, current.panes, headers, current.activePane)
        for (pane, view) in headerViews {
            guard let header = headers[pane] else { continue }
            view.update(header, isActive: pane == activePane && !filePaneFocused)
        }
    }

    /// 目前覆蓋變暗顏色的 Pane。
    var dimmedPanes: Set<PaneID> { Set(unfocusedOverlays.keys) }

    /// 目前作用中 Pane 放在版面中的終端機 View（用來判斷焦點是否已在這個終端機裡）。
    var activeTerminalView: NSView? { activeSession?.view }

    /// 目前作用中 Pane 要接收鍵盤焦點的 View。
    var activeTerminalFocusView: NSView? { activeSession?.focusView }

    private var activeSession: TerminalSession? {
        guard filePane?.isZoomed != true, let displayed,
              case .live(_, let session)? = displayed.panes[displayed.activePane] else { return nil }
        return session
    }

    override func layout() {
        super.layout()
        let area = showsCards ? bounds.insetBy(dx: PaneCard.gap, dy: PaneCard.gap) : bounds
        let divider = showsCards ? PaneCard.gap : 1
        let geometry = layoutFilePane(in: area, dividerWidth: divider)
        laidOutTerminalBounds = filePane == nil ? nil : geometry.terminal
        let visibleSessions = layoutDisplayedPanes(in: geometry.terminal, fileFrame: geometry.file, dividerWidth: divider)
        for (sessionID, session) in hostedSessions where !visibleSessions.contains(sessionID) {
            session.view.isHidden = true
            session.isVisible = false
        }
    }

    private func layoutFilePane(in rect: CGRect, dividerWidth: CGFloat) -> (terminal: CGRect?, file: CGRect?) {
        guard let filePane, let file = filePaneView else {
            filePaneDivider?.removeFromSuperview()
            return (rect, nil)
        }
        if filePane.isZoomed {
            filePaneDivider?.removeFromSuperview()
            file.frame = rect
            return (nil, rect)
        }
        let usable = max(rect.width - dividerWidth, 0)
        let terminalWidth = (usable * (1 - filePane.width)).rounded()
        let terminal = CGRect(x: rect.minX, y: rect.minY, width: terminalWidth, height: rect.height)
        let separator = CGRect(x: terminal.maxX, y: rect.minY, width: dividerWidth, height: rect.height)
        file.frame = CGRect(x: separator.maxX, y: rect.minY, width: usable - terminalWidth, height: rect.height)
        let divider = SplitLayout.Divider(
            path: [], axis: .horizontal, frame: separator,
            splitFrame: CGRect(x: rect.minX, y: rect.minY, width: usable, height: rect.height))
        let view = filePaneDivider ?? SplitDividerView(divider: divider)
        view.onDrag = { [weak self] _, ratio in self?.onFilePaneResize?(1 - ratio) }
        view.divider = divider
        view.drawsLine = !showsCards
        filePaneDivider = view
        if view.superview == nil { addSubview(view) }
        return (terminal, file.frame)
    }

    // MARK: - 拖曳終端機放到窗格旁

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDropPreview(for: sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDropPreview(for: sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropPreview.removeFromSuperview()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dropPreview.removeFromSuperview()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropPreview.removeFromSuperview()
        guard let (transfer, zone) = acceptableDrop(sender) else { return false }
        return dropHandler?.drop(transfer, at: zone.destination) ?? false
    }

    /// 拖曳中的是終端機、游標下有窗格，而且處理端接受放在那裡時，回傳要搬的終端機與放置區。
    private func acceptableDrop(_ info: any NSDraggingInfo) -> (TerminalTransfer, PaneDropZone)? {
        let location = convert(info.draggingLocation, from: nil)
        if filePane != nil, filePaneView?.frame.contains(location) == true { return nil }
        guard let transfer = TerminalTransfer(pasteboard: info.draggingPasteboard),
              let zone = displayedSplitLayout?.dropZone(at: location),
              dropHandler?.canDrop(transfer, at: zone.destination) == true else { return nil }
        return (transfer, zone)
    }

    private func updateDropPreview(for info: any NSDraggingInfo) -> NSDragOperation {
        guard let (_, zone) = acceptableDrop(info) else {
            dropPreview.removeFromSuperview()
            return []
        }
        dropPreview.frame = zone.previewFrame
        dropPreview.layer?.cornerRadius = showsCards ? PaneCard.cornerRadius : 0
        // 拖曳中可能重新排版（例如停在 Tab 上切換了 Tab），外框會被加到最上層，所以每次都確認預覽在最上面。
        if subviews.last !== dropPreview {
            addSubview(dropPreview, positioned: .above, relativeTo: nil)
        }
        return .move
    }

    // MARK: - 私有輔助

    /// 擺放目前 Tab 的 Pane 與分隔線，回傳畫面上可見的 Session。
    private func layoutDisplayedPanes(in area: CGRect?, fileFrame: CGRect?, dividerWidth: CGFloat) -> Set<SessionID> {
        if displayed != nil { applyBackground() }
        guard let displayed, let area else {
            displayedSplitLayout = nil
            dividerViews.values.forEach { $0.removeFromSuperview() }
            dividerViews.removeAll()
            placeholders.values.forEach { $0.removeFromSuperview() }
            placeholders.removeAll()
            updateHeaderViews(frames: [:], headers: [:], activePane: nil)
            updateUnfocusedOverlays(frames: [:], panes: [:], hasHeader: [:], activePane: nil)
            updateCardBorders(frames: [:], activePane: nil, fileFrame: fileFrame)
            return []
        }

        let layout = displayed.layout.layout(in: area, dividerThickness: dividerWidth)
        let activePane = filePaneFocused ? nil : displayed.activePane
        displayedSplitLayout = layout
        var visibleSessions = Set<SessionID>()
        var visiblePlaceholders = Set<PaneID>()
        var contentFrames: [PaneID: CGRect] = [:]

        var hasHeader: [PaneID: Bool] = [:]
        for (pane, paneFrame) in layout.paneFrames {
            let paneHasHeader = displayed.headers[pane] != nil
            hasHeader[pane] = paneHasHeader
            let frame = paneHasHeader ? Self.contentFrame(below: paneFrame) : paneFrame
            contentFrames[pane] = frame
            switch displayed.panes[pane] ?? .stopped(nil) {
            case .live(let sessionID, let session):
                host(session, as: sessionID)
                bindContextMenu(to: session, pane: pane, sessionID: sessionID)
                session.view.frame = frame
                roundCardCorners(of: session.view, hasHeader: paneHasHeader)
                session.view.isHidden = false
                session.isVisible = true
                visibleSessions.insert(sessionID)
            case .stopped(let metadata):
                let placeholder = placeholders[pane] ?? makePlaceholder(for: pane)
                placeholder.update(metadata: metadata)
                placeholder.frame = frame
                roundCardCorners(of: placeholder, hasHeader: paneHasHeader)
                visiblePlaceholders.insert(pane)
            }
        }
        for (pane, placeholder) in placeholders where !visiblePlaceholders.contains(pane) {
            placeholder.removeFromSuperview()
            placeholders.removeValue(forKey: pane)
        }

        updateHeaderViews(frames: layout.paneFrames, headers: displayed.headers, activePane: activePane)
        updateDividerViews(layout.dividers)
        updateUnfocusedOverlays(
            frames: contentFrames, panes: displayed.panes, hasHeader: hasHeader, activePane: activePane)
        updateCardBorders(frames: layout.paneFrames, activePane: activePane, fileFrame: fileFrame)
        return visibleSessions
    }

    /// 有標題列時標題列負責卡片上方的圓角，終端機只圓下方；Focus Mode 不做圓角。
    private func roundCardCorners(of view: NSView, hasHeader: Bool) {
        view.roundCorners(top: showsCards && !hasHeader, bottom: showsCards)
    }

    /// 窗格扣掉頂端標題列後，留給終端機的範圍。窗格比標題列還矮時終端機高度為 0。
    private static func contentFrame(below paneFrame: CGRect) -> CGRect {
        let headerHeight = min(PaneHeaderView.height, paneFrame.height)
        return CGRect(
            x: paneFrame.minX, y: paneFrame.minY + headerHeight,
            width: paneFrame.width, height: paneFrame.height - headerHeight)
    }

    /// 依 PaneID 重複使用標題列，只更新位置與內容；不在畫面上或沒有標題資料的窗格，標題列收進備用池。
    ///
    /// 建立標題列的成本不低（按鈕要計算尺寸），切換 Workspace 時若每次重建，連續切換會明顯卡頓。
    private func updateHeaderViews(frames: [PaneID: CGRect], headers: [PaneID: PaneHeader], activePane: PaneID?) {
        for (pane, view) in headerViews where frames[pane] == nil || headers[pane] == nil {
            view.isHidden = true
            headerViews.removeValue(forKey: pane)
            spareHeaderViews.append(view)
        }
        for (pane, paneFrame) in frames {
            guard let header = headers[pane] else { continue }
            let view = headerViews[pane] ?? takeHeaderView(for: pane)
            view.setCompactActions(filePane != nil && paneFrame.width < 184)
            view.update(header, isActive: pane == activePane)
            view.frame = CGRect(
                x: paneFrame.minX, y: paneFrame.minY,
                width: paneFrame.width, height: min(PaneHeaderView.height, paneFrame.height))
        }
    }

    private func takeHeaderView(for pane: PaneID) -> PaneHeaderView {
        let view = spareHeaderViews.popLast() ?? makeHeaderView(for: pane)
        view.assign(to: pane)
        view.isHidden = false
        headerViews[pane] = view
        return view
    }

    private func makeHeaderView(for pane: PaneID) -> PaneHeaderView {
        let view = PaneHeaderView(pane: pane)
        view.paneBackground = paneBackground
        // 標題列會被重複用在不同窗格上，按下時才查目前屬於哪個窗格。
        view.onAction = { [weak self, weak view] action in
            guard let self, let view,
                  let pane = self.headerViews.first(where: { $0.value === view })?.key else { return }
            self.onPaneAction?(pane, action)
        }
        // 放在最底層，理由同 makePlaceholder；標題列與終端機不重疊，彼此的順序不影響。
        addSubview(view, positioned: .below, relativeTo: nil)
        return view
    }

    private func host(_ session: TerminalSession, as sessionID: SessionID) {
        guard hostedSessions[sessionID] == nil else { return }
        hostedSessions[sessionID] = session
        // 放在最底層，理由同 makePlaceholder。
        addSubview(session.view, positioned: .below, relativeTo: nil)
    }

    private func bindContextMenu(to session: TerminalSession, pane: PaneID, sessionID: SessionID) {
        session.makeContextMenu = { [weak self, weak session] request in
            guard let self, let session, !session.view.isHiddenOrHasHiddenAncestor,
                  case .live(sessionID, _)? = self.displayed?.panes[pane] else { return nil }
            return TerminalContextMenu.make(for: session, pane: pane, in: self, request: request)
        }
    }

    @objc func performContextMenuCommand(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? TerminalContextMenu.SessionCommand else { return }
        action.session?.perform(action.command)
    }

    @objc func performContextMenuPaneAction(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? TerminalContextMenu.PaneCommand,
              case .live? = displayed?.panes[command.pane] else { return }
        onPaneAction?(command.pane, command.action)
    }

    private func removeEndedSessions(isLive: (SessionID) -> Bool) {
        for (sessionID, session) in hostedSessions where !isLive(sessionID) {
            session.view.removeFromSuperview()
            hostedSessions.removeValue(forKey: sessionID)
        }
    }

    /// 依 path 重複使用分隔線 View，只更新位置。
    /// 拖曳中每次調整比例都會重新排版，若重建 View，正在接收滑鼠事件的分隔線會被移除，拖曳就會中斷。
    private func updateDividerViews(_ dividers: [SplitLayout.Divider]) {
        let currentPaths = Set(dividers.map(\.path))
        for (path, view) in dividerViews where !currentPaths.contains(path) {
            view.removeFromSuperview()
            dividerViews.removeValue(forKey: path)
        }
        for divider in dividers {
            let view = dividerViews[divider.path] ?? makeDividerView(divider)
            view.divider = divider
            view.drawsLine = !showsCards
        }
    }

    private func makeDividerView(_ divider: SplitLayout.Divider) -> SplitDividerView {
        let view = SplitDividerView(divider: divider)
        view.onDrag = { [weak self] path, ratio in self?.onDividerDrag?(path, ratio) }
        addSubview(view)
        dividerViews[divider.path] = view
        return view
    }

    private func makePlaceholder(for pane: PaneID) -> SessionPlaceholderView {
        let placeholder = SessionPlaceholderView()
        placeholder.paneBackground = paneBackground
        placeholder.onRestart = { [weak self] in self?.onRestartPane?(pane) }
        // 放在最底層：分隔線不再每次重建，之後才加入的 Pane 不能蓋住既有的分隔線。
        addSubview(placeholder, positioned: .below, relativeTo: nil)
        placeholders[pane] = placeholder
        return placeholder
    }

    /// 有多個 Pane 時，在非作用中的終端機上覆蓋半透明顏色（Ghostty 的 `unfocused-split-opacity`）。
    private func updateUnfocusedOverlays(
        frames: [PaneID: CGRect], panes: [PaneID: PaneContent], hasHeader: [PaneID: Bool], activePane: PaneID?
    ) {
        var shown = Set<PaneID>()
        if frames.count > 1 {
            for (pane, frame) in frames where pane != activePane {
                guard case .live(_, let session)? = panes[pane], let color = session.unfocusedPaneOverlay else {
                    continue
                }
                let overlay = unfocusedOverlays[pane] ?? UnfocusedPaneOverlayView()
                unfocusedOverlays[pane] = overlay
                overlay.layer?.backgroundColor = color.cgColor
                overlay.frame = frame
                roundCardCorners(of: overlay, hasHeader: hasHeader[pane] == true)
                addSubview(overlay, positioned: .above, relativeTo: session.view)
                shown.insert(pane)
            }
        }
        for (pane, overlay) in unfocusedOverlays where !shown.contains(pane) {
            overlay.removeFromSuperview()
            unfocusedOverlays.removeValue(forKey: pane)
        }
    }

    /// 每張卡片都有細外框；有多個 Pane 時，作用中的那張改用強調色標示。Focus Mode 只留作用中窗格的強調外框。
    private func updateCardBorders(frames: [PaneID: CGRect], activePane: PaneID?, fileFrame: CGRect?) {
        let highlightsActivePane = frames.count > 1 || fileFrame != nil
        let activeFrame = filePaneFocused ? fileFrame : activePane.flatMap { frames[$0] }
        if showsCards, highlightsActivePane, !increasesContrast, let card = activeFrame {
            // 排好窗格後再把光暈放到底層，遮住所有窗格內側，避免半透明背景透出青色。
            if subviews.first !== activePaneHalo { addSubview(activePaneHalo, positioned: .below, relativeTo: nil) }
            activePaneHalo.apply(card: card, cornerRadius: PaneCard.cornerRadius, in: bounds, style: .pane,
                                 appearance: effectiveAppearance, increasesContrast: increasesContrast)
            let cards = Array(frames.values) + (fileFrame.map { [$0] } ?? [])
            activePaneHalo.maskShadow(in: bounds, excluding: cards, cornerRadius: PaneCard.cornerRadius)
        } else {
            activePaneHalo.removeFromSuperview()
        }
        let framed = frames.filter { pane, _ in showsCards || (highlightsActivePane && pane == activePane) }
        for (pane, border) in cardBorders where framed[pane] == nil {
            border.removeFromSuperview()
            cardBorders.removeValue(forKey: pane)
        }
        for (pane, frame) in framed {
            let border = cardBorders[pane] ?? PaneBorderView()
            cardBorders[pane] = border
            border.frame = frame
            let appearance = effectiveAppearance
            appearance.performAsCurrentDrawingAppearance {
                border.apply(highlighted: highlightsActivePane && pane == activePane,
                             showsCards: showsCards, background: paneBackground ?? MainWindowSurface.windowPanel,
                             appearance: appearance,
                             increasesContrast: increasesContrast)
            }
            // 外框蓋在終端機與變暗覆蓋層上面，才不會被終端機的圓角裁掉。
            addSubview(border, positioned: .above, relativeTo: nil)
        }
        if let fileFrame, let file = filePaneView {
            file.roundCorners(top: showsCards, bottom: showsCards)
            filePaneBorder.frame = fileFrame
            effectiveAppearance.performAsCurrentDrawingAppearance {
                filePaneBorder.apply(highlighted: filePaneFocused, showsCards: showsCards,
                                     background: file.background, appearance: effectiveAppearance,
                                     increasesContrast: increasesContrast)
            }
            addSubview(filePaneBorder, positioned: .above, relativeTo: nil)
        } else {
            filePaneBorder.removeFromSuperview()
        }
    }
}

/// 卡片外框；不攔截滑鼠事件。
final class PaneBorderView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PaneBorderView 不支援從 Interface Builder 建立")
    }

    func apply(highlighted: Bool, showsCards: Bool, background: NSColor,
               appearance: NSAppearance, increasesContrast: Bool) {
        let cornerRadius = showsCards ? PaneCard.cornerRadius : 0
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = highlighted && (!showsCards || increasesContrast) ? 2 : 1
        let paletteAppearance = background.matchingAppearance ?? appearance
        layer?.borderColor = highlighted
            ? TechAccent.border(against: background, in: paletteAppearance).cgColor
            : NSColor.separatorColor.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 拖曳終端機時標出放開後會佔的範圍：強調色的半透明底加外框。不攔截滑鼠事件。
private final class DropPreviewView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DropPreviewView 不支援從 Interface Builder 建立")
    }

    override var wantsUpdateLayer: Bool { true }

    /// layer 的 CGColor 不會跟著淺色／深色模式更新，在這裡依目前外觀重新套用。
    override func updateLayer() {
        layer?.backgroundColor = TechAccent.color.withAlphaComponent(0.2).cgColor
        layer?.borderColor = TechAccent.color.withAlphaComponent(0.8).cgColor
        layer?.borderWidth = 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 非作用中窗格的變暗覆蓋層；不攔截滑鼠事件，點擊仍會讓下方的終端機取得焦點。
private final class UnfocusedPaneOverlayView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("UnfocusedPaneOverlayView 不支援從 Interface Builder 建立")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 窗格之間可拖曳的分隔，拖曳時回報新的分割比例。卡片模式不畫線，間隙露出的底色就是分隔。
@MainActor
final class SplitDividerView: NSView {
    var onDrag: ((SplitTree.Path, Double) -> Void)?
    var drawsLine = false {
        didSet {
            guard drawsLine != oldValue else { return }
            needsDisplay = true
        }
    }
    var divider: SplitLayout.Divider {
        didSet {
            guard divider != oldValue else { return }
            frame = Self.grabFrame(for: divider)
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    /// 可拖曳範圍比分隔再寬一點，方便滑鼠抓取。
    private static let grabOutset: CGFloat = 3

    init(divider: SplitLayout.Divider) {
        self.divider = divider
        super.init(frame: Self.grabFrame(for: divider))
    }

    private static func grabFrame(for divider: SplitLayout.Divider) -> CGRect {
        divider.axis == .horizontal
            ? divider.frame.insetBy(dx: -grabOutset, dy: 0)
            : divider.frame.insetBy(dx: 0, dy: -grabOutset)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SplitDividerView 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard drawsLine else { return }
        NSColor.separatorColor.setFill()
        let line = divider.axis == .horizontal
            ? NSRect(x: Self.grabOutset, y: 0, width: divider.frame.width, height: bounds.height)
            : NSRect(x: 0, y: Self.grabOutset, width: bounds.width, height: divider.frame.height)
        line.fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: divider.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let container = superview else { return }
        let location = container.convert(event.locationInWindow, from: nil)
        onDrag?(divider.path, divider.ratio(forDragLocation: location))
    }
}
