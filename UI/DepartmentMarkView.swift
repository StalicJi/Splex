import AppKit

@MainActor
final class DepartmentMarkView: NSView {
    private struct Pane {
        let rect: CGRect
        let opacity: CGFloat

        init(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, bright: Bool = false) {
            rect = CGRect(x: x, y: y, width: width, height: height)
            opacity = bright ? 1 : 0.42
        }
    }

    private struct Design {
        let dark: UInt32
        let light: UInt32
        let panes: [Pane]

        init(_ dark: UInt32, _ light: UInt32, _ panes: [Pane]) {
            self.dark = dark
            self.light = light
            self.panes = panes
        }

        func color(darkAppearance: Bool) -> NSColor {
            let rgb = darkAppearance ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    private static let designs = [
        Design(0x8B7CF6, 0x6A58E0, [Pane(0, 0, 9, 28), Pane(11, 0, 17, 28, bright: true)]),
        Design(0xE8894A, 0xB8591A, [Pane(0, 0, 28, 17, bright: true), Pane(0, 19, 28, 9)]),
        Design(0xE56BA8, 0xC43F80, [Pane(0, 0, 17, 28, bright: true), Pane(19, 0, 9, 13), Pane(19, 15, 9, 13)]),
        Design(0x5B8DEF, 0x2F66CC, [Pane(0, 0, 13, 9), Pane(15, 0, 13, 9), Pane(0, 11, 28, 17, bright: true)]),
        Design(0xC79A6B, 0x8A6234, [Pane(0, 0, 8, 28), Pane(10, 0, 8, 28, bright: true), Pane(20, 0, 8, 28)]),
        Design(0xB56BE0, 0x9140C2, [Pane(0, 0, 28, 8), Pane(0, 10, 28, 8, bright: true), Pane(0, 20, 28, 8)]),
        Design(0x9AA7B8, 0x5F6D80, [Pane(0, 0, 17, 9), Pane(19, 0, 9, 17, bright: true), Pane(11, 19, 17, 9),
                                    Pane(0, 11, 9, 17, bright: true), Pane(11, 11, 6, 6)]),
        Design(0xD9778A, 0xB34C60, [Pane(0, 0, 17, 17, bright: true), Pane(19, 0, 9, 28), Pane(0, 19, 17, 9)]),
    ]

    private let design: Design?

    init(number: Int?, size: CGFloat) {
        let number = number.flatMap { Department.markNumbers.contains($0) ? $0 : nil }
        design = number.map { Self.designs[$0 - 1] }
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        identifier = number.map { NSUserInterfaceItemIdentifier("department-mark-\($0)") }
        setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let design, let context = NSGraphicsContext.current?.cgContext else { return }
        let color = design.color(darkAppearance: Chrome.isDark(effectiveAppearance))
        let scale = bounds.width / 28
        let radius = 6 * scale
        // 以當前繪圖環境對齊窗格邊緣，離屏截圖與視窗可以使用不同倍率。
        func alignedToPixels(_ rect: CGRect) -> CGRect {
            let device = context.convertToDeviceSpace(rect)
            let x = device.minX.rounded()
            let y = device.minY.rounded()
            return context.convertToUserSpace(CGRect(x: x, y: y, width: device.maxX.rounded() - x,
                                                      height: device.maxY.rounded() - y))
        }
        context.saveGState()
        context.addPath(CGPath(roundedRect: alignedToPixels(bounds), cornerWidth: radius, cornerHeight: radius,
                               transform: nil))
        context.clip()
        for pane in design.panes {
            let rect = pane.rect.applying(CGAffineTransform(scaleX: scale, y: scale))
                .offsetBy(dx: bounds.minX, dy: bounds.minY)
            context.setFillColor(color.withAlphaComponent(pane.opacity).cgColor)
            context.fill(alignedToPixels(rect))
        }
        context.restoreGState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
