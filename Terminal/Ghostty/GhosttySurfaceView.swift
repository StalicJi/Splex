// 嵌入 libghostty surface 的 AppKit View：負責把鍵盤、IME、滑鼠、尺寸、焦點、複製貼上與拖放事件
// 轉交給 libghostty。繪製由 libghostty 的 Metal renderer 直接在這個 View 的 layer 上完成。
//
// 鍵盤與 IME 的處理流程改寫自 Ghostty macOS App（MIT License, Copyright (c) 2024 Mitchell Hashimoto,
// Ghostty contributors）：macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift。
// 授權全文見 THIRD_PARTY_NOTICES.md。

import AppKit
import GhosttyKit

@MainActor
final class GhosttySurfaceView: NSView, NSUserInterfaceValidations {
    private var surface: ghostty_surface_t?
    private var trackingArea: NSTrackingArea?
    private var cursor: NSCursor = .iBeam
    private var screenObserver: NSObjectProtocol?
    private var focusObservers: [NSObjectProtocol] = []
    private var focusTracker = SurfaceFocusTracker()
    /// becomeFirstResponder 執行當下 window.firstResponder 還沒換成自己，所以另外記錄。
    private var isSurfaceFirstResponder = false

    /// 取得鍵盤焦點時呼叫，讓 Session 通知上層更新目前作用中的 Pane。
    var onBecomeFirstResponder: (() -> Void)?
    /// 從別的 App 切回 Splex 時呼叫，讓搜尋中的 controller 重新讀尋找剪貼簿。只在 View 放進視窗後才會觸發。
    var onApplicationDidBecomeActive: (() -> Void)?
    /// 使用者把輸入送進終端機時呼叫：按鍵（只按修飾鍵不算）、貼上、拖放。
    var onUserInput: (() -> Void)?
    private(set) var hasUserInteraction = false
    var makeContextMenu: ((_ link: TerminalLink?, _ hadSelection: Bool) -> NSMenu?)?
    var standardPasteboardOverride: NSPasteboard?

    private var selectionBeforeRightClick: Bool?
    private var rightClickBypassedCapture = false

    var pathQuery = TerminalPathQuery()
    var pathForegroundPID: (() -> pid_t?)?
    var openPath: ((String) -> Void)?
    var hoveredLink: String?
    private var ownsLeftButton = false
    private var previousLeftWasOwned = false
    private var pendingPath: (path: String, location: NSPoint)?
    var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }

    func cancelPathClick(clearHover: Bool = false) {
        pendingPath = nil
        previousLeftWasOwned = false
        if clearHover { hoveredLink = nil }
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelPathClick()
    }

    var hasSurface: Bool { surface != nil }

    var hasSelection: Bool {
        guard let surface else { return false }
        return ghostty_surface_has_selection(surface)
    }

    /// 非 nil 表示正在 keyDown 中；interpretKeyEvents 產生的文字先累積在這裡，再隨按鍵事件一起送出。
    private var keyTextAccumulator: [String]?
    /// IME 組字中的文字（例如注音、日文輸入法的候選字）。
    private var markedText = NSMutableAttributedString()

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(TerminalDropContent.acceptedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GhosttySurfaceView 不支援從 Interface Builder 建立")
    }

    func attach(_ surface: ghostty_surface_t) {
        self.surface = surface
        // libghostty 的 layer 以 top-left 對齊、不縮放內容；新尺寸的畫面還沒畫好前，舊畫面可能比 View 大。
        // 裁切在 View 範圍內，避免畫到分隔線與相鄰窗格上。
        layer?.masksToBounds = true
        updateSurfaceSize()
        updateSurfaceFocus()
    }

    /// 在 surface 被釋放前呼叫，之後所有事件都不再轉送。
    func detachSurface() {
        cancelPathClick(clearHover: true)
        ownsLeftButton = false
        surface = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        removeFocusObservers()
    }

    // MARK: - 尺寸、縮放與螢幕

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurfaceSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window {
            // 由 libghostty 自行處理解析度，關閉 Core Animation 的縮放動畫以免畫面閃爍。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = window.backingScaleFactor
            CATransaction.commit()
        }
        guard let surface, frame.width > 0, frame.height > 0 else { return }
        let backingFrame = convertToBacking(frame)
        ghostty_surface_set_content_scale(
            surface, backingFrame.width / frame.width, backingFrame.height / frame.height)
        updateSurfaceSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelPathClick()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        observeFocusChanges()
        guard let window else { return }
        updateDisplayID()
        viewDidChangeBackingProperties()
        // 視窗移到其他螢幕時更新 display id，讓 renderer 使用正確的更新頻率。
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDisplayID() }
        }
    }

    private func updateSurfaceSize() {
        guard let surface else { return }
        // libghostty 需要實際的像素尺寸（framebuffer size），不是 point。
        let backingSize = convertToBacking(bounds.size)
        guard backingSize.width > 0, backingSize.height > 0 else { return }
        ghostty_surface_set_size(surface, UInt32(backingSize.width), UInt32(backingSize.height))
    }

    private func updateDisplayID() {
        guard let surface,
              let screenNumber = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                as? NSNumber
        else { return }
        ghostty_surface_set_display_id(surface, screenNumber.uint32Value)
    }

    // MARK: - 焦點

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isSurfaceFirstResponder = true
            updateSurfaceFocus()
            if surface != nil { onBecomeFirstResponder?() }
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            isSurfaceFirstResponder = false
            updateSurfaceFocus()
        }
        return accepted
    }

    /// 視窗失去 key 狀態、切到別的 App 時 first responder 不會變，要另外監聽才能讓 surface 知道失去焦點。
    private func observeFocusChanges() {
        removeFocusObservers()
        let center = NotificationCenter.default
        var names: [(Notification.Name, AnyObject?)] = [
            (NSApplication.didBecomeActiveNotification, nil),
            (NSApplication.didResignActiveNotification, nil),
        ]
        if let window {
            names.append((NSWindow.didBecomeKeyNotification, window))
            names.append((NSWindow.didResignKeyNotification, window))
        }
        focusObservers = names.map { name, object in
            center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == NSWindow.didResignKeyNotification { self?.cancelPathClick() }
                    self?.updateSurfaceFocus()
                    if name == NSApplication.didBecomeActiveNotification {
                        self?.onApplicationDidBecomeActive?()
                    }
                }
            }
        }
        updateSurfaceFocus()
    }

    private func removeFocusObservers() {
        focusObservers.forEach(NotificationCenter.default.removeObserver)
        focusObservers = []
    }

    private func updateSurfaceFocus() {
        guard let surface else { return }
        let inputs = SurfaceFocusInputs(
            isFirstResponder: isSurfaceFirstResponder,
            isWindowKey: window?.isKeyWindow ?? false,
            isAppActive: NSApp.isActive)
        if let isFocused = focusTracker.update(inputs) {
            ghostty_surface_set_focus(surface, isFocused)
        }
    }

    // MARK: - 游標

    func setCursorShape(_ shape: ghostty_action_mouse_shape_e) {
        cursor = switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_COL_RESIZE: .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: .resizeUpDown
        default: .arrow
        }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: - 滑鼠

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseDown(with event: NSEvent) {
        hasUserInteraction = true
        pendingPath = nil
        ownsLeftButton = false
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        if modifiers == .command, pressedMouseButtons() & ~1 == 0 {
            if event.clickCount > 1 {
                ownsLeftButton = previousLeftWasOwned
            } else if event.clickCount == 1,
                      let path = pathQuery.lookup(sample: { pathSample(for: event) }) {
                pendingPath = (path, event.locationInWindow)
                ownsLeftButton = true
            }
        }
        previousLeftWasOwned = ownsLeftButton
        if !ownsLeftButton { sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, event: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if ownsLeftButton {
            ownsLeftButton = false
            let pending = pendingPath
            pendingPath = nil
            if let pending, hypot(event.locationInWindow.x - pending.location.x,
                                  event.locationInWindow.y - pending.location.y) < 4 { openPath?(pending.path) }
            return
        }
        sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, event: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        hasUserInteraction = true
        window?.makeFirstResponder(self)
        let captured = isMouseCaptured
        rightClickBypassedCapture = captured && canShowContextMenu(for: event, mouseCaptured: captured)
        if rightClickBypassedCapture {
            super.rightMouseDown(with: event)
            return
        }

        let hadSelection = hasSelection
        sendMousePosition(for: event)
        if !sendMouseButton(GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT, event: event) {
            // Ghostty 可能在右鍵按下時選字，選單的啟用狀態仍依按下前的選取範圍。
            selectionBeforeRightClick = hadSelection
            defer { selectionBeforeRightClick = nil }
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        if rightClickBypassedCapture {
            rightClickBypassedCapture = false
            return
        }
        if !sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT, event: event) {
            super.rightMouseUp(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if event.type == .rightMouseDown { hasUserInteraction = true }
        guard event.type == .rightMouseDown, hasSurface, let makeContextMenu,
              canShowContextMenu(for: event, mouseCaptured: isMouseCaptured) else { return nil }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        return makeContextMenu(link(at: point), selectionBeforeRightClick ?? hasSelection)
    }

    private var isMouseCaptured: Bool {
        surface.map(ghostty_surface_mouse_captured) ?? false
    }

    private func canShowContextMenu(for event: NSEvent, mouseCaptured: Bool) -> Bool {
        !mouseCaptured || event.modifierFlags.contains(.shift)
    }

    override func otherMouseDown(with event: NSEvent) {
        hasUserInteraction = true
        let button = GhosttyInput.mouseButton(fromButtonNumber: event.buttonNumber)
        sendMouseButton(GHOSTTY_MOUSE_PRESS, button: button, event: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        let button = GhosttyInput.mouseButton(fromButtonNumber: event.buttonNumber)
        sendMouseButton(GHOSTTY_MOUSE_RELEASE, button: button, event: event)
    }

    override func mouseMoved(with event: NSEvent) {
        sendMousePosition(for: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !ownsLeftButton else { return }
        sendMousePosition(for: event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        sendMousePosition(for: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        sendMousePosition(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        sendMousePosition(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        // 拖曳選取中離開 View 時仍要持續回報位置，因此只在沒有按鍵按下時通知「游標離開」。
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, GhosttyInput.mods(from: event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        hasUserInteraction = true
        guard let surface else { return }
        var deltaX = event.scrollingDeltaX
        var deltaY = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            // 與 Ghostty 一致：觸控板的捲動量放大兩倍，手感較接近原生 App。
            deltaX *= 2
            deltaY *= 2
        }
        ghostty_surface_mouse_scroll(surface, deltaX, deltaY, GhosttyInput.scrollMods(for: event))
    }

    @discardableResult
    private func sendMouseButton(
        _ state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e,
        event: NSEvent
    ) -> Bool {
        guard let surface else { return false }
        return ghostty_surface_mouse_button(surface, state, button, GhosttyInput.mods(from: event.modifierFlags))
    }

    private func sendMousePosition(for event: NSEvent) {
        guard let surface else { return }
        // libghostty 的座標原點在左上角，AppKit 在左下角。
        let location = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(
            surface, location.x, bounds.height - location.y, GhosttyInput.mods(from: event.modifierFlags))
    }

    // MARK: - 滑鼠所在格子的文字

    private func cell(at point: NSPoint) -> (row: Int, column: Int)? {
        guard let surface, bounds.contains(point) else { return nil }
        let size = ghostty_surface_size(surface)
        let width = Int(size.cell_width_px)
        let height = Int(size.cell_height_px)
        guard width > 0, height > 0, size.columns > 0, size.rows > 0,
              let origin = viewportText(on: surface, row: 0, columns: 0...0) else { return nil }

        let imeBottom = imeRect(on: surface).origin.y
        let click = convertToBacking(NSPoint(x: point.x, y: bounds.height - point.y))
        let baseline = convertToBacking(origin.baseline)
        // 讀出的原點在第一列的基線，IME 座標則在游標那列的底邊。兩者的差扣掉整列高度，
        // 就能取得基線距離底邊的像素數，包含自訂字型與 padding 的配置。
        let baselineDistance = convertToBacking(NSPoint(x: 0, y: imeBottom)).y - baseline.y
        let baselineToBottom = (Int(baselineDistance.rounded()) % height + height) % height
        let x = click.x - baseline.x
        let y = click.y - baseline.y + Double(height - baselineToBottom)
        guard x >= 0, y >= 0 else { return nil }
        let column = Int(x) / width
        let row = Int(y) / height
        guard column < size.columns, row < size.rows else { return nil }
        return (row, column)
    }

    private func pathSample(for event: NSEvent) -> TerminalPathSample? {
        guard let surface, hoveredLink.flatMap({ URL(string: $0)?.scheme }) == nil || isMouseCaptured,
              let pid = pathForegroundPID?(),
              let (row, column) = cell(at: convert(event.locationInWindow, from: nil)) else { return nil }
        let size = ghostty_surface_size(surface)
        guard let full = viewportText(on: surface, row: 0, columns: 0...(Int(size.columns) - 1),
                                      endRow: Int(size.rows) - 1),
              let prefix = viewportText(on: surface, row: 0, columns: 0...column, endRow: row),
              let clicked = viewportText(on: surface, row: row, columns: column...column),
              !clicked.text.isEmpty, full.text.utf8.starts(with: prefix.text.utf8),
              prefix.text.utf8.suffix(clicked.text.utf8.count).elementsEqual(clicked.text.utf8) else { return nil }
        return TerminalPathSample(text: full.text, offset: prefix.text.utf16.count - clicked.text.utf16.count,
                                  pid: pid, home: NSHomeDirectory())
    }

    private func link(at point: NSPoint) -> TerminalLink? {
        guard let surface, let (row, column) = cell(at: point) else { return nil }
        let size = ghostty_surface_size(surface)
        guard let line = viewportText(on: surface, row: row, columns: 0...(Int(size.columns) - 1)),
              let clicked = viewportText(on: surface, row: row, columns: column...column), !clicked.text.isEmpty,
              let prefix = viewportText(on: surface, row: row, columns: 0...column),
              line.text.utf16.starts(with: prefix.text.utf16) else { return nil }
        // 用 Ghostty 讀取點擊前的文字來換算 offset，讓全形字與組合字元沿用終端機的欄位寬度。
        let offset = prefix.text.utf16.count - clicked.text.utf16.count
        return TerminalLink.detectWebLink(in: line.text, atUTF16Offset: offset)
    }

    private func viewportText(
        on surface: ghostty_surface_t, row: Int, columns: ClosedRange<Int>, endRow: Int? = nil
    ) -> (text: String, baseline: NSPoint)? {
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                                      x: UInt32(columns.lowerBound), y: UInt32(row)),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT,
                                          x: UInt32(columns.upperBound), y: UInt32(endRow ?? row)),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let pointer = text.text, text.tl_px_x >= 0, text.tl_px_y >= 0 else { return nil }
        let bytes = UnsafeRawBufferPointer(start: pointer, count: Int(text.text_len))
        guard let contents = String(bytes: bytes, encoding: .utf8) else { return nil }
        return (contents, NSPoint(x: text.tl_px_x, y: text.tl_px_y))
    }

    // MARK: - 鍵盤

    override func keyDown(with event: NSEvent) {
        hasUserInteraction = true
        guard let surface else {
            interpretKeyEvents([event])
            return
        }
        onUserInput?()

        // 依 Ghostty 設定（例如 macos-option-as-alt）調整用來轉換文字的修飾鍵。
        let translationEvent = makeTranslationEvent(for: event, surface: surface)
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }
        let hadMarkedTextBefore = markedText.length > 0

        // 交給 macOS 的輸入法系統處理，組字完成的文字會透過 insertText 累積到 keyTextAccumulator。
        interpretKeyEvents([translationEvent])
        syncPreedit(clearIfNeeded: hadMarkedTextBefore)

        if let composedTexts = keyTextAccumulator, !composedTexts.isEmpty {
            for text in composedTexts {
                sendKey(action, event: event, translationEvent: translationEvent, text: text)
            }
        } else {
            sendKey(
                action,
                event: event,
                translationEvent: translationEvent,
                text: GhosttyInput.characters(for: translationEvent),
                // 組字中，或這個按鍵剛結束組字（例如在組字時按 Backspace），都不應送出實際輸入。
                composing: markedText.length > 0 || hadMarkedTextBefore)
        }
    }

    override func keyUp(with event: NSEvent) {
        sendKey(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override func flagsChanged(with event: NSEvent) {
        let modifier: UInt32
        switch Int(event.keyCode) {
        case 0x39: modifier = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: modifier = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: modifier = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: modifier = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: modifier = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        guard !hasMarkedText() else { return }
        let isPressed = GhosttyInput.mods(from: event.modifierFlags).rawValue & modifier != 0
        sendKey(isPressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE, event: event)
    }

    /// Command 組合鍵先交給選單（複製、貼上、結束等）。選單沒有處理的組合鍵，AppKit 會再送到 keyDown，
    /// 由 libghostty 依其 keybind 處理（例如 Cmd+K 清除畫面）。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return false }

        // Ctrl+Return 與 Ctrl+/ 預設會被 AppKit 攔截（顯示選單或發出警告音），直接送進終端機。
        // ⌘Z、⇧⌘Z、⌘X 在終端機裡沒有對應的選單動作，但停用的選單項目仍會吃掉按鍵，所以也直接送進終端機。
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // 和選單一樣看按著 Command 的字元：注音鍵盤不帶修飾鍵時 Z 鍵是「ㄈ」。
        let character = flags.contains(.command) ? event.characters : event.charactersIgnoringModifiers
        switch character?.lowercased() {
        case "\r" where flags == .control, "/" where flags == .control,
             "z" where flags == .command || flags == [.command, .shift], "x" where flags == .command:
            keyDown(with: event)
            return true
        default:
            return false
        }
    }

    override func doCommand(by selector: Selector) {
        // 由 libghostty 處理所有按鍵，不使用 NSResponder 的標準編輯指令（避免發出警告音）。
    }

    private func makeTranslationEvent(for event: NSEvent, surface: ghostty_surface_t) -> NSEvent {
        let ghosttyFlags = GhosttyInput.modifierFlags(
            from: ghostty_surface_key_translation_mods(surface, GhosttyInput.mods(from: event.modifierFlags)))
        var translationFlags = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if ghosttyFlags.contains(flag) {
                translationFlags.insert(flag)
            } else {
                translationFlags.remove(flag)
            }
        }
        // 修飾鍵相同時必須沿用原事件，否則韓文等輸入法會失效（AppKit 內部依物件身分判斷）。
        guard translationFlags != event.modifierFlags else { return event }
        return NSEvent.keyEvent(
            with: event.type,
            location: event.locationInWindow,
            modifierFlags: translationFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: event.characters(byApplyingModifiers: translationFlags) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        ) ?? event
    }

    private func sendKey(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) {
        guard let surface else { return }
        var keyEvent = GhosttyInput.keyEvent(
            from: event, action: action, translationMods: translationEvent?.modifierFlags)
        keyEvent.composing = composing

        // 單一控制字元交給 libghostty 自行編碼（例如 Ctrl+Enter），只有可列印文字才附上 UTF-8。
        if let text, let firstByte = text.utf8.first, firstByte >= 0x20 {
            text.withCString { pointer in
                keyEvent.text = pointer
                _ = ghostty_surface_key(surface, keyEvent)
            }
        } else {
            _ = ghostty_surface_key(surface, keyEvent)
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let string = markedText.string
            string.withCString { ghostty_surface_preedit(surface, $0, UInt(string.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    // MARK: - 拖放

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        surface != nil && TerminalDropContent.text(from: sender.draggingPasteboard) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        insertDroppedContent(from: sender.draggingPasteboard)
    }

    /// 把拖放內容（檔案路徑、網址或文字）輸入到終端機，並讓這個終端機取得焦點，方便接著按 Return。
    /// 以貼上的方式送出（遵循 bracketed paste），不會自動執行。
    @discardableResult
    func insertDroppedContent(from pasteboard: NSPasteboard) -> Bool {
        hasUserInteraction = true
        guard let surface, let text = TerminalDropContent.text(from: pasteboard) else { return false }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
        window?.makeFirstResponder(self)
        onUserInput?()
        return true
    }

    // MARK: - 編輯選單

    @objc func copy(_ sender: Any?) {
        performBindingAction("copy_to_clipboard")
    }

    @objc func paste(_ sender: Any?) {
        hasUserInteraction = true
        if let surface, let pasteboard = pasteboard(for: GHOSTTY_CLIPBOARD_STANDARD),
           (pasteboard.string(forType: .string) ?? "").isEmpty,
           let text = TerminalDropContent.objectText(from: pasteboard) {
            // 走 libghostty 的貼上流程，含不安全貼上確認。
            text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
        } else {
            performBindingAction("paste_from_clipboard")
        }
        onUserInput?()
    }

    @objc override func selectAll(_ sender: Any?) {
        performBindingAction("select_all")
    }

    @objc func clearScreen(_ sender: Any?) {
        performBindingAction("clear_screen")
    }

    /// 終端機沒有還原／重做。不接的話 action 會往上到 NSWindow，去還原同一個視窗裡別的文字欄。
    @objc func undo(_ sender: Any?) {}

    @objc func redo(_ sender: Any?) {}

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)):
            return hasSelection
        case #selector(paste(_:)):
            return canPaste
        case #selector(selectAll(_:)), #selector(clearScreen(_:)):
            return surface != nil
        case #selector(undo(_:)), #selector(redo(_:)):
            return false
        default:
            return item.action.map(responds(to:)) ?? false
        }
    }

    var canPaste: Bool {
        guard hasSurface, let pasteboard = pasteboard(for: GHOSTTY_CLIPBOARD_STANDARD) else { return false }
        return pasteboard.types?.contains(.string) == true || pasteboard.canReadObject(forClasses: [NSURL.self], options: nil)
    }

    func pasteboard(for location: ghostty_clipboard_e) -> NSPasteboard? {
        if location == GHOSTTY_CLIPBOARD_STANDARD, let standardPasteboardOverride {
            return standardPasteboardOverride
        }
        return GhosttyClipboard.pasteboard(for: location)
    }

    func recordUserInteraction() {
        hasUserInteraction = true
    }

    func performBindingAction(_ action: String) {
        guard let surface else { return }
        // 這些動作也會從編輯選單沿 responder chain 直接送到 View。
        switch action {
        case "copy_to_clipboard", "select_all", "clear_screen", "start_search", "search_selection",
             "navigate_search:next", "navigate_search:previous":
            recordUserInteraction()
        default:
            break
        }
        let succeeded = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
        if !succeeded {
            GhosttyRuntime.logger.warning("Ghostty binding action 執行失敗：\(action, privacy: .public)")
        }
    }
}

// MARK: - NSTextInputClient（IME 輸入法支援）

extension GhosttySurfaceView: @preconcurrency NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        hasUserInteraction = true
        let text: String
        switch string {
        case let attributed as NSAttributedString: text = attributed.string
        case let plain as String: text = plain
        default: return
        }
        unmarkText()

        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(text)
            return
        }
        // 非鍵盤觸發的輸入（例如輸入法選單、聽寫）直接送出文字。
        guard let surface, !text.isEmpty else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let attributed as NSAttributedString:
            markedText = NSMutableAttributedString(attributedString: attributed)
        case let plain as String:
            markedText = NSMutableAttributedString(string: plain)
        default:
            return
        }
        // keyDown 期間由 keyDown 統一同步 preedit。
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }

    func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }

    /// 輸入法候選視窗的位置：對齊終端機游標。
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return .zero }
        let rect = imeRect(on: surface)
        // libghostty 回傳左上角原點的 point 座標，轉成 AppKit 左下角原點後再轉到螢幕座標。
        let viewRect = NSRect(x: rect.minX, y: bounds.height - rect.minY, width: rect.width, height: rect.height)
        let windowRect = convert(viewRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    private func imeRect(on surface: ghostty_surface_t) -> NSRect {
        var x = 0.0
        var y = 0.0
        var width = 0.0
        var height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        return NSRect(x: x, y: y, width: width, height: height)
    }
}
