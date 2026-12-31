import AppKit
import Carbon.HIToolbox
import GhosttyKit

/// 以 libghostty surface 實作的終端機 Session。
///
/// 職責：建立與釋放 `ghostty_surface_t`（包含 Shell 程序與 PTY）、處理 libghostty 送來的
/// surface 事件（標題、游標、剪貼簿、關閉要求），並轉成 `TerminalSessionDelegate` 呼叫。
/// 鍵盤、滑鼠、尺寸與焦點等 AppKit 事件由 `GhosttySurfaceView` 處理；放進版面的是包住 surface 的
/// `GhosttyTerminalContainerView`。
@MainActor
final class GhosttyTerminalSession: TerminalSession {
    weak var delegate: TerminalSessionDelegate?
    private(set) var title = "Splex"
    private(set) var workingDirectory: String?
    /// 由 `GhosttyRuntime` 設定，主題改變時會更新。
    var unfocusedPaneOverlay: NSColor?

    /// 這個窗格的捲動緩衝搜尋；測試會讀它的 `state`。
    let search: TerminalSearchController

    private let surfaceView: GhosttySurfaceView
    private let containerView: GhosttyTerminalContainerView

    /// 正常情況下由 `close()` 釋放；deinit 只作為漏關時的保險，因此需要 nonisolated 存取。
    private nonisolated(unsafe) var surface: ghostty_surface_t?

    init(app: ghostty_app_t, configuration: TerminalSessionConfiguration) throws {
        let surfaceView = GhosttySurfaceView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        self.surfaceView = surfaceView
        // controller 與容器要在 makeSurface 前建立（userdata 需要完整初始化的 self）；surface 這時還沒有 layer，
        // libghostty 之後照樣能把它設成 layer-hosting。binding action 送出時才讀 attach 後的 surface。
        search = TerminalSearchController(perform: { [weak surfaceView] action in
            surfaceView?.performBindingAction(action)
        })
        containerView = GhosttyTerminalContainerView(surfaceView: surfaceView, search: search)
        let userdata = Unmanaged.passUnretained(self).toOpaque()
        let surface = try Self.makeSurface(
            app: app, view: surfaceView, userdata: userdata, configuration: configuration)
        self.surface = surface
        surfaceView.attach(surface)
        surfaceView.pathForegroundPID = { [weak self] in self?.foregroundProcessID }
        surfaceView.openPath = { [weak self] path in
            guard let self else { return }
            _ = self.delegate?.terminalSession(self, open: TerminalLink(text: path, source: .detected),
                                               fallback: { [weak self] in self?.linkOpener.handle($0) })
        }
        surfaceView.onBecomeFirstResponder = { [weak self] in
            guard let self else { return }
            self.delegate?.terminalSessionDidBecomeFocused(self)
        }
        surfaceView.onApplicationDidBecomeActive = { [weak self] in
            self?.search.refreshFromPasteboard()
        }
        surfaceView.onUserInput = { [weak self] in
            guard let self else { return }
            self.delegate?.terminalSessionDidReceiveUserInput(self)
        }
    }

    deinit {
        if let surface {
            ghostty_surface_free(surface)
        }
    }

    /// 從 surface 的 userdata 找回 Session。userdata 為未保留（unretained）的指標，
    /// surface 一定在 Session 釋放前被釋放，因此不會懸空。
    static func session(from userdata: UnsafeMutableRawPointer?) -> GhosttyTerminalSession? {
        guard let userdata else { return nil }
        return Unmanaged<GhosttyTerminalSession>.fromOpaque(userdata).takeUnretainedValue()
    }

    // MARK: - TerminalSession

    var view: NSView { containerView }

    var focusView: NSView { surfaceView }

    var searchTarget: TerminalSearchTarget? {
        TerminalSearchTarget(
            controller: search, terminalFocusView: surfaceView, commandResponder: containerView,
            // 沿用 surface 的焦點通知，讓上層記下造訪時間、清除「需要注意」。
            onFieldFocus: { [weak surfaceView] in surfaceView?.onBecomeFirstResponder?() })
    }

    var makeContextMenu: TerminalContextMenuProvider? {
        didSet {
            guard let makeContextMenu else {
                surfaceView.makeContextMenu = nil
                return
            }
            surfaceView.makeContextMenu = { [weak self] link, hadSelection in
                let openableLink = link.map { link in
                    TerminalContextMenuLink(open: { [weak self] in self?.open(link) })
                }
                return makeContextMenu(TerminalContextMenuRequest(hadSelection: hadSelection, link: openableLink))
            }
        }
    }

    func canPerform(_ command: TerminalCommand, selectionBeforeClick: Bool?) -> Bool {
        switch command {
        case .copy, .searchSelection:
            return selectionBeforeClick != false && surfaceView.hasSelection
        case .paste:
            return surfaceView.canPaste
        case .selectAll, .startSearch, .openLink, .clearScreen, .previousPrompt, .nextPrompt:
            return surfaceView.hasSurface
        }
    }

    func perform(_ command: TerminalCommand) {
        guard surfaceView.hasSurface else { return }
        surfaceView.recordUserInteraction()
        switch command {
        case .copy:
            surfaceView.copy(nil)
        case .paste:
            surfaceView.paste(nil)
        case .selectAll:
            surfaceView.selectAll(nil)
        case .startSearch:
            containerView.startSearch(nil)
        case .searchSelection:
            containerView.searchSelection(nil)
        case .openLink(let link):
            link.open()
        case .clearScreen:
            surfaceView.clearScreen(nil)
        case .previousPrompt:
            surfaceView.performBindingAction("jump_to_prompt:-1")
        case .nextPrompt:
            surfaceView.performBindingAction("jump_to_prompt:1")
        }
    }

    var needsCloseConfirmation: Bool {
        guard let surface else { return false }
        return ghostty_surface_needs_confirm_quit(surface)
    }

    var isVisible = true {
        didSet {
            guard isVisible != oldValue, let surface else { return }
            if !isVisible { surfaceView.cancelPathClick(clearHover: true) }
            ghostty_surface_set_occlusion(surface, isVisible)
        }
    }

    /// 前景 pid 是 PTY 前景行程群組的 leader，也就是使用者在 Shell 裡執行的那個指令。
    var foregroundProcessID: Int32? {
        guard let surface else { return nil }
        let pid = ghostty_surface_foreground_pid(surface)
        return pid > 0 && pid <= UInt64(Int32.max) ? Int32(pid) : nil
    }

    /// 每次都重讀 argv，不能用 pid 快取：exec 換程式時 pid 不變。Shell 執行指令時，fork 出的子程序
    /// 先成為前景、exec 前 argv 仍是 Shell；`zsh -lic '…; exec zsh -l'` 也是同一個 pid 從執行指令變回提示字元。
    var foregroundArguments: [String]? {
        guard let pid = foregroundProcessID else { return nil }
        return ProcessArguments.read(pid: pid)
    }

    var isAtShellPrompt: Bool {
        foregroundArguments.map(ProcessArguments.isInteractiveShell) ?? false
    }

    var codingAgent: CodingAgent? {
        foregroundArguments.flatMap(CodingAgent.detect)
    }

    var sshCommand: SSHCommand? {
        foregroundArguments.flatMap(SSHCommand.detect)
    }

    /// 只讀一次 argv：分兩次讀的話，中間前景換了程式會得到互相矛盾的結果。
    var isForegroundIdle: Bool {
        guard let arguments = foregroundArguments else { return false }
        return ProcessArguments.isInteractiveShell(arguments) || SSHCommand.detect(arguments: arguments) != nil
    }

    var hasOtherProcessesOnTerminal: Bool {
        foregroundProcessID.map { ProcessDetails.hasOtherProcessesOnTerminal(foreground: $0) } ?? true
    }

    /// 讓 `theme = light:X,dark:Y` 這類條件式設定跟著 Splex 的淺色／深色切換。
    func setColorScheme(_ scheme: ghostty_color_scheme_e) {
        guard let surface else { return }
        ghostty_surface_set_color_scheme(surface, scheme)
    }

    func close() {
        guard let surface else { return }
        search.stop()
        surfaceView.detachSurface()
        ghostty_surface_free(surface)
        self.surface = nil
    }

    // MARK: - 程式化輸入與讀取（貼上審閱意見、自動化測試使用，也是未來 CLI / Socket API 的基礎）

    /// 以貼上的方式送出文字（遵循 bracketed paste，不會自動執行）。
    func sendText(_ text: String) {
        guard let surface else { return }
        let length = text.utf8.count
        text.withCString { ghostty_surface_text(surface, $0, UInt(length)) }
    }

    /// 模擬按下並放開 Return 鍵，讓 Shell 執行目前輸入的指令。
    func sendReturnKey() {
        guard let surface else { return }
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            var keyEvent = ghostty_input_key_s()
            keyEvent.action = action
            keyEvent.keycode = UInt32(kVK_Return)
            keyEvent.mods = GHOSTTY_MODS_NONE
            keyEvent.consumed_mods = GHOSTTY_MODS_NONE
            keyEvent.unshifted_codepoint = 0x0D
            _ = ghostty_surface_key(surface, keyEvent)
        }
    }

    var hasUserInteraction: Bool { surfaceView.hasUserInteraction }

    func sendPromptKey(_ key: TerminalPromptKey) -> Bool {
        guard let surface else { return false }
        var event = ghostty_input_key_s()
        event.action = GHOSTTY_ACTION_PRESS
        event.keycode = UInt32(key == .down ? kVK_DownArrow : kVK_Return)
        event.mods = GHOSTTY_MODS_NONE
        event.consumed_mods = GHOSTTY_MODS_NONE
        event.unshifted_codepoint = key == .return ? 0x0D : 0
        guard !ghostty_surface_key_is_binding(surface, event, nil) else { return false }
        _ = ghostty_surface_key(surface, event)
        return true
    }

    func activeScreenText() -> String { readScreen(GHOSTTY_POINT_ACTIVE) }

    /// 目前畫面（viewport）上的文字。
    func visibleText() -> String { readScreen(GHOSTTY_POINT_VIEWPORT) }

    private func readScreen(_ point: ghostty_point_tag_e) -> String {
        guard let surface else { return "" }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: point, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(
                tag: point, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return "" }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let pointer = text.text else { return "" }
        return String(cString: pointer)
    }

    var gridSize: (columns: Int, rows: Int) {
        guard let surface else { return (0, 0) }
        let size = ghostty_surface_size(surface)
        return (Int(size.columns), Int(size.rows))
    }

    /// 終端機格線實際占用的寬度（像素），不含左右 padding。
    var gridWidthInPixels: Int {
        guard let surface else { return 0 }
        let size = ghostty_surface_size(surface)
        return Int(size.columns) * Int(size.cell_width_px)
    }

    /// libghostty 認定的畫面寬度（像素）。
    var surfaceWidthInPixels: Int {
        guard let surface else { return 0 }
        return Int(ghostty_surface_size(surface).width_px)
    }

    // MARK: - libghostty 事件（由 GhosttyRuntime 轉送）

    func handle(action: ghostty_action_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let rawTitle = action.action.set_title.title else { return false }
            title = String(cString: rawTitle)
            delegate?.terminalSession(self, didChangeTitle: title)
            return true

        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            let report = action.action.mouse_over_link
            surfaceView.hoveredLink = report.url.flatMap {
                String(bytes: UnsafeRawBufferPointer(start: $0, count: report.len), encoding: .utf8)
            }
            if surfaceView.hoveredLink?.isEmpty == true { surfaceView.hoveredLink = nil }
            return true

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            surfaceView.setCursorShape(action.action.mouse_shape)
            return true

        case GHOSTTY_ACTION_PWD:
            guard let rawPath = action.action.pwd.pwd else { return false }
            workingDirectory = String(cString: rawPath)
            delegate?.terminalSession(self, didChangeWorkingDirectory: String(cString: rawPath))
            return true

        case GHOSTTY_ACTION_CLOSE_WINDOW:
            // Splex 只有單一主視窗，關閉「視窗」視為關閉這個終端機。
            handleCloseRequest(processAlive: true)
            return true

        case GHOSTTY_ACTION_OPEN_URL:
            return openURL(action.action.open_url)

        case GHOSTTY_ACTION_RING_BELL:
            // 使用者正在看這個終端機時，上層不標示，維持原本的系統提示音。
            if delegate?.terminalSession(self, didRequestAttention: .bell) != true {
                NSSound.beep()
            }
            return true

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            // libghostty 已依 `desktop-notifications` 設定過濾；Splex 不發系統通知，只標示在 Sidebar。
            let notification = action.action.desktop_notification
            let attention = TerminalAttention.notification(
                title: notification.title.map { String(cString: $0) } ?? "",
                body: notification.body.map { String(cString: $0) } ?? "")
            _ = delegate?.terminalSession(self, didRequestAttention: attention)
            return true

        case GHOSTTY_ACTION_COMMAND_FINISHED:
            delegate?.terminalSession(self, didFinishCommand: CommandResult(action.action.command_finished))
            return true

        case GHOSTTY_ACTION_START_SEARCH:
            // needle 只有「使用所選範圍尋找」會帶；NULL 表示沿用尋找剪貼簿。
            search.begin(needle: action.action.start_search.needle.map { String(cString: $0) })
            return true

        case GHOSTTY_ACTION_END_SEARCH:
            search.end()
            return true

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            search.update(total: Int(action.action.search_total.total))
            return true

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            search.update(selected: Int(action.action.search_selected.selected))
            return true

        default:
            // Tab / Split 相關 action 交給 Workspace 層；不支援的交回 libghostty 預設處理。
            guard let request = Self.layoutRequest(from: action) else { return false }
            return delegate?.terminalSession(self, didRequest: request) ?? false
        }
    }

    /// 由 libghostty 的 close_surface 回呼觸發。回呼期間 libghostty 可能還在使用這個 surface，
    /// 因此延到下一輪 run loop 才通知上層，避免上層在回呼中直接釋放 surface（use-after-free）。
    func handleCloseRequest(processAlive: Bool) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.surface != nil else { return }
                self.delegate?.terminalSessionDidRequestClose(self, processAlive: processAlive)
            }
        }
    }

    private static func layoutRequest(from action: ghostty_action_s) -> TerminalSessionRequest? {
        switch action.tag {
        case GHOSTTY_ACTION_NEW_TAB:
            return .newTab
        case GHOSTTY_ACTION_NEW_SPLIT:
            switch action.action.new_split {
            case GHOSTTY_SPLIT_DIRECTION_RIGHT: return .newSplit(.right)
            case GHOSTTY_SPLIT_DIRECTION_DOWN: return .newSplit(.down)
            case GHOSTTY_SPLIT_DIRECTION_LEFT: return .newSplit(.left)
            case GHOSTTY_SPLIT_DIRECTION_UP: return .newSplit(.up)
            default: return nil
            }
        case GHOSTTY_ACTION_GOTO_SPLIT:
            switch action.action.goto_split {
            case GHOSTTY_GOTO_SPLIT_PREVIOUS: return .focusPane(.previous)
            case GHOSTTY_GOTO_SPLIT_NEXT: return .focusPane(.next)
            case GHOSTTY_GOTO_SPLIT_UP: return .focusPane(.direction(.up))
            case GHOSTTY_GOTO_SPLIT_DOWN: return .focusPane(.direction(.down))
            case GHOSTTY_GOTO_SPLIT_LEFT: return .focusPane(.direction(.left))
            case GHOSTTY_GOTO_SPLIT_RIGHT: return .focusPane(.direction(.right))
            default: return nil
            }
        case GHOSTTY_ACTION_RESIZE_SPLIT:
            let resize = action.action.resize_split
            let direction: PaneDirection
            switch resize.direction {
            case GHOSTTY_RESIZE_SPLIT_UP: direction = .up
            case GHOSTTY_RESIZE_SPLIT_DOWN: direction = .down
            case GHOSTTY_RESIZE_SPLIT_LEFT: direction = .left
            case GHOSTTY_RESIZE_SPLIT_RIGHT: direction = .right
            default: return nil
            }
            return .resizeSplit(direction, amount: Double(resize.amount))
        case GHOSTTY_ACTION_EQUALIZE_SPLITS:
            return .equalizeSplits
        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
            return .toggleSplitZoom
        case GHOSTTY_ACTION_CLOSE_TAB:
            return action.action.close_tab_mode == GHOSTTY_ACTION_CLOSE_TAB_MODE_THIS ? .closeTab : nil
        default:
            return nil
        }
    }

    func readClipboard(
        location: ghostty_clipboard_e,
        requestedMimes: [String],
        wantsList: Bool,
        state: UnsafeMutableRawPointer?
    ) -> ghostty_clipboard_read_result_e {
        guard let surface, let pasteboard = surfaceView.pasteboard(for: location) else {
            return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
        }
        let items = GhosttyClipboard.readItems(from: pasteboard, requestedMimes: requestedMimes)
        let available = wantsList ? GhosttyClipboard.availableMimes(in: pasteboard) : []
        if items.isEmpty && !wantsList {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }
        GhosttyClipboard.complete(
            surface: surface, items: items, availableMimes: available, state: state, confirmed: false)
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    /// 不安全的貼上（例如含換行）或程式透過 OSC 52 讀取剪貼簿時，libghostty 要求使用者確認。
    func confirmReadClipboard(
        confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard let surface else { return }
        guard let confirm else {
            ghostty_surface_deny_clipboard_request(surface, state)
            return
        }
        // 確認是非同步的，先把借用的 C 資料複製出來。
        let items = GhosttyClipboard.items(from: confirm.pointee.contents, count: confirm.pointee.contents_len)
        let available = (0..<confirm.pointee.available_len).compactMap { index in
            confirm.pointee.available?[index].map { String(cString: $0) }
        }
        let preview = items.first(where: { $0.mime == GhosttyClipboardItem.plainTextMime })?.text ?? ""

        let message = request == GHOSTTY_CLIPBOARD_REQUEST_PASTE
            ? "貼上的內容可能不安全（例如包含換行，貼上後可能立即執行指令）。確定要貼上嗎？"
            : "終端機中的程式要求讀取剪貼簿內容，是否允許？"
        presentConfirmation(message: message, detail: preview) { [weak self] confirmed in
            guard let surface = self?.surface else { return }
            if confirmed {
                GhosttyClipboard.complete(
                    surface: surface, items: items, availableMimes: available, state: state, confirmed: true)
            } else {
                ghostty_surface_deny_clipboard_request(surface, state)
            }
        }
    }

    func writeClipboard(location: ghostty_clipboard_e, items: [GhosttyClipboardItem], needsConfirmation: Bool) {
        guard let pasteboard = surfaceView.pasteboard(for: location), !items.isEmpty else { return }
        guard needsConfirmation else {
            GhosttyClipboard.write(items, to: pasteboard)
            return
        }
        let preview = items.first(where: { $0.mime == GhosttyClipboardItem.plainTextMime })?.text ?? ""
        presentConfirmation(message: "終端機中的程式要求寫入剪貼簿，是否允許？", detail: preview) { confirmed in
            if confirmed {
                GhosttyClipboard.write(items, to: pasteboard)
            }
        }
    }

    // MARK: - 私有輔助

    private static func makeSurface(
        app: ghostty_app_t,
        view: NSView,
        userdata: UnsafeMutableRawPointer,
        configuration: TerminalSessionConfiguration
    ) throws -> ghostty_surface_t {
        // libghostty 會在 ghostty_surface_new 期間複製字串，因此只需在呼叫期間保持有效。
        var allocations: [UnsafeMutablePointer<CChar>] = []
        defer { allocations.forEach { free($0) } }
        func duplicate(_ string: String?) -> UnsafePointer<CChar>? {
            guard let string, let pointer = strdup(string) else { return nil }
            allocations.append(pointer)
            return UnsafePointer(pointer)
        }

        var surfaceConfig = ghostty_surface_config_new()
        surfaceConfig.platform_tag = GHOSTTY_PLATFORM_MACOS
        surfaceConfig.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(view).toOpaque()))
        surfaceConfig.userdata = userdata
        surfaceConfig.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        surfaceConfig.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
        // 從 Finder 啟動時行程的工作目錄是 /，因此預設明確使用家目錄。
        surfaceConfig.working_directory = duplicate(configuration.workingDirectory ?? NSHomeDirectory())
        surfaceConfig.command = duplicate(configuration.command)
        surfaceConfig.initial_input = duplicate(configuration.initialInput)

        var environment = configuration.environment
            .sorted { $0.key < $1.key }
            .map { ghostty_env_var_s(key: duplicate($0.key), value: duplicate($0.value)) }

        return try environment.withUnsafeMutableBufferPointer { buffer in
            surfaceConfig.env_vars = buffer.baseAddress
            surfaceConfig.env_var_count = buffer.count
            guard let surface = ghostty_surface_new(app, &surfaceConfig) else {
                throw GhosttyError.surfaceCreationFailed
            }
            return surface
        }
    }

    /// 開啟 ⌘ 點的連結；測試換成記錄用，不真的開啟。
    lazy var linkOpener = TerminalLinkOpener.system { [weak self] in self?.surfaceView.window }

    /// 一律回報已處理：回傳 false 的話，libghostty 會改用它自己不設限的開啟方式。
    private func openURL(_ action: ghostty_action_open_url_s) -> Bool {
        if let link = TerminalLink(action) { open(link) }
        return true
    }

    private func open(_ link: TerminalLink) {
        if delegate?.terminalSession(self, open: link, fallback: { [weak self] in self?.linkOpener.handle($0) }) == true {
            return
        }
        linkOpener.handle(link)
    }

    private func presentConfirmation(message: String, detail: String, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = String(detail.prefix(500))
        alert.addButton(withTitle: "允許")
        alert.addButton(withTitle: "取消")

        guard let window = surfaceView.window else {
            completion(alert.runModal() == .alertFirstButtonReturn)
            return
        }
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn)
        }
    }
}
