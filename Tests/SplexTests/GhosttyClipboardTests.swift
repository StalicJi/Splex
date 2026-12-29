import AppKit
import XCTest
@testable import Splex

@MainActor
final class GhosttyClipboardTests: XCTestCase {
    func testObjectOnlyPasteboardsExposeNoMIMEsOrReadItems() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let url = try XCTUnwrap(URL(string: "https://example.test/"))
        for object in [URL(fileURLWithPath: "/tmp/file"), url] {
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects([object as NSURL]))
            XCTAssertTrue(GhosttyClipboard.availableMimes(in: pasteboard).isEmpty)
            for mime in ["text/plain", "text/uri-list"] {
                XCTAssertTrue(GhosttyClipboard.readItems(from: pasteboard, requestedMimes: [mime]).isEmpty)
            }
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("text", forType: .string))
        XCTAssertEqual(GhosttyClipboard.availableMimes(in: pasteboard), ["text/plain"])
        XCTAssertEqual(
            GhosttyClipboard.readItems(from: pasteboard, requestedMimes: ["text/plain", "text/uri-list"]),
            [.plainText("text")])
    }
}
