import AppKit

@MainActor
final class BotAvatar: NSView {
    enum Size: CGFloat {
        case small = 20, message = 24, profile = 32, picker = 40

        var pixel: CGFloat {
            switch self {
            case .small, .message: 2
            case .profile: 3
            case .picker: 4
            }
        }
    }

    private(set) var style: BotAvatarStyle
    private let size: Size

    init(_ style: BotAvatarStyle, size: Size) {
        self.style = style
        self.size = size
        let side = size.rawValue
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        setAccessibilityElement(false)
        widthAnchor.constraint(equalToConstant: frame.width).isActive = true
        heightAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ style: BotAvatarStyle) {
        guard self.style != style else { return }
        self.style = style
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) { Self.paint(style, at: bounds.origin, size: size) }

    static func silhouette(_ rect: NSRect, outset: CGFloat = 0) -> CGPath {
        let radius = rect.width * 0.24 + outset
        return CGPath(roundedRect: rect.insetBy(dx: -outset, dy: -outset),
                      cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    static func paint(_ style: BotAvatarStyle, at origin: NSPoint, size: Size) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let side = size.rawValue
        let rect = NSRect(origin: origin, size: NSSize(width: side, height: side))
        let (rgb, rows) = style.art
        context.saveGState()
        context.setShouldAntialias(rows == nil)
        context.addPath(silhouette(rect))
        context.setFillColor(NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                                     green: CGFloat((rgb >> 8) & 255) / 255,
                                     blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor)
        context.fillPath()
        if let rows {
            context.setFillColor(CGColor.white)
            let pixel = size.pixel
            let inset = (side - pixel * 8) / 2
            for (y, row) in rows.split(separator: " ").enumerated() {
                for (x, cell) in row.enumerated() where cell == "#" {
                    context.fill(NSRect(x: origin.x + inset + CGFloat(x) * pixel,
                                        y: origin.y + inset + CGFloat(y) * pixel, width: pixel, height: pixel))
                }
            }
        } else if let glyph = style.glyph {
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: side / 40, y: side / 40)
            context.addPath(glyph)
            context.setStrokeColor(CGColor.white)
            context.setLineWidth(3)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
        context.restoreGState()
    }
}

private extension BotAvatarStyle {
    var art: (UInt32, String?) {
        switch self {
        case .square: (0x3f6f8f, "...##... ######## #oo##oo# #oo##oo# ######## ##oooo## ######## .##..##.")
        case .visor: (0x8a5a3c, ".######. ######## #oooooo# #o#oo#o# #oooooo# ######## .######. ..####..")
        case .antennae: (0x5b6b3f, ".#....#. .#....#. ######## ##o##o## ######## #o#oo#o# ######## ########")
        case .headphones: (0x6b5080, "..####.. .#....#. ######## ##o##o## ######## ##oooo## .######. ..####..")
        case .cyclops: (0x2f7470, "...##... ######## ##oooo## #oo##oo# #oo##oo# ##oooo## ######## .##..##.")
        case .rover: (0x8a4a5a, ".######. .#o##o#. .######. ...##... ######## #oo##oo# ######## .##..##.")
        case .screen: (0x54608f, "######## #oooooo# #o#oo#o# #oooooo# #oo##oo# ######## ...##... .######.")
        case .tiltedAntenna: (0x7a6a2f, ".....##. .....#.. .######. .#o##o#. .######. .#o#o##. .######. ..#..#..")
        case .review: (0x3f6f8f, nil)
        case .development: (0x8a5a3c, nil)
        case .document: (0x5b6b3f, nil)
        case .testing: (0x6b5080, nil)
        }
    }
}

extension BotAvatarStyle {
    var glyph: CGPath? {
        let path = CGMutablePath()
        func line(_ points: CGPoint...) { path.addLines(between: points) }
        switch self {
        case .review:
            line(.init(x: 9, y: 21), .init(x: 16, y: 28), .init(x: 31, y: 12))
        case .development:
            line(.init(x: 15, y: 12), .init(x: 7, y: 20), .init(x: 15, y: 28))
            line(.init(x: 25, y: 12), .init(x: 33, y: 20), .init(x: 25, y: 28))
        case .document:
            line(.init(x: 12, y: 8), .init(x: 23, y: 8), .init(x: 29, y: 14),
                 .init(x: 29, y: 32), .init(x: 12, y: 32))
            path.closeSubpath()
            line(.init(x: 17, y: 19), .init(x: 24, y: 19))
            line(.init(x: 17, y: 25), .init(x: 24, y: 25))
        case .testing:
            line(.init(x: 16, y: 8), .init(x: 24, y: 8))
            line(.init(x: 18, y: 8), .init(x: 18, y: 17), .init(x: 10, y: 30))
            path.addCurve(to: .init(x: 12, y: 33), control1: .init(x: 9, y: 32), control2: .init(x: 10, y: 33))
            path.addLine(to: .init(x: 28, y: 33))
            path.addCurve(to: .init(x: 30, y: 30), control1: .init(x: 30, y: 33), control2: .init(x: 31, y: 32))
            path.addLine(to: .init(x: 22, y: 17))
            path.addLine(to: .init(x: 22, y: 8))
            line(.init(x: 14, y: 25), .init(x: 26, y: 25))
        default: return nil
        }
        return path
    }
}

@MainActor
final class BotGroupAvatar: NSView {
    private let members: [BotGroupMemberPresentation]

    init(_ members: [BotGroupMemberPresentation]) {
        self.members = members
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        setAccessibilityElement(false)
        widthAnchor.constraint(equalToConstant: frame.width).isActive = true
        heightAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let first = members.first, let context = NSGraphicsContext.current?.cgContext else { return }
        if members.count == 1 {
            BotAvatar.paint(first.bot.avatar, at: .zero, size: .profile)
            return
        }
        let origins: [NSPoint] = members.count == 2 ? [.zero, .init(x: 12, y: 12)]
            : [.zero, .init(x: 12, y: 0), .init(x: 6, y: 12)]
        let tiles = origins.map { NSRect(origin: $0, size: NSSize(width: 20, height: 20)) }
        for (index, tile) in tiles.enumerated() {
            context.saveGState()
            context.setShouldAntialias(false)
            // 逐一挖去上層頭像及外側的 2pt，讓空隙透出所在列的底色。
            for foreground in tiles.dropFirst(index + 1) {
                context.addRect(bounds.insetBy(dx: -2, dy: -2))
                context.addPath(BotAvatar.silhouette(foreground, outset: 2))
                context.clip(using: .evenOdd)
            }
            if index == 2 && members.count > 3 {
                drawCount(members.count - 2, in: tile, context: context)
            } else {
                BotAvatar.paint(members[index].bot.avatar, at: tile.origin, size: .small)
            }
            context.restoreGState()
        }
    }

    private func drawCount(_ count: Int, in tile: NSRect, context: CGContext) {
        context.setShouldAntialias(true)
        context.addPath(BotAvatar.silhouette(tile))
        context.setFillColor(BotPalette.avatar.resolvedSRGB.cgColor)
        context.fillPath()
        let text = "+\(count)"
        let fontSize: CGFloat = 10
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        let width = text.size(withAttributes: [.font: font]).width
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize * min(1, 18 / width), weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ])
        let size = label.size()
        label.draw(at: NSPoint(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2))
    }
}
