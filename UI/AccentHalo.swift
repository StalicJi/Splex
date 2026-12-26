import AppKit

/// 依卡片邊緣的留白繪製光暈。光暈與外圈都用固定形狀；留白較窄時縮小效果，避免被捲動區或相鄰內容吃掉。
@MainActor
final class AccentHalo {
    static let cardRadius: CGFloat = 16
    let layer = CALayer()
    private let ring = CAShapeLayer()

    init() {
        layer.addSublayer(ring)
        layer.shadowOffset = .zero
        ring.fillRule = .evenOdd
    }

    func applyCard(in bounds: CGRect, card: CGRect, cornerRadius: CGFloat, clearance: CGFloat,
                   appearance: NSAppearance, enabled: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.frame = bounds
        let dark = Chrome.isDark(appearance)
        // 在可用留白內讓光暈衰減，減少捲動區邊緣殘留一條硬邊。
        let blur = min(Self.cardRadius, clearance / 3)
        let outline = min(3, clearance)
        appearance.performAsCurrentDrawingAppearance {
            apply(to: layer, shape: card, color: TechAccent.color, cornerRadius: cornerRadius,
                  blur: enabled && dark && blur >= 1 ? blur : 0,
                  outline: enabled && !dark && outline >= 1 ? outline : 0)
        }
    }

    func applyDot(to glyph: CALayer, color: NSColor, radius: CGFloat, dark: Bool, enabled: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let circle = NSRect(x: glyph.bounds.midX - radius, y: glyph.bounds.midY - radius,
                            width: 2 * radius, height: 2 * radius)
        apply(to: glyph, shape: circle, color: color, cornerRadius: radius,
              blur: enabled && dark ? 7 : 0, outline: enabled && !dark ? 2 : 0)
    }

    func attachRing(to target: CALayer) {
        target.insertSublayer(ring, at: 0)
    }

    private func apply(to target: CALayer, shape: CGRect, color: NSColor,
                       cornerRadius: CGFloat, blur: CGFloat, outline: CGFloat) {
        guard !shape.isEmpty, blur > 0 || outline > 0 else {
            target.shadowOpacity = 0
            target.shadowPath = nil
            ring.path = nil
            return
        }
        let path = CGPath(roundedRect: shape, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        target.shadowOffset = .zero
        target.shadowColor = color.cgColor
        target.shadowRadius = blur
        target.shadowOpacity = blur > 0 ? 0.16 : 0
        target.shadowPath = blur > 0 ? path : nil
        if outline > 0 {
            let outer = shape.insetBy(dx: -outline, dy: -outline)
            let radius = cornerRadius + outline
            let ringPath = CGMutablePath()
            ringPath.addRoundedRect(in: outer, cornerWidth: radius, cornerHeight: radius)
            ringPath.addPath(path)
            ring.fillColor = color.withAlphaComponent(0.12).cgColor
            ring.path = ringPath
        } else {
            ring.path = nil
        }
    }
}

/// 把效果放在卡片裁切範圍之外，滑鼠事件仍交給卡片與清單。
@MainActor
final class AccentHaloView: NSView {
    private let halo = AccentHalo()
    private(set) var cardFrame: CGRect = .zero

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.addSublayer(halo.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AccentHaloView 不支援從 Interface Builder 建立")
    }

    func apply(card cardFrame: CGRect, cornerRadius: CGFloat, clearance: CGFloat, appearance: NSAppearance,
               increasesContrast: Bool = Chrome.increasesContrast) {
        self.cardFrame = cardFrame
        frame = cardFrame.insetBy(dx: -clearance, dy: -clearance)
        halo.applyCard(in: bounds, card: bounds.insetBy(dx: clearance, dy: clearance),
                       cornerRadius: cornerRadius, clearance: clearance,
                       appearance: appearance, enabled: !increasesContrast)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
