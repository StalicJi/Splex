import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotAvatarTests: XCTestCase {
    func testRobotPixelsAtEverySizeAndScale() throws {
        // 取自定案的 robots.md，獨立核對色塊、各格與方向。
        let artwork = [
            (0x3f6f8f, "...##... ######## #oo##oo# #oo##oo# ######## ##oooo## ######## .##..##."),
            (0x8a5a3c, ".######. ######## #oooooo# #o#oo#o# #oooooo# ######## .######. ..####.."),
            (0x5b6b3f, ".#....#. .#....#. ######## ##o##o## ######## #o#oo#o# ######## ########"),
            (0x6b5080, "..####.. .#....#. ######## ##o##o## ######## ##oooo## .######. ..####.."),
            (0x2f7470, "...##... ######## ##oooo## #oo##oo# #oo##oo# ##oooo## ######## .##..##."),
            (0x8a4a5a, ".######. .#o##o#. .######. ...##... ######## #oo##oo# ######## .##..##."),
            (0x54608f, "######## #oooooo# #o#oo#o# #oooooo# #oo##oo# ######## ...##... .######."),
            (0x7a6a2f, ".....##. .....#.. .######. .#o##o#. .######. .#o#o##. .######. ..#..#.."),
        ]
        XCTAssertEqual(BotAvatarStyle.robots, [.square, .visor, .antennae, .headphones, .cyclops, .rover,
                                               .screen, .tiltedAntenna])
        for (style, expected) in zip(BotAvatarStyle.robots, artwork) {
            for (size, side, cell): (BotAvatar.Size, Int, Int) in [
                (.small, 20, 2), (.message, 24, 2), (.profile, 32, 3), (.picker, 40, 4),
            ] {
                for scale in [1, 2] {
                    let view = BotAvatar(style, size: size)
                    XCTAssertFalse(view.isAccessibilityElement())
                    let image = try botBitmap(view, scale: scale)
                    XCTAssertEqual(image.pixelsWide, side * scale)
                    let inset = (side - 8 * cell) / 2 * scale
                    let step = cell * scale
                    for (y, row) in expected.1.split(separator: " ").enumerated() {
                        for (x, value) in row.enumerated() {
                            let offsets = [(0, 0), (step - 1, 0), (0, step - 1), (step - 1, step - 1),
                                           (step / 2, step / 2)]
                            for (dx, dy) in offsets {
                                let point = (inset + x * step + dx, inset + y * step + dy)
                                XCTAssertEqual(rgb(image.colorAt(x: point.0, y: point.1)),
                                               value == "#" ? 0xffffff : expected.0,
                                               "\(style) \(side)pt \(scale)x 格 (\(x),\(y))")
                            }
                        }
                    }
                    let base = try XCTUnwrap(image.colorAt(x: side * scale / 2, y: 0))
                    XCTAssertGreaterThanOrEqual(NSColor.white.contrastRatio(with: base), 3)
                }
            }
        }
    }

    func testRoleGlyphEndpoints() throws {
        let expected: [[CGPoint]] = [
            points(9, 21, 16, 28, 31, 12),
            points(15, 12, 7, 20, 15, 28, 25, 12, 33, 20, 25, 28),
            points(12, 8, 23, 8, 29, 14, 29, 32, 12, 32, 17, 19, 24, 19, 17, 25, 24, 25),
            points(16, 8, 24, 8, 18, 8, 18, 17, 10, 30, 12, 33, 28, 33, 30, 30, 22, 17, 22, 8, 14, 25, 26, 25),
        ]
        XCTAssertEqual(BotAvatarStyle.roles, [.review, .development, .document, .testing])
        for (style, shape) in zip(BotAvatarStyle.roles, expected) {
            let glyph = try XCTUnwrap(style.glyph)
            var vertices: [CGPoint] = []
            var curves = 0
            var closures = 0
            glyph.applyWithBlock { element in
                switch element.pointee.type {
                case .moveToPoint, .addLineToPoint: vertices.append(element.pointee.points[0])
                case .addCurveToPoint:
                    vertices.append(element.pointee.points[2])
                    curves += 1
                case .closeSubpath: closures += 1
                default: XCTFail("未預期的路徑")
                }
            }
            XCTAssertEqual(vertices, shape, "\(style)")
            XCTAssertEqual(curves, style == .testing ? 2 : 0)
            XCTAssertEqual(closures, style == .document ? 1 : 0)
        }
    }

    func testGroupLayersAt1xAnd2x() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        var surfaces: [NSColor] = []
        appearance.performAsCurrentDrawingAppearance {
            surfaces = [Chrome.panel, Chrome.hover, Chrome.selected].map(\.resolvedSRGB)
        }
        let members = BotAvatarStyle.robots.prefix(5).map { style in
            BotGroupMemberPresentation(bot: Bot(id: BotID(), configuration: .init(
                name: style.spokenName, responsibility: "", agent: .codex, projectID: ProjectID(), avatar: style)),
                roleName: "測試成員")
        }
        var images: [[NSBitmapImageRep]] = []
        for (row, count) in [1, 2, 3, 5].enumerated() {
            let avatar = BotGroupAvatar(Array(members.prefix(count)))
            avatar.appearance = appearance
            XCTAssertEqual(avatar.bounds.size, NSSize(width: 32, height: 32))
            images.append([])
            for scale in [1, 2] {
                let image = try botBitmap(avatar, scale: scale)
                images[row].append(image)
                func pixel(_ x: Int, _ y: Int) -> NSColor? {
                    image.colorAt(x: x * scale, y: y * scale)
                }
                XCTAssertEqual(rgb(pixel(8, 0)), 0x3f6f8f)
                XCTAssertEqual(rgb(pixel(16, 0)), count >= 3 ? 0x8a5a3c : 0x3f6f8f)
                if count == 2 {
                    for x in [10, 11] { XCTAssertEqual(pixel(x, 18)?.alphaComponent, 0) }
                    XCTAssertEqual(rgb(pixel(12, 18)), 0x8a5a3c)
                    XCTAssertEqual(rgb(pixel(9, 18)), 0x3f6f8f)
                    for color in surfaces {
                        let row = NSView(frame: avatar.bounds)
                        row.appearance = appearance
                        row.wantsLayer = true
                        row.layer?.backgroundColor = color.resolvedSRGB.cgColor
                        row.addSubview(avatar)
                        let composed = try botBitmap(row, scale: scale)
                        XCTAssertEqual(rgb(composed.colorAt(x: 11 * scale, y: 18 * scale)), rgb(color.resolvedSRGB))
                        avatar.removeFromSuperview()
                    }
                } else if count >= 3 {
                    XCTAssertEqual(rgb(pixel(22, 1)), 0x8a5a3c)
                    let bottom = try XCTUnwrap(pixel(16, 30))
                    if count == 3 {
                        XCTAssertEqual(rgb(bottom), 0x5b6b3f)
                    } else {
                        let background = 0x454545
                        XCTAssertEqual(rgb(bottom), background)
                        XCTAssertTrue((13..<26).contains { x in (17..<27).contains { y in
                            rgb(pixel(x, y)) != background && pixel(x, y)?.alphaComponent == 1
                        }}, "看得到疊放人數")
                    }
                }
            }
        }
        let board = try XCTUnwrap(CGContext(data: nil, width: 112, height: 272, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        board.setFillColor(try XCTUnwrap(surfaces.first).cgColor)
        board.fill(NSRect(x: 0, y: 0, width: 112, height: 272))
        for (index, pair) in images.enumerated() {
            for (column, image) in pair.enumerated() {
                let side = CGFloat(image.pixelsWide)
                board.draw(try XCTUnwrap(image.cgImage),
                           in: NSRect(x: column == 0 ? 4 : 44, y: CGFloat(3 - index) * 68 + 2, width: side, height: side))
            }
        }
        try writeAvatarShot(NSBitmapImageRep(cgImage: try XCTUnwrap(board.makeImage())), name: "avatars-group-1-2-3-5")
    }

    private func points(_ values: Int...) -> [CGPoint] {
        stride(from: 0, to: values.count, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
    }

    private func rgb(_ color: NSColor?) -> Int? {
        guard let color = color?.usingColorSpace(.sRGB), color.alphaComponent > 0 else { return nil }
        return [color.redComponent, color.greenComponent, color.blueComponent].reduce(0) {
            ($0 << 8) | Int(($1 * 255).rounded())
        }
    }
}

@MainActor
func botBitmap(_ view: NSView, scale: Int) throws -> NSBitmapImageRep {
    view.layoutSubtreeIfNeeded()
    let rect = view.bounds
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(ceil(rect.width * CGFloat(scale))),
        pixelsHigh: Int(ceil(rect.height * CGFloat(scale))), bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = rect.size
    view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: bitmap) }
    return bitmap
}

@MainActor
func writeAvatarShot(_ bitmap: NSBitmapImageRep, name: String) throws {
    guard let path = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !path.isEmpty else { return }
    let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name + ".png")
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
}
