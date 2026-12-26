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

/// Ghostty 設定檔從哪裡讀取。
enum GhosttyConfigSource {
    /// 使用者的 Ghostty 設定檔（~/.config/ghostty/config 等），字型、配色等設定與 Ghostty 共用。
    case userFiles
    /// 指定的設定檔，測試用來取代使用者的設定。
    ///
    /// 不能用 `setenv` 改 `XDG_CONFIG_HOME`：libghostty 初始化時記住了環境變數陣列，之後改動會讓它讀到已釋放的記憶體。
    case files([String])

    func load(into config: ghostty_config_t) {
        switch self {
        case .userFiles:
            ghostty_config_load_default_files(config)
        case .files(let paths):
            paths.forEach { ghostty_config_load_file(config, $0) }
        }
        ghostty_config_load_recursive_files(config)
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
    /// 終端機主題改變時呼叫（切換淺色／深色、重新載入設定），讓外框跟著更新。
    var onTerminalThemeChange: ((TerminalTheme) -> Void)?
    /// 目前傳給 Ghostty 的淺色／深色，決定 `theme = light:X,dark:Y` 用哪一個。
    private var colorScheme: ghostty_color_scheme_e
    /// 還活著的 Session，外觀改變時要逐一通知它們的 surface。
    private let sessions = NSHashTable<GhosttyTerminalSession>.weakObjects()
    private var notificationObservers: [NSObjectProtocol] = []
    private var appearanceObservation: NSKeyValueObservation?
    private let configSource: GhosttyConfigSource

    init(configSource: GhosttyConfigSource = .userFiles) throws {
        try Self.initializeGlobalStateIfNeeded()

        self.configSource = configSource
        colorScheme = Self.currentColorScheme()
        let config = try Self.makeConfig(colorScheme: colorScheme, source: configSource)
        applyTheme(from: config)

        var runtimeConfig = Self.makeRuntimeConfig(userdata: nil)
        guard let app = ghostty_app_new(&runtimeConfig, config) else {
            ghostty_config_free(config)
            throw GhosttyError.appCreationFailed
        }

        self.config = config
        self.app = app
        Self.current = self
        ghostty_app_set_focus(app, NSApp.isActive)
        ghostty_app_set_color_scheme(app, colorScheme)
        observeApplicationActivation()
        observeAppearance()
    }

    /// 新的 Session 要跟上目前的淺色／深色與遮罩顏色，之後外觀改變時也會收到通知。
    func register(_ session: GhosttyTerminalSession) {
        sessions.add(session)
        session.unfocusedPaneOverlay = unfocusedPaneOverlay
        session.setColorScheme(colorScheme)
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
        appearanceObservation = nil
        sessions.removeAllObjects()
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

    // MARK: - 淺色／深色與設定重新載入

    /// Splex 的外觀（跟隨系統或使用者在工具列選的淺色／深色）改變時，通知 Ghostty 切換配色。
    ///
    /// Ghostty 收到後會對 app 與每個 surface 發出 soft `reload_config`，由 `reloadConfig(target:soft:)`
    /// 套用條件式設定（`theme = light:X,dark:Y`），再以 `config_change` 回報新的顏色。
    private func updateColorScheme() {
        let scheme = Self.currentColorScheme()
        guard scheme != colorScheme, let app else { return }
        colorScheme = scheme
        // 沒有自訂背景時，終端機背景是依外觀產生的覆寫設定，要重新產生一份。
        if !Self.userConfigSetsBackground(source: configSource) {
            reloadConfigFromFiles()
        }
        ghostty_app_set_color_scheme(app, scheme)
        for session in sessions.allObjects {
            session.setColorScheme(scheme)
        }
    }

    /// 處理 Ghostty 的 `reload_config`：soft 表示只要重新套用條件式設定，否則從設定檔重新讀取。
    fileprivate func reloadConfig(target: ghostty_target_s, soft: Bool) {
        guard soft else {
            reloadConfigFromFiles()
            return
        }
        guard let app, let config else { return }
        if target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface {
            ghostty_surface_update_config(surface, config)
        } else {
            ghostty_app_update_config(app, config)
        }
    }

    private func reloadConfigFromFiles() {
        guard let app else { return }
        do {
            let newConfig = try Self.makeConfig(colorScheme: colorScheme, source: configSource)
            ghostty_app_update_config(app, newConfig)
            if let config { ghostty_config_free(config) }
            config = newConfig
        } catch {
            Self.logger.error("無法重新載入 Ghostty 設定：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 從設定讀出外框要用的顏色。`config_change` 帶來的設定已套用條件式設定，顏色就是終端機目前的顏色。
    fileprivate func applyTheme(from config: ghostty_config_t) {
        let newTheme = TerminalTheme(
            background: Self.color(forKey: "background", in: config).map { $0.withAlphaComponent(1) },
            palette: Self.ansiPalette(in: config))
        let newOverlay = Self.unfocusedPaneOverlay(from: config)
        if newOverlay != unfocusedPaneOverlay {
            unfocusedPaneOverlay = newOverlay
            sessions.allObjects.forEach { $0.unfocusedPaneOverlay = newOverlay }
        }
        guard newTheme != terminalTheme else { return }
        terminalTheme = newTheme
        onTerminalThemeChange?(newTheme)
    }

    private static func currentColorScheme() -> ghostty_color_scheme_e {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    }

    private func observeAppearance() {
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { _, _ in
            // KVO 可能在外觀切換的過程中呼叫，延到下一輪 run loop 再讀取，拿到的才是切換後的外觀。
            DispatchQueue.main.async {
                MainActor.assumeIsolated { GhosttyRuntime.current?.updateColorScheme() }
            }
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

    /// 讀取 Ghostty 設定檔；使用者沒有自訂背景時，再疊上 Splex 依外觀產生的背景與文字顏色。
    private static func makeConfig(
        colorScheme: ghostty_color_scheme_e, source: GhosttyConfigSource
    ) throws -> ghostty_config_t {
        let userSetsBackground = userConfigSetsBackground(source: source)
        guard let config = ghostty_config_new() else { throw GhosttyError.configCreationFailed }
        loadCJKFontDefaults(into: config)
        source.load(into: config)
        if !userSetsBackground {
            loadAppearanceOverride(into: config, colorScheme: colorScheme)
        }
        ghostty_config_finalize(config)
        logDiagnostics(of: config)
        return config
    }

    /// 使用者的設定檔是否指定了背景色（直接寫 `background` 或透過 `theme`）。
    ///
    /// 有的話尊重使用者的主題，`theme = light:X,dark:Y` 由 Ghostty 依外觀切換；
    /// 判斷方式是和 Ghostty 的預設背景比較，設定檔沒有提供「是否設定過」的查詢。
    private static func userConfigSetsBackground(source: GhosttyConfigSource) -> Bool {
        func background(loadingUserFiles: Bool) -> NSColor? {
            guard let config = ghostty_config_new() else { return nil }
            defer { ghostty_config_free(config) }
            if loadingUserFiles {
                source.load(into: config)
            }
            ghostty_config_finalize(config)
            return color(forKey: "background", in: config)
        }
        return background(loadingUserFiles: true) != background(loadingUserFiles: false)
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

    /// 設定終端機的預設外觀。淺色使用淡灰底與深色文字，深色使用中性黑灰底。
    private static func loadAppearanceOverride(into config: ghostty_config_t, colorScheme: ghostty_color_scheme_e) {
        let isDark = colorScheme == GHOSTTY_COLOR_SCHEME_DARK
        guard let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) else { return }
        var lines: [String] = []
        appearance.performAsCurrentDrawingAppearance {
            let background = isDark
                ? NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255, alpha: 1)
                : NSColor(srgbRed: 0xEC / 255, green: 0xEE / 255, blue: 0xF1 / 255, alpha: 1)
            lines.append("background = \(hexString(of: background))")
            if !isDark {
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
            case GHOSTTY_ACTION_RELOAD_CONFIG:
                GhosttyRuntime.current?.reloadConfig(target: target, soft: action.action.reload_config.soft)
                return true
            case GHOSTTY_ACTION_CONFIG_CHANGE:
                // 外框只跟 app 層級的設定；各 surface 的設定會套用同樣的淺色／深色，顏色相同。
                if target.tag == GHOSTTY_TARGET_APP, let config = action.action.config_change.config {
                    GhosttyRuntime.current?.applyTheme(from: config)
                }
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
