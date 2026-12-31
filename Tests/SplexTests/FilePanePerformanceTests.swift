import AppKit
import XCTest
@testable import Splex

@MainActor
final class FilePanePerformanceTests: XCTestCase {
    private let tab = TabID()
    private var window: NSWindow!
    private var pane: FilePaneView!

    override func tearDown() async throws {
        pane?.stop()
        pane = nil
        window = nil
    }

    func testLargeFileOpenRewriteAndModePauses() async throws {
        executionTimeAllowance = 60
        let swiftLine = "let value = Foundation.Data(count: 12) // 說明\n"
        for bytes in [1_000_000, 1_900_000] {
            makePane(width: 600)
            let swift = String(repeating: swiftLine, count: bytes / swiftLine.utf8.count)
            try await show(swift + "END_A", as: "large.swift", mode: .source, ending: "END_A", action: "開啟")
            try await show(swift + "END_B", as: "large.swift", mode: .source, ending: "END_B", action: "覆寫")
        }

        let field = "{\"id\":123,\"name\":\"value\",\"ok\":true},"
        for bytes in [400_000, 800_000, FilePaneReader.byteLimit] {
            makePane(width: 600)
            let json = "[" + String(repeating: field, count: (bytes - 3) / field.utf8.count) + "0]"
            try await show(json, as: "long.json", mode: .source, ending: "0]", action: "開啟")
            XCTAssertEqual(pane.text.textStorage?.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor,
                           NSColor.labelColor)
        }

        makePane(width: 130)
        let plain = String(repeating: "abcdefg ", count: FilePaneReader.byteLimit / 8 - 1) + "END_TEXT"
        try await show(plain, as: "long.txt", mode: .source, ending: "END_TEXT", action: "窄窗開啟")
        let resizeStart = ProcessInfo.processInfo.systemUptime
        pane.setFrameSize(CGSize(width: 120, height: pane.frame.height))
        print("FilePaneReview long.txt \(plain.utf8.count) B 窄窗改寬：停頓 \(try paintAndMeasure(since: resizeStart)) ms")

        makePane(width: 600)
        let paragraph = "**粗體** `code` [連結](a.md) 文字 "
        let markdown = String(repeating: paragraph, count: 400_000 / paragraph.utf8.count) + "\nEND_MD"
        try await show(markdown, as: "long.md", mode: .preview, ending: "END_MD", action: "單段預覽")
        try await show(markdown, as: "long.md", mode: .source, ending: "END_MD", action: "切換原始碼")
        try await show(markdown, as: "long.md", mode: .preview, ending: "END_MD", action: "切回預覽")

        makePane(width: 130)
        let swift = String(repeating: swiftLine, count: 60_000 / swiftLine.utf8.count) + "END_LONG"
        try await show(swift, as: "shrink.swift", mode: .source, ending: "END_LONG", action: "開啟")
        pane.text.scrollToEndOfDocument(nil)
        XCTAssertGreaterThan(pane.scroll.contentView.bounds.minY, 500)
        try await show("END_SHORT", as: "shrink.swift", mode: .source, ending: "END_SHORT", action: "底部縮為一行")
        XCTAssertEqual(pane.scroll.contentView.bounds.minY, 0, accuracy: 1)
    }

    func testReadabilityLimitSkipsOnlyLongSourceLines() {
        let short = "let value = 1"
        let long = "let value = " + String(repeating: "1 + ", count: FilePaneSourceLayout.highlightedLineLimit) + "0"
        let source = FilePaneSourceLayout("\(short)\n\(long)\n\(short)", path: "/tmp/example.swift")
        let last = short.utf16.count + long.utf16.count + 2
        XCTAssertEqual(source.starts, [0, short.utf16.count + 1, last])
        XCTAssertTrue(source.tokens.contains { $0.range.lowerBound == 0 })
        XCTAssertTrue(source.tokens.contains { $0.range.lowerBound == last })
        XCTAssertFalse(source.tokens.contains { $0.range.lowerBound > short.utf16.count && $0.range.lowerBound < last })
    }

    private func makePane(width: CGFloat) {
        pane?.stop()
        let frame = CGRect(x: 0, y: 0, width: width, height: 600)
        pane = FilePaneView()
        pane.reader = FilePaneReader(read: { _, _ in nil })
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: frame)
        window.contentView = host
        pane.frame = host.bounds
        host.addSubview(pane)
    }

    private func show(_ text: String, as name: String, mode: FilePaneState.Mode, ending: String, action: String) async throws {
        let path = "/tmp/\(name)"
        var contents = FilePaneContents()
        contents.update(with: FilePaneSnapshot(path: path, content: .text(text, encoding: .utf8, bytes: text.utf8.count)))
        let start = ProcessInfo.processInfo.systemUptime
        let deadline = start + 15
        pane.configure(FilePaneState(path: path, mode: mode), tabID: tab, focused: true, contents: contents, visible: true)
        var sample = start
        var longest = 0
        while !pane.text.string.hasSuffix(ending) || pane.text.showsLineNumbers != (mode == .source) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                return XCTFail("\(name) \(action) 應在期限前顯示")
            }
            try await Task.sleep(for: .milliseconds(5))
            let now = ProcessInfo.processInfo.systemUptime
            longest = max(longest, Int((now - sample - 0.005) * 1000))
            sample = now
        }
        longest = max(longest, try paintAndMeasure(since: ProcessInfo.processInfo.systemUptime))
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        print("FilePaneReview \(name) \(text.utf8.count) B \(action)：停頓 \(longest) ms，完成 \(elapsed) ms")
        let visible = pane.text.convert(pane.scroll.contentView.bounds, from: pane.scroll.contentView)
            .offsetBy(dx: -pane.text.textContainerOrigin.x, dy: -pane.text.textContainerOrigin.y)
        let layout = try XCTUnwrap(pane.text.layoutManager)
        let container = try XCTUnwrap(pane.text.textContainer)
        XCTAssertGreaterThan(layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container).length, 0)
    }

    private func paintAndMeasure(since start: TimeInterval) throws -> Int {
        window.layoutIfNeeded()
        pane.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
        pane.cacheDisplay(in: pane.bounds, to: bitmap)
        return Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
}
