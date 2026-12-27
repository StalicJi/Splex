import AppKit
import ImageIO
import XCTest
@testable import Splex

@MainActor
final class DepartmentMarkDrawingTests: XCTestCase {
    private enum Tone: String {
        case background, dark, bright
    }

    private struct Pane {
        let rect: CGRect
        let tone: Tone

        init(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ tone: Tone) {
            rect = CGRect(x: x, y: y, width: width, height: height)
            self.tone = tone
        }
    }

    private struct Pixels {
        let image: CGImage
        let data: CFData

        init(_ image: CGImage) throws {
            self.image = image
            data = try XCTUnwrap(image.dataProvider?.data)
        }

        func color(atX x: Int, y: Int) -> NSColor {
            let offset = y * image.bytesPerRow + x * 4
            let bytes = CFDataGetBytePtr(data) + offset
            return NSColor(srgbRed: CGFloat(bytes[0]) / 255, green: CGFloat(bytes[1]) / 255,
                           blue: CGFloat(bytes[2]) / 255, alpha: CGFloat(bytes[3]) / 255)
        }
    }

    private let panes: [[Pane]] = [
        [.init(0, 0, 9, 28, .dark), .init(11, 0, 17, 28, .bright)],
        [.init(0, 0, 28, 17, .bright), .init(0, 19, 28, 9, .dark)],
        [.init(0, 0, 17, 28, .bright), .init(19, 0, 9, 13, .dark), .init(19, 15, 9, 13, .dark)],
        [.init(0, 0, 13, 9, .dark), .init(15, 0, 13, 9, .dark), .init(0, 11, 28, 17, .bright)],
        [.init(0, 0, 8, 28, .dark), .init(10, 0, 8, 28, .bright), .init(20, 0, 8, 28, .dark)],
        [.init(0, 0, 28, 8, .dark), .init(0, 10, 28, 8, .bright), .init(0, 20, 28, 8, .dark)],
        [.init(0, 0, 17, 9, .dark), .init(19, 0, 9, 17, .bright), .init(11, 19, 17, 9, .dark),
         .init(0, 11, 9, 17, .bright), .init(11, 11, 6, 6, .dark)],
        [.init(0, 0, 17, 17, .bright), .init(19, 0, 9, 28, .dark), .init(0, 19, 17, 9, .dark)],
    ]

    func testEveryMarkUsesSpecifiedPanesPurePixelGapsAndAppearanceColors() throws {
        for (name, palette) in [
            (NSAppearance.Name.darkAqua, [0x8B7CF6, 0xE8894A, 0xE56BA8, 0x5B8DEF, 0xC79A6B, 0xB56BE0, 0x9AA7B8, 0xD9778A]),
            (.aqua, [0x6A58E0, 0xB8591A, 0xC43F80, 0x2F66CC, 0x8A6234, 0x9140C2, 0x5F6D80, 0xB34C60]),
        ] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for backdrop in [Chrome.panel, Chrome.selected] {
                let background = resolve(backdrop, in: appearance)
                for size in [28, 24, 16] {
                    for scale in [1, 2] {
                        var silhouettes = Set<String>()
                        for (index, hex) in palette.enumerated() {
                            let offset: CGFloat = scale == 1 ? 0.25 : 0.375
                            let image = try render(index + 1, size: size, scale: scale, offset: offset,
                                                   appearance: appearance, background: background)
                            let pixels = try Pixels(image)
                            let bright = color(hex)
                            let dark = bright.withAlphaComponent(0.42).composited(over: background)
                            let tones: [Tone: NSColor] = [.background: background, .dark: dark, .bright: bright]
                            let shape = try verifyPixels(pixels, panes: panes[index], offset: offset,
                                                         size: size, scale: scale, colors: tones)
                            XCTAssertGreaterThanOrEqual(shape.bright.contrastRatio(with: background), 3)
                            XCTAssertTrue(silhouettes.insert(shape.silhouette).inserted,
                                          "造型重複：\(index + 1)，\(size)pt，\(scale)x")
                        }
                    }
                }
            }
        }
    }

    func testMissingOrOutOfRangeMarkDrawsOnlyBackground() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let background = resolve(Chrome.panel, in: appearance)
        for number in [nil, -1, 0, 9] {
            let image = try render(number, size: 24, scale: 2, appearance: appearance, background: background)
            let pixels = try Pixels(image)
            let unchanged = (0..<image.height).allSatisfy { y in
                (0..<image.width).allSatisfy { x in matches(pixels.color(atX: x, y: y), background) }
            }
            XCTAssertTrue(unchanged)
        }
    }

    func testWritesMarkSheetsForBothAppearances() throws {
        for (name, filename) in [(NSAppearance.Name.darkAqua, "department-marks-dark"), (.aqua, "department-marks-light")] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            let background = resolve(Chrome.panel, in: appearance)
            let foreground = resolve(.labelColor, in: appearance)
            let sheet = try bitmapContext(width: 660, height: 430, background: background)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: sheet, flipped: false)
            defer { NSGraphicsContext.restoreGraphicsState() }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .medium), .foregroundColor: foreground,
            ]
            for number in 1...8 {
                NSString(string: String(number)).draw(at: NSPoint(x: 119 + (number - 1) * 68, y: 406),
                                                      withAttributes: attributes)
            }
            for (group, scale) in [1, 2].enumerated() {
                for (row, size) in [28, 24, 16].enumerated() {
                    let centerY = 362 - (group * 3 + row) * 64
                    NSString(string: "\(scale)× · \(size)pt").draw(at: NSPoint(x: 12, y: centerY - 8),
                                                                   withAttributes: attributes)
                    for number in 1...8 {
                        let image = try render(number, size: size, scale: scale, appearance: appearance,
                                               background: background)
                        let pixels = size * scale
                        sheet.draw(image, in: CGRect(x: 123 + (number - 1) * 68 - pixels / 2, y: centerY - pixels / 2,
                                                     width: pixels, height: pixels))
                    }
                }
            }
            let png = NSMutableData()
            let target = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(target, try XCTUnwrap(sheet.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(target))
            let attachment = XCTAttachment(data: png as Data, uniformTypeIdentifier: "public.png")
            attachment.name = filename
            attachment.lifetime = .keepAlways
            add(attachment)
            if let destination = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"] {
                let directory = URL(fileURLWithPath: destination, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: directory.appendingPathComponent(filename).appendingPathExtension("png"), options: .atomic)
            }
        }
    }

    private func verifyPixels(
        _ pixels: Pixels, panes: [Pane], offset: CGFloat, size: Int, scale: Int, colors: [Tone: NSColor]
    ) throws -> (silhouette: String, bright: NSColor) {
        let side = size * scale
        let origin = Int((offset * CGFloat(scale)).rounded())
        let corner = Int(ceil(6 * CGFloat(side) / 28))
        func snap(_ coordinate: CGFloat) -> CGFloat {
            (offset * CGFloat(scale) + coordinate * CGFloat(side) / 28).rounded()
        }
        let rects = panes.map { pane in
            let x = snap(pane.rect.minX)
            let y = snap(pane.rect.minY)
            return (CGRect(x: x, y: y, width: snap(pane.rect.maxX) - x, height: snap(pane.rect.maxY) - y), pane.tone)
        }
        var silhouette = ""
        var sampledBright: NSColor?
        for y in 0..<side {
            for x in 0..<side {
                // 圓角允許抗鋸齒。四個角落以外，每個像素都必須是單一窗格或完整底色。
                guard (corner..<(side - corner)).contains(x) || (corner..<(side - corner)).contains(y) else { continue }
                let point = CGPoint(x: CGFloat(origin + x) + 0.5, y: CGFloat(origin + y) + 0.5)
                let expected = rects.first { $0.0.contains(point) }?.1 ?? .background
                let sampled = pixels.color(atX: origin + x, y: origin + y)
                let expectedColor = try XCTUnwrap(colors[expected])
                if !matches(sampled, expectedColor) {
                    XCTFail("\(size)pt \(scale)x 的 (\(x), \(y)) 應為 \(expected.rawValue) \(expectedColor)，實際為 \(sampled)")
                    return ("", sampled)
                }
                if expected == .bright { sampledBright = sampled }
                silhouette.append(expected == .background ? "0" : "1")
            }
        }
        let background = try XCTUnwrap(colors[.background])
        for x in [origin, origin + side - 1] {
            for y in [origin, origin + side - 1] {
                XCTAssertTrue(matches(pixels.color(atX: x, y: y), background), "外框角落需留底色")
            }
        }
        return (silhouette, try XCTUnwrap(sampledBright))
    }

    private func render(
        _ number: Int?, size: Int, scale: Int, offset: CGFloat = 0, appearance: NSAppearance, background: NSColor
    ) throws -> CGImage {
        let side = size * scale + (offset > 0 ? 2 : 0)
        let bitmap = try bitmapContext(width: side, height: side, background: background)
        bitmap.translateBy(x: 0, y: CGFloat(side))
        bitmap.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        bitmap.translateBy(x: offset, y: offset)
        let mark = DepartmentMarkView(number: number, size: CGFloat(size))
        mark.appearance = appearance
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        mark.draw(mark.bounds)
        return try XCTUnwrap(bitmap.makeImage())
    }

    private func bitmapContext(width: Int, height: Int, background: NSColor) throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(background.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private func resolve(_ color: NSColor, in appearance: NSAppearance) -> NSColor {
        var resolved = NSColor.black
        appearance.performAsCurrentDrawingAppearance { resolved = color.resolvedSRGB }
        return resolved
    }

    private func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    private func matches(_ actual: NSColor, _ expected: NSColor) -> Bool {
        let tolerance: CGFloat = 1.01 / 255
        return abs(actual.redComponent - expected.redComponent) <= tolerance
            && abs(actual.greenComponent - expected.greenComponent) <= tolerance
            && abs(actual.blueComponent - expected.blueComponent) <= tolerance
    }
}
