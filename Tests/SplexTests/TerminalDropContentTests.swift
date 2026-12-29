import AppKit
import XCTest
@testable import Splex

/// 拖放到終端機的內容：檔案輸入跳脫後的路徑，網址與文字直接輸入。
@MainActor
final class TerminalDropContentTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexTests.drop.\(UUID().uuidString)"))
        pasteboard.clearContents()
    }

    override func tearDown() async throws {
        pasteboard.releaseGlobally()
        pasteboard = nil
        try await super.tearDown()
    }

    // MARK: - 路徑跳脫

    func testPlainPathIsUnchanged() {
        XCTAssertEqual(TerminalDropContent.shellEscaped("/Users/me/shot.png"), "/Users/me/shot.png")
    }

    func testShellSpecialCharactersAreBackslashEscaped() {
        XCTAssertEqual(
            TerminalDropContent.shellEscaped("/tmp/My Shot (1).png"),
            #"/tmp/My\ Shot\ \(1\).png"#)
        XCTAssertEqual(
            TerminalDropContent.shellEscaped(##"/tmp/a'b"c$d&e;f|g*h?i[j]k{l}m<n>o!p#q`r\s~"##),
            ##"/tmp/a\'b\"c\$d\&e\;f\|g\*h\?i\[j\]k\{l\}m\<n\>o\!p\#q\`r\\s\~"##)
    }

    func testNonASCIIPathIsKept() {
        XCTAssertEqual(TerminalDropContent.shellEscaped("/tmp/截圖 1.png"), #"/tmp/截圖\ 1.png"#)
    }

    // MARK: - 剪貼簿內容

    func testFilesBecomeEscapedPathsSeparatedBySpace() {
        pasteboard.writeObjects([
            URL(fileURLWithPath: "/tmp/a b.png") as NSURL,
            URL(fileURLWithPath: "/tmp/c.txt") as NSURL,
        ])
        XCTAssertEqual(TerminalDropContent.text(from: pasteboard), #"/tmp/a\ b.png /tmp/c.txt"#)
    }

    func testWebURLIsInsertedAsIs() {
        pasteboard.writeObjects([URL(string: "https://example.com/a?b=1&c=2")! as NSURL])
        XCTAssertEqual(TerminalDropContent.text(from: pasteboard), "https://example.com/a?b=1&c=2")
    }

    func testPlainTextIsInsertedAsIs() {
        pasteboard.setString("echo 'hello world'", forType: .string)
        XCTAssertEqual(TerminalDropContent.text(from: pasteboard), "echo 'hello world'")
    }

    func testDropPrefersFileThenURLOverTextAndIgnoresImages() throws {
        let file = URL(fileURLWithPath: "/tmp/有 空白")
        let url = try XCTUnwrap(URL(string: "https://example.test/drop"))
        XCTAssertTrue(pasteboard.writeObjects([url as NSURL, file as NSURL, "caption" as NSString]))
        XCTAssertEqual(TerminalDropContent.text(from: pasteboard), #"/tmp/有\ 空白"#)

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([url as NSURL, "title" as NSString]))
        XCTAssertEqual(TerminalDropContent.text(from: pasteboard), url.absoluteString)

        pasteboard.clearContents()
        pasteboard.declareTypes([.png], owner: nil)
        XCTAssertNil(TerminalDropContent.text(from: pasteboard))
    }

    func testEmptyPasteboardHasNoContent() {
        XCTAssertNil(TerminalDropContent.text(from: pasteboard))
    }

    func testAcceptedTypesIncludeFilesURLsAndText() {
        XCTAssertTrue(TerminalDropContent.acceptedTypes.contains(.fileURL))
        XCTAssertTrue(TerminalDropContent.acceptedTypes.contains(.URL))
        XCTAssertTrue(TerminalDropContent.acceptedTypes.contains(.string))
    }
}
