import AppKit
import XCTest

@MainActor
@discardableResult
func capturePaletteScreenshot(of view: NSView, named name: String, in test: XCTestCase) throws -> NSBitmapImageRep {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
        view.cacheDisplay(in: view.bounds, to: bitmap)
    }
    let srgb = try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .relativeColorimetric))
    let data = try XCTUnwrap(srgb.representation(using: .png, properties: [:]))
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
    attachment.name = name
    attachment.lifetime = .keepAlways
    test.add(attachment)

    if let path = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"] {
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name).appendingPathExtension("png"), options: .atomic)
    }
    return srgb
}
