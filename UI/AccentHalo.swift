import AppKit

/// 光暈與外圈共用卡片或圓點的固定形狀，不需要從內容推算遮色片。
@MainActor
final class AccentHalo {
    let layer = CALayer()
    private let ring = CAShapeLayer()

    init() {
        layer.addSublayer(ring)
        layer.shadowOffset = .zero
        ring.fillRule = .evenOdd
    }

    func applyCard(in bounds: CGRect, card: CGRect, cornerRadius: CGFloat, color: NSColor,
                   blur: CGFloat, opacity: Float, outline: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.frame = bounds
        apply(to: layer, shape: card, color: color, cornerRadius: cornerRadius,
              blur: blur, opacity: opacity, outline: outline)
    }

    func applyDot(to glyph: CALayer, color: NSColor, radius: CGFloat, dark: Bool, enabled: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let circle = NSRect(x: glyph.bounds.midX - radius, y: glyph.bounds.midY - radius,
                            width: 2 * radius, height: 2 * radius)
        apply(to: glyph, shape: circle, color: color, cornerRadius: radius,
              blur: enabled && dark ? 7 : 0, opacity: 0.16, outline: enabled && !dark ? 2 : 0)
    }

    private func apply(to target: CALayer, shape: CGRect, color: NSColor,
                       cornerRadius: CGFloat, blur: CGFloat, opacity: Float, outline: CGFloat) {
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
        target.shadowOpacity = blur > 0 ? opacity : 0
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
    enum CardStyle {
        case pane
        case sidebar(visibleClearance: CGFloat, outlineClearance: CGFloat)
        case inspector

        var metrics: (radius: CGFloat, opacity: Float, outline: CGFloat) {
            switch self {
            case .pane:
                (8, 0.20, 3)
            case .sidebar(let visibleClearance, let outlineClearance):
                (min(8, visibleClearance / 2), 0.12, min(3, outlineClearance))
            case .inspector:
                (6, 0.14, 3)
            }
        }
    }

    private let halo = AccentHalo()
    private(set) var cardFrame: CGRect = .zero
    private lazy var shadowMask: CAShapeLayer = {
        let mask = CAShapeLayer()
        mask.fillRule = .evenOdd
        mask.fillColor = CGColor(gray: 0, alpha: 1)
        return mask
    }()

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

    func apply(card cardFrame: CGRect, cornerRadius: CGFloat, in drawableBounds: CGRect,
               style: CardStyle, appearance: NSAppearance, increasesContrast: Bool) {
        self.cardFrame = cardFrame
        let metrics = style.metrics
        let outset = metrics.radius * 2
        let clipped = cardFrame.insetBy(dx: -outset, dy: -outset).intersection(drawableBounds)
        let frame = clipped.isNull ? .zero : clipped
        if self.frame != frame { self.frame = frame }
        let dark = Chrome.isDark(appearance)
        let blur = dark && !increasesContrast && metrics.radius >= 2 ? metrics.radius : 0
        let outline = !dark && !increasesContrast && metrics.outline >= 2 ? metrics.outline : 0
        isHidden = frame.isEmpty || (blur == 0 && outline == 0)
        appearance.performAsCurrentDrawingAppearance {
            halo.applyCard(in: bounds, card: convert(cardFrame, from: superview), cornerRadius: cornerRadius,
                           color: TechAccent.color, blur: blur, opacity: metrics.opacity, outline: outline)
        }
    }

    func maskShadow(in drawableBounds: CGRect, excluding cards: some Sequence<CGRect>, cornerRadius: CGFloat) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard halo.layer.shadowOpacity > 0 else {
            layer.mask = nil
            return
        }

        let frame = convert(drawableBounds, from: superview)
        let path = CGMutablePath()
        path.addRect(CGRect(origin: .zero, size: frame.size))
        for card in cards {
            let hole = convert(card, from: superview).offsetBy(dx: -frame.minX, dy: -frame.minY)
            path.addRoundedRect(in: hole, cornerWidth: cornerRadius, cornerHeight: cornerRadius)
        }
        // 遮罩套在外層，連內層光暈圖層投下的陰影一起裁切。
        shadowMask.frame = frame
        shadowMask.path = path
        if layer.mask !== shadowMask { layer.mask = shadowMask }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
