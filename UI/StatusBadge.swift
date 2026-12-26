import AppKit

/// 狀態欄位：Sidebar、Tab 列、窗格標題列、狀態列與 Inspector 共用的同一個元件，狀態在全 App 長得一樣。
/// 除了終端機狀態（`status`），也顯示 Inspector 的主對話與子代理狀態（`indicator`，例如 IDLE、DONE、STOP）。
///
/// 只有一顆符號、不寫狀態字（使用者 2026-11-22 決定）：綠色實心＝RUN、空心＝IDLE、黃色實心＝WAIT、
/// 斜線圈＝EXIT、紅叉＝FAIL。狀態名稱放在 tooltip；語音由所在的列負責。
/// 顏色取自終端機主題的 ANSI 色盤（黃＝WAIT、紅＝FAIL、亮黑＝IDLE／EXIT）；RUN 例外，固定用亮綠（見 `StatusColors.runningGreen`）。
/// 對比不足 4.5:1 時往遠離背景的方向混色（主題色常為深色背景設計，淺色外觀下會太淡）；WAIT 的黃色實心圓例外，用主題原色。
@MainActor
final class StatusBadge: NSView {
    /// 終端機主題的 ANSI 色盤；nil 時使用系統顏色。主題改變（例如切換淺色／深色）時，畫面上的狀態欄位會跟著重新上色。
    static var palette: ANSIPalette? {
        didSet {
            guard palette != oldValue else { return }
            NotificationCenter.default.post(name: paletteDidChange, object: nil)
        }
    }
    /// 色盤改變時發出；自己取狀態色的 View（例如 SSH 列的連線圖示）監聽它重新上色。
    static let paletteDidChange = Notification.Name("SplexStatusBadgePaletteDidChange")

    /// 欄位是固定的正方形；符號內縮 `Spacing.tight` 靠左，同一欄的符號上下對齊。
    static let size: CGFloat = 16

    /// 顯示的狀態；nil 表示沒有對象：保留寬度但不顯示，同一欄的名稱仍然對齊。
    var indicator: StatusIndicator? {
        didSet {
            guard indicator != oldValue else { return }
            applyStatus()
        }
    }

    /// 終端機狀態；nil 表示沒有終端機。
    /// 顯示的是子代理或主對話這類非終端機狀態時讀回 nil。
    var status: SessionStatus? {
        get { indicator.flatMap { $0.tone.indicator == $0 ? $0.tone : nil } }
        set { indicator = newValue?.indicator }
    }

    /// 放在有色底上（Sidebar 的選取列、反白的 Tab）時改用的前景色。
    var foregroundOverride: NSColor? {
        didSet {
            guard foregroundOverride != oldValue else { return }
            applyColors()
        }
    }

    /// 測試用：目前顯示的符號名稱。
    var symbolName: String? { indicator?.symbolName }

    private let glyphView = NSImageView()
    private let halo = AccentHalo()
    private let preservesTintInToolbar: Bool
    private var contrastOverride: Bool?
    var increasesContrast: Bool {
        get { contrastOverride ?? chromeIncreasesContrast }
        set {
            contrastOverride = newValue
            applyHalo()
        }
    }

    init(preservesTintInToolbar: Bool = false) {
        self.preservesTintInToolbar = preservesTintInToolbar
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        setAccessibilityElement(false)
        wantsLayer = true
        clipsToBounds = false
        layer?.addSublayer(halo.layer)
        glyphView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyphView)
        NSLayoutConstraint.activate([
            glyphView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.tight),
            glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(equalToConstant: Self.size),
            heightAnchor.constraint(equalToConstant: Self.size),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        applyStatus()
        NotificationCenter.default.addObserver(
            self, selector: #selector(paletteDidChange), name: Self.paletteDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc private func paletteDidChange() {
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("StatusBadge 不支援從 Interface Builder 建立")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyHalo()
    }

    override func layout() {
        super.layout()
        applyHalo()
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        applyHalo()
    }

    private func applyStatus() {
        isHidden = false
        alphaValue = indicator == nil ? 0 : 1
        guard let indicator else {
            applyHalo()
            return
        }
        glyphView.image = NSImage(systemSymbolName: indicator.symbolName, accessibilityDescription: nil)
        toolTip = indicator.spokenName
        applyColors()
    }

    private func applyColors() {
        guard let indicator else { return }
        let color = foregroundOverride
            ?? StatusColors.symbolColor(for: indicator.tone, palette: Self.palette, appearance: effectiveAppearance)
        glyphView.contentTintColor = color
        if preservesTintInToolbar {
            // 工具列會重新替樣板圖示著色；在同一顆 SF Symbol 上先保留狀態色。
            let image = NSImage(systemSymbolName: indicator.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
            image?.isTemplate = false
            glyphView.image = image
        }
        applyHalo()
    }

    private func applyHalo() {
        let appearance = effectiveAppearance
        let isDot = status == .running || status == .waiting
        let glyph = glyphView.convert(glyphView.bounds, to: self)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // 光暈的圖層留出外圈的空間，macOS 13 的 glyph 裁切不會吃掉外圈。
        halo.layer.frame = glyph.insetBy(dx: -2, dy: -2)
        appearance.performAsCurrentDrawingAppearance {
            halo.applyDot(to: halo.layer, color: glyphView.contentTintColor ?? .clear,
                          radius: min(glyph.width, glyph.height) / 2, dark: Chrome.isDark(appearance),
                          enabled: isDot && !increasesContrast)
        }
    }
}

/// 狀態欄位顯示的內容：符號與語音名稱，顏色跟著 `tone` 這個終端機狀態走（色盤規則只有一套）。
/// `token`（WAIT、RUN…）不畫在畫面上，留作狀態的簡短代號（測試與文件用）。
struct StatusIndicator: Equatable {
    let token: String
    let symbolName: String
    let spokenName: String
    /// 取色用的終端機狀態。
    let tone: SessionStatus
}

extension SessionStatus {
    var indicator: StatusIndicator {
        StatusIndicator(token: token, symbolName: symbolName, spokenName: spokenName, tone: self)
    }
}

extension StatusIndicator {
    /// Claude Code 主對話閒置：與終端機的 IDLE 同一個樣子。
    static let idle = SessionStatus.idle.indicator
}

extension Subagent.State {
    /// 執行中與失敗沿用終端機的 RUN／FAIL；完成用勾、停止用方塊，兩者都是已結束的灰。
    var indicator: StatusIndicator {
        switch self {
        case .running: SessionStatus.running.indicator
        case .completed: StatusIndicator(token: "DONE", symbolName: "checkmark.circle", spokenName: "完成", tone: .exited)
        case .failed: SessionStatus.failed.indicator
        case .stopped: StatusIndicator(token: "STOP", symbolName: "stop.circle", spokenName: "停止", tone: .exited)
        }
    }
}

/// 狀態的文字、符號與語音名稱。
extension SessionStatus {
    var token: String {
        switch self {
        case .waiting: "WAIT"
        case .idle: "IDLE"
        case .running: "RUN"
        case .exited: "EXIT"
        case .failed: "FAIL"
        }
    }

    var spokenName: String {
        switch self {
        case .waiting: "輪到你"
        case .idle: "閒置"
        case .running: "執行中"
        case .exited: "已結束"
        case .failed: "失敗"
        }
    }

    /// 實心圓＝等你（黃）或執行中（綠），兩者只靠顏色區分（使用者 2026-11-22 決定）；空心＝閒置（還開著、只是沒在動）、
    /// 斜線＝已結束、叉＝失敗。
    var symbolName: String {
        switch self {
        case .waiting: "circle.fill"
        case .idle: "circle"
        case .running: "circle.fill"
        case .exited: "circle.slash"
        case .failed: "xmark.circle.fill"
        }
    }
}

/// 把狀態換算成實際顏色。獨立出來是為了能在測試中驗證每一種主題都有足夠對比。
@MainActor
enum StatusColors {
    /// 動態顏色的 provider 不在 main actor 上執行，也要讀得到。
    nonisolated static let minimumTextContrast: CGFloat = 4.5

    /// 淺色外觀的 WAIT 實心圓沿用主題原色（使用者要「黃全滿」）；深色外觀的符號與文字採用相同的對比基準。
    static func symbolColor(for status: SessionStatus, palette: ANSIPalette?, appearance: NSAppearance) -> NSColor {
        guard status == .waiting, !Chrome.isDark(appearance) else {
            return color(for: status, palette: palette, appearance: appearance)
        }
        var result = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance { result = baseColor(of: status, palette: palette).resolvedSRGB }
        return result
    }

    /// 狀態文字（計數數字、子代理數）與一般狀態符號的顏色：主題色對背景不足 4.5:1 時往遠離背景的方向混色。
    static func color(for status: SessionStatus, palette: ANSIPalette?, appearance: NSAppearance) -> NSColor {
        var result = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            let background = Chrome.isDark(appearance) ? Chrome.selected : .windowBackgroundColor
            result = baseColor(of: status, palette: palette).resolvedSRGB
                .adjusted(toContrast: minimumTextContrast, against: background)
        }
        return result
    }

    /// RUN 不取主題的綠：常見主題（例如 Ghostty 預設）的綠偏橄欖色，小符號看起來接近灰白，認不出在跑。
    /// 深色用亮綠，淺色用本身就達到 4.5:1 的深綠，不必再經過混色調整。
    private static let runningGreen = NSColor(name: "SplexRunningGreen") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x4C / 255, green: 0xD9 / 255, blue: 0x64 / 255, alpha: 1)
            : NSColor(srgbRed: 0x18 / 255, green: 0x77 / 255, blue: 0x3A / 255, alpha: 1)
    }

    private static func baseColor(of status: SessionStatus, palette: ANSIPalette?) -> NSColor {
        switch status {
        case .waiting: palette?.yellow ?? .systemYellow
        case .running: runningGreen
        case .failed: palette?.red ?? .systemRed
        case .idle, .exited: palette?.brightBlack ?? .secondaryLabelColor
        }
    }
}

extension NSColor {
    /// 轉成不透明的 sRGB；動態系統色以目前的繪製外觀解析。
    var resolvedSRGB: NSColor {
        let color = usingColorSpace(.sRGB) ?? .black
        return NSColor(
            srgbRed: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: 1)
    }

    /// WCAG 相對亮度。
    var relativeLuminance: CGFloat {
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let color = resolvedSRGB
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }

    func contrastRatio(with other: NSColor) -> CGFloat {
        let (lighter, darker) = (max(relativeLuminance, other.relativeLuminance),
                                 min(relativeLuminance, other.relativeLuminance))
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// 對比不足時，逐步往遠離背景的方向（深背景往白、淺背景往黑）調整，保留原本的色相感。
    func adjusted(toContrast minimum: CGFloat, against background: NSColor) -> NSColor {
        let target: NSColor = background.relativeLuminance < 0.18 ? .white : .black
        var color = resolvedSRGB
        var fraction: CGFloat = 0
        while color.contrastRatio(with: background) < minimum && fraction < 1 {
            fraction += 0.05
            color = (resolvedSRGB.blended(withFraction: fraction, of: target) ?? target).resolvedSRGB
        }
        return color
    }
}
