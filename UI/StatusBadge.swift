import AppKit
import QuartzCore

/// 狀態欄位：Sidebar、Tab 列、狀態列與 Inspector 共用的同一個元件，狀態在全 App 長得一樣。
/// 除了終端機狀態（`status`），也顯示 Inspector 的主對話與子代理狀態（`indicator`，例如 IDLE、DONE、STOP）。
///
/// 像終端機狀態列：固定寬度的等寬狀態字，前面是符號，不只靠顏色辨識。
/// 顏色取自終端機主題的 ANSI 色盤（黃＝WAIT、紅＝FAIL、亮黑＝IDLE／EXIT）；RUN 例外，固定用亮綠（見 `StatusColors.runningGreen`）。
/// WAIT 是唯一的反白色塊，直接用主題的黃色，色塊上的字選黑或白中對比較高的一個；
/// 其他狀態是彩色文字，對比不足 4.5:1 時往遠離背景的方向混色（主題色常為深色背景設計，淺色外觀下會太淡）。
@MainActor
final class StatusBadge: NSView {
    enum Style {
        /// 符號＋狀態字，固定寬度，同一欄的狀態上下對齊。
        case full
        /// 只有符號（Tab 列、很窄的 Inspector 這種空間有限的地方）；WAIT 也不畫色塊。
        case glyph
    }

    /// 終端機主題的 ANSI 色盤；nil 時使用系統顏色。主題改變（例如切換淺色／深色）時，畫面上的狀態欄位會跟著重新上色。
    static var palette: ANSIPalette? {
        didSet {
            guard palette != oldValue else { return }
            NotificationCenter.default.post(name: paletteDidChange, object: nil)
        }
    }
    /// 色盤改變時發出；自己取狀態色的 View（例如 SSH 列的連線圖示）監聽它重新上色。
    static let paletteDidChange = Notification.Name("SplexStatusBadgePaletteDidChange")

    static let fullWidth: CGFloat = 52
    private static let height: CGFloat = 16
    private static let flashDuration: CFTimeInterval = 0.12

    /// 可以在執行中切換（Inspector 變窄時改成只有符號）。
    var style: Style {
        didSet {
            guard style != oldValue else { return }
            applyStyle()
        }
    }

    /// 顯示的狀態；nil 表示沒有對象：保留寬度但不顯示，同一欄的名稱仍然對齊。
    var indicator: StatusIndicator? {
        didSet {
            guard indicator != oldValue else { return }
            applyStatus()
        }
    }

    /// 只有 WAIT 在完整樣式下是色塊（One Plate Rule）。
    var isShowingPlate: Bool { style == .full && indicator?.tone == .waiting }

    /// 測試用：WAIT 色塊的閃爍動畫是否正在播放。
    var isFlashing: Bool { plate.animation(forKey: "flash") != nil }

    private let glyphView = NSImageView()
    private let tokenLabel = NSTextField(labelWithString: "")
    private let plate = CALayer()
    private let contentStack = NSStackView()

    private var widthConstraint: NSLayoutConstraint?
    /// 還沒放進視窗就要求閃爍（清單剛建立的 cell）；放進視窗時再播放。
    private var isFlashPending = false

    /// 終端機狀態；nil 表示沒有終端機。直接設定不播放進場效果。
    /// 顯示的是子代理或主對話這類非終端機狀態時讀回 nil。
    var status: SessionStatus? {
        get { indicator.flatMap { $0.tone.indicator == $0 ? $0.tone : nil } }
        set { indicator = newValue?.indicator }
    }

    /// `previous` 是同一個對象上一次顯示的狀態，由持有對象的一方提供：清單重載時常換成新的 cell，
    /// 欄位自己記得的狀態不可靠。只有由非 WAIT 變成 WAIT 才閃；第一次顯示（previous 為 nil）不閃。
    func setStatus(_ newStatus: SessionStatus?, previous: SessionStatus?) {
        status = newStatus
        if newStatus == .waiting, previous != nil, previous != .waiting {
            flash()
        } else {
            isFlashPending = false
        }
    }

    /// 放在有色底上（Sidebar 的選取列、反白的 Tab）時改用的前景色；WAIT 色塊不受影響。
    var foregroundOverride: NSColor? {
        didSet {
            guard foregroundOverride != oldValue else { return }
            applyColors()
        }
    }

    init(style: Style = .full) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        plate.cornerRadius = 3
        layer?.addSublayer(plate)
        setAccessibilityElement(false)

        glyphView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        tokenLabel.font = Typography.token
        let stack = contentStack
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.tight, bottom: 0, right: Spacing.tight)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        applyStyle()
        applyStatus()
        NotificationCenter.default.addObserver(
            self, selector: #selector(paletteDidChange), name: Self.paletteDidChange, object: nil)
    }

    @objc private func paletteDidChange() {
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("StatusBadge 不支援從 Interface Builder 建立")
    }

    override func layout() {
        super.layout()
        // 色塊貼合內容（含左右相同的內距），符號仍固定在欄位左側，同一欄的符號上下對齊。
        plate.frame = CGRect(x: 0, y: 0, width: contentStack.frame.width, height: bounds.height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isFlashPending, window != nil {
            flash()
        }
    }

    private func applyStyle() {
        contentStack.setViews(style == .full ? [glyphView, tokenLabel] : [glyphView], in: .leading)
        let size = NSSize(width: style == .full ? Self.fullWidth : Self.height, height: Self.height)
        // 直接 addSubview 時 frame 會換算成約束；frame 和寬高約束不一致就會互相衝突，
        // 所以先拿掉舊寬度、改好 frame，再加上新寬度
        widthConstraint?.isActive = false
        setFrameSize(size)
        widthConstraint = widthAnchor.constraint(equalToConstant: size.width)
        widthConstraint?.isActive = true
        applyColors()
    }

    private func applyStatus() {
        isHidden = false
        alphaValue = indicator == nil ? 0 : 1
        guard let indicator else { return }
        glyphView.image = NSImage(systemSymbolName: indicator.symbolName, accessibilityDescription: nil)
        tokenLabel.stringValue = indicator.token
        toolTip = indicator.spokenName
        applyColors()
    }

    private func applyColors() {
        guard let indicator else { return }
        let colors = StatusColors.resolve(
            indicator.tone, palette: Self.palette, appearance: effectiveAppearance,
            foregroundOverride: foregroundOverride, isPlate: isShowingPlate)
        glyphView.contentTintColor = colors.foreground
        tokenLabel.textColor = colors.foreground
        // 「提高對比」開啟時，色塊加上前景色描邊。
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.backgroundColor = colors.plate?.cgColor
            plate.borderWidth = colors.plate != nil && increaseContrast ? 1 : 0
            plate.borderColor = NSColor.labelColor.cgColor
        }
    }

    /// WAIT 出現時反白閃一次，吸引視線但不持續閃爍；系統設定「減少動態效果」時不播放。
    private func flash() {
        isFlashPending = false
        guard style == .full, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        guard window != nil else {
            isFlashPending = true
            return
        }
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        effectiveAppearance.performAsCurrentDrawingAppearance {
            animation.fromValue = NSColor.labelColor.cgColor
        }
        animation.duration = Self.flashDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        plate.add(animation, forKey: "flash")
    }
}

/// 狀態欄位顯示的內容：狀態字、符號與語音名稱，顏色跟著 `tone` 這個終端機狀態走（色盤規則只有一套）。
struct StatusIndicator: Equatable {
    let token: String
    let symbolName: String
    let spokenName: String
    /// 取色用的終端機狀態；`.waiting` 在完整樣式下是色塊。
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

    /// 實心＝等你、空心＝閒置（還開著、只是沒在動）、半圈＝執行中、斜線＝已結束、叉＝失敗。
    var symbolName: String {
        switch self {
        case .waiting: "circle.fill"
        case .idle: "circle"
        case .running: "circle.lefthalf.filled"
        case .exited: "circle.slash"
        case .failed: "xmark.circle.fill"
        }
    }
}

/// 把狀態換算成實際顏色。獨立出來是為了能在測試中驗證每一種主題都有足夠對比。
@MainActor
enum StatusColors {
    struct Resolved {
        let foreground: NSColor
        /// 只有反白的 WAIT 有底色。
        let plate: NSColor?
    }

    /// 動態顏色的 provider 不在 main actor 上執行，也要讀得到。
    nonisolated static let minimumTextContrast: CGFloat = 4.5

    static func resolve(
        _ status: SessionStatus, palette: ANSIPalette?, appearance: NSAppearance,
        foregroundOverride: NSColor? = nil, isPlate: Bool
    ) -> Resolved {
        var result = Resolved(foreground: .labelColor, plate: nil)
        appearance.performAsCurrentDrawingAppearance {
            let background = NSColor.windowBackgroundColor.resolvedSRGB
            let hue = baseColor(of: status, palette: palette).resolvedSRGB
            if isPlate {
                // 狀態已由文字與符號表達，色塊不必對背景達到 3:1，保留主題原色才認得出來。
                result = Resolved(foreground: hue.bestTextColor, plate: hue)
            } else if let foregroundOverride {
                result = Resolved(foreground: foregroundOverride, plate: nil)
            } else {
                result = Resolved(foreground: hue.adjusted(toContrast: minimumTextContrast, against: background), plate: nil)
            }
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

    /// 放在這個顏色上的文字：黑或白中對比較高的那一個。
    var bestTextColor: NSColor {
        let black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        return contrastRatio(with: black) >= contrastRatio(with: white) ? black : white
    }
}
