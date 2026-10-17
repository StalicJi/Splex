import AppKit
import GhosttyKit
import OSLog

enum GhosttyError: LocalizedError {
    case globalInitializationFailed(code: Int32)
    case configCreationFailed
    case appCreationFailed
    case surfaceCreationFailed
    case runtimeShutDown

    var errorDescription: String? {
        switch self {
        case .globalInitializationFailed(let code):
            "libghostty 全域初始化失敗（ghostty_init 回傳 \(code)）。"
        case .configCreationFailed:
            "無法建立 Ghostty 設定（ghostty_config_new 失敗）。"
        case .appCreationFailed:
            "無法建立 Ghostty App 實例（ghostty_app_new 失敗）。"
        case .surfaceCreationFailed:
            "無法建立終端機 Surface，Shell 未啟動（ghostty_surface_new 失敗）。"
        case .runtimeShutDown:
            "Ghostty 引擎已關閉，無法建立新的 Session。"
        }
    }
}

/// 持有整個行程共用的 `ghostty_app_t` 與設定，並把 libghostty 的 C 回呼轉送到對應的 Session。
///
/// libghostty 的生命週期：`ghostty_init`（每個行程一次）→ `ghostty_config_*` → `ghostty_app_new`
/// → 每個終端機一個 `ghostty_surface_new`。釋放時順序相反：先釋放所有 surface，再釋放 app 與 config。
@MainActor
final class GhosttyRuntime {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "Ghostty")

    /// wakeup 回呼可能來自任何執行緒；透過這個弱參照在主執行緒找回 runtime，
    /// 避免在 runtime 釋放後使用懸空指標。
    private static weak var current: GhosttyRuntime?
    private static var isGlobalStateInitialized = false

    private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?
    /// 非作用中窗格要覆蓋的顏色，來自設定檔的 `unfocused-split-opacity` 與 `unfocused-split-fill`。
    private(set) var unfocusedPaneOverlay: NSColor?
    /// 設定檔的 `background` 與 `palette`，外框跟著終端機主題。
    private(set) var terminalTheme = TerminalTheme()
    private var notificationObservers: [NSObjectProtocol] = []

    init() throws {
        try Self.initializeGlobalStateIfNeeded()

        guard let config = ghostty_config_new() else { throw GhosttyError.configCreationFailed }
        Self.loadCJKFontDefaults(into: config)
        // 讀取使用者的 Ghostty 設定檔（~/.config/ghostty/config 等），字型、配色等設定與 Ghostty 共用。
        ghostty_config_load_default_files(config)
        ghostty_config_load_recursive_files(config)
        Self.loadAppearanceOverride(into: config)
        ghostty_config_finalize(config)
        Self.logDiagnostics(of: config)
        unfocusedPaneOverlay = Self.unfocusedPaneOverlay(from: config)
        terminalTheme = TerminalTheme(
            background: Self.color(forKey: "background", in: config).map { $0.withAlphaComponent(1) },
            palette: Self.ansiPalette(in: config))

        var runtimeConfig = Self.makeRuntimeConfig(userdata: nil)
        guard let app = ghostty_app_new(&runtimeConfig, config) else {
            ghostty_config_free(config)
            throw GhosttyError.appCreationFailed
        }

        self.config = config
        self.app = app
        Self.current = self
        ghostty_app_set_focus(app, NSApp.isActive)
        observeApplicationActivation()
    }

    var needsQuitConfirmation: Bool {
        guard let app else { return false }
        return ghostty_app_needs_confirm_quit(app)
    }

    func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    /// 釋放 app 與 config。呼叫前所有 surface 必須已經釋放。
    func shutdown() {
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
        notificationObservers.removeAll()
        if let app {
            ghostty_app_free(app)
            self.app = nil
        }
        if let config {
            ghostty_config_free(config)
            self.config = nil
        }
        if Self.current === self {
            Self.current = nil
        }
    }

    // MARK: - 初始化輔助

    private static func initializeGlobalStateIfNeeded() throws {
        guard !isGlobalStateInitialized else { return }
        let result = ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv)
        guard result == GHOSTTY_SUCCESS else {
            throw GhosttyError.globalInitializationFailed(code: result)
        }
        isGlobalStateInitialized = true
    }

    /// 在使用者設定檔之前載入 CJK 字型對應（原因見 `GhosttyCJKFontDefaults`），使用者自己的對應寫在後面，優先。
    private static func loadCJKFontDefaults(into config: ghostty_config_t) {
        guard let line = GhosttyCJKFontDefaults.configLine() else { return }
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("Splex-cjk-font.ghostty")
        do {
            try (line + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            ghostty_config_load_file(config, fileURL.path)
        } catch {
            logger.error("無法寫入 CJK 字型對應，中文字型交給 Ghostty 挑選：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 讓終端機背景與 App 外觀一致：在使用者設定檔之後載入覆寫設定，後載入的值優先。
    ///
    /// 背景用視窗背景色（Tab 列與狀態列底下的顏色）；淺色外觀時 Ghostty 預設的白字會看不見，所以一併改用深色字。
    /// 顏色在啟動時依當下的淺色／深色外觀決定，執行中切換系統外觀要重新啟動 Splex 才會套用到終端機。
    private static func loadAppearanceOverride(into config: ghostty_config_t) {
        let appearance = NSApp.effectiveAppearance
        var lines: [String] = []
        appearance.performAsCurrentDrawingAppearance {
            let background = NSColor.windowBackgroundColor
            lines.append("background = \(hexString(of: background))")
            if appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua {
                lines.append("foreground = \(hexString(of: .labelColor, over: background))")
            }
        }

        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("Splex-appearance.ghostty")
        do {
            try (lines.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            ghostty_config_load_file(config, fileURL.path)
        } catch {
            logger.error("無法寫入終端機外觀設定，沿用 Ghostty 設定檔的配色：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 轉成 Ghostty 設定檔用的 #RRGGBB。半透明的顏色先疊在 `backdrop` 上，因為 Ghostty 的顏色不含透明度。
    private static func hexString(of color: NSColor, over backdrop: NSColor? = nil) -> String {
        let black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let sRGB = color.usingColorSpace(.sRGB) ?? black
        let base = backdrop?.usingColorSpace(.sRGB) ?? black
        let alpha = sRGB.alphaComponent
        func channel(_ value: CGFloat, _ baseValue: CGFloat) -> Int {
            let blended = backdrop == nil ? value : value * alpha + baseValue * (1 - alpha)
            return Int((min(max(blended, 0), 1) * 255).rounded())
        }
        return String(
            format: "#%02X%02X%02X",
            channel(sRGB.redComponent, base.redComponent),
            channel(sRGB.greenComponent, base.greenComponent),
            channel(sRGB.blueComponent, base.blueComponent))
    }

    private static func logDiagnostics(of config: ghostty_config_t) {
        let count = ghostty_config_diagnostics_count(config)
        for index in 0..<count {
            let diagnostic = ghostty_config_get_diagnostic(config, index)
            guard let message = diagnostic.message else { continue }
            logger.warning("Ghostty 設定警告：\(String(cString: message), privacy: .public)")
        }
    }

    /// 與 Ghostty macOS App 相同：透明度限制在 0.15~1（1 表示不變暗），
    /// 覆蓋色預設為背景色，覆蓋層的不透明度為 1 - 透明度。
    private static func unfocusedPaneOverlay(from config: ghostty_config_t) -> NSColor? {
        func read<Value>(_ key: String, into value: inout Value) -> Bool {
            ghostty_config_get(config, &value, key, UInt(key.utf8.count))
        }
        var opacity = 0.7
        _ = read("unfocused-split-opacity", into: &opacity)
        let clampedOpacity = min(max(opacity, 0.15), 1)
        guard clampedOpacity < 1 else { return nil }

        let fill = color(forKey: "unfocused-split-fill", in: config) ?? color(forKey: "background", in: config)
        return fill?.withAlphaComponent(CGFloat(1 - clampedOpacity))
    }

    /// 設定檔沒有指定 `palette` 時，Ghostty 仍會回傳它的預設色盤。
    private static func ansiPalette(in config: ghostty_config_t) -> ANSIPalette? {
        var palette = ghostty_config_palette_s()
        let key = "palette"
        guard ghostty_config_get(config, &palette, key, UInt(key.utf8.count)) else { return nil }
        let colors = withUnsafeBytes(of: palette.colors) { Array($0.bindMemory(to: ghostty_config_color_s.self)) }
        func color(_ index: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat(colors[index].r) / 255, green: CGFloat(colors[index].g) / 255,
                blue: CGFloat(colors[index].b) / 255, alpha: 1)
        }
        return ANSIPalette(red: color(1), green: color(2), yellow: color(3), brightBlack: color(8))
    }

    private static func color(forKey key: String, in config: ghostty_config_t) -> NSColor? {
        var color = ghostty_config_color_s()
        guard ghostty_config_get(config, &color, key, UInt(key.utf8.count)) else { return nil }
        return NSColor(
            srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1)
    }

    private func observeApplicationActivation() {
        let center = NotificationCenter.default
        let pairs: [(Notification.Name, Bool)] = [
            (NSApplication.didBecomeActiveNotification, true),
            (NSApplication.didResignActiveNotification, false),
        ]
        notificationObservers = pairs.map { name, isActive in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let app = GhosttyRuntime.current?.app else { return }
                    ghostty_app_set_focus(app, isActive)
                }
            }
        }
    }

    // MARK: - C 回呼
    //
    // 除了 wakeup 之外，libghostty 都在主執行緒（ghostty_app_tick 或輸入事件處理期間）呼叫這些回呼，
    // 這也是 Ghostty 官方 macOS App 的假設，因此使用 MainActor.assumeIsolated。
    // C 傳入的原始指標不是 Sendable；由於回呼本身就在主執行緒同步執行，指標不會跨執行緒使用，
    // 以 nonisolated(unsafe) 區域常數明確標示後再帶入 MainActor 閉包。

    private nonisolated static func makeRuntimeConfig(userdata: UnsafeMutableRawPointer?) -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: userdata,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in GhosttyRuntime.handleWakeup() },
            action_cb: { app, target, action in
                GhosttyRuntime.handleAction(app: app, target: target, action: action)
            },
            read_clipboard_cb: { userdata, location, state, mimes, mimeCount, wantsList in
                GhosttyRuntime.handleReadClipboard(
                    surfaceUserdata: userdata, location: location, state: state,
                    mimes: mimes, mimeCount: mimeCount, wantsList: wantsList)
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                GhosttyRuntime.handleConfirmReadClipboard(
                    surfaceUserdata: userdata, confirm: confirm, state: state, request: request)
            },
            write_clipboard_cb: { userdata, location, contents, count, needsConfirmation in
                GhosttyRuntime.handleWriteClipboard(
                    surfaceUserdata: userdata, location: location, contents: contents,
                    count: count, needsConfirmation: needsConfirmation)
            },
            close_surface_cb: { userdata, processAlive in
                GhosttyRuntime.handleCloseSurface(surfaceUserdata: userdata, processAlive: processAlive)
            }
        )
    }

    private nonisolated static func handleWakeup() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                GhosttyRuntime.current?.tick()
            }
        }
    }

    private nonisolated static func handleAction(
        app: ghostty_app_t?,
        target: ghostty_target_s,
        action: ghostty_action_s
    ) -> Bool {
        MainActor.assumeIsolated {
            switch action.tag {
            case GHOSTTY_ACTION_QUIT:
                NSApp.terminate(nil)
                return true
            default:
                break
            }

            // 其餘 action 只處理指向特定 surface 的部分；未處理的回傳 false，讓 libghostty 採用預設行為。
            // 響鈴交給所屬的終端機判斷是否標示為「需要注意」；找不到所屬終端機時仍發出系統提示音。
            guard target.tag == GHOSTTY_TARGET_SURFACE,
                  let surface = target.target.surface,
                  let session = GhosttyTerminalSession.session(from: ghostty_surface_userdata(surface))
            else {
                guard action.tag == GHOSTTY_ACTION_RING_BELL else { return false }
                NSSound.beep()
                return true
            }
            return session.handle(action: action)
        }
    }

    private nonisolated static func handleReadClipboard(
        surfaceUserdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimeCount: Int,
        wantsList: Bool
    ) -> ghostty_clipboard_read_result_e {
        nonisolated(unsafe) let surfaceUserdata = surfaceUserdata
        nonisolated(unsafe) let state = state
        nonisolated(unsafe) let mimes = mimes
        return MainActor.assumeIsolated {
            guard let session = GhosttyTerminalSession.session(from: surfaceUserdata) else {
                return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
            }
            let requestedMimes = (0..<mimeCount).compactMap { index in
                mimes?[index].map { String(cString: $0) }
            }
            return session.readClipboard(
                location: location, requestedMimes: requestedMimes, wantsList: wantsList, state: state)
        }
    }

    private nonisolated static func handleConfirmReadClipboard(
        surfaceUserdata: UnsafeMutableRawPointer?,
        confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        nonisolated(unsafe) let surfaceUserdata = surfaceUserdata
        nonisolated(unsafe) let confirm = confirm
        nonisolated(unsafe) let state = state
        MainActor.assumeIsolated {
            guard let session = GhosttyTerminalSession.session(from: surfaceUserdata) else { return }
            session.confirmReadClipboard(confirm: confirm, state: state, request: request)
        }
    }

    private nonisolated static func handleWriteClipboard(
        surfaceUserdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        contents: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int,
        needsConfirmation: Bool
    ) {
        nonisolated(unsafe) let surfaceUserdata = surfaceUserdata
        nonisolated(unsafe) let contents = contents
        MainActor.assumeIsolated {
            guard let session = GhosttyTerminalSession.session(from: surfaceUserdata) else { return }
            let items = GhosttyClipboard.items(from: contents, count: count)
            session.writeClipboard(location: location, items: items, needsConfirmation: needsConfirmation)
        }
    }

    private nonisolated static func handleCloseSurface(
        surfaceUserdata: UnsafeMutableRawPointer?,
        processAlive: Bool
    ) {
        nonisolated(unsafe) let surfaceUserdata = surfaceUserdata
        MainActor.assumeIsolated {
            GhosttyTerminalSession.session(from: surfaceUserdata)?.handleCloseRequest(processAlive: processAlive)
        }
    }
}
