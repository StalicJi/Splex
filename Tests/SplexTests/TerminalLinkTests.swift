import GhosttyKit
import XCTest
@testable import Splex

/// 終端機輸出不可信：⌘ 點連結不能直接執行本機程式，也不能把畫面上看不出來的目標交給系統開啟。
final class TerminalLinkTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexTerminalLinkTests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func file(_ name: String, permissions: Int = 0o644) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try "x\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        return url
    }

    private func decision(_ text: String, _ source: TerminalLink.Source) -> TerminalLink.Decision {
        TerminalLink(text: text, source: source).decision
    }

    // MARK: - 直接開啟

    func testDetectsOnlyTheWebLinkAtTheClickedOffset() throws {
        let first = "HTTPS://example.com/a:b?c=1"
        let second = "http://example.org:8080/path"
        let line = "👩🏻‍💻 看 \(first) 與 \(second) 或 file:///tmp/hello"
        let text = line as NSString
        for url in [first, second] {
            let range = text.range(of: url)
            for offset in range.location..<NSMaxRange(range) {
                XCTAssertEqual(TerminalLink.detectWebLink(in: line, atUTF16Offset: offset),
                               TerminalLink(text: url, source: .detected))
            }
            XCTAssertNil(TerminalLink.detectWebLink(in: line, atUTF16Offset: NSMaxRange(range)))
        }
        XCTAssertNil(TerminalLink.detectWebLink(in: line, atUTF16Offset: text.range(of: "file").location))
        XCTAssertNil(TerminalLink.detectWebLink(in: line, atUTF16Offset: -1))
        XCTAssertNil(TerminalLink.detectWebLink(in: line, atUTF16Offset: text.length))
    }

    func testWebLinkTrimsExternalPunctuationBeforeCheckingTheClick() {
        let docs = "https://example.com/docs"
        let wiki = "https://en.wikipedia.org/wiki/Foo_(bar)"
        for (leading, url, trailing) in [
            ("(", docs, ")"), ("", docs, ","), ("", docs, "."), ("", docs, ";!?"),
            ("[", docs, "]"), ("<", docs, ">"), ("\"", docs, "\""), ("“", docs, "”"),
            ("", wiki, ""), ("(", wiki, ")."), ("[", "https://[2001:db8::1]", "]"),
        ] {
            let line = leading + url + trailing
            let endOfURL = leading.utf16.count + url.utf16.count
            for offset in leading.utf16.count..<endOfURL {
                XCTAssertEqual(TerminalLink.detectWebLink(in: line, atUTF16Offset: offset),
                               TerminalLink(text: url, source: .detected), line)
            }
            for offset in endOfURL..<line.utf16.count {
                XCTAssertNil(TerminalLink.detectWebLink(in: line, atUTF16Offset: offset), line)
            }
        }
    }

    func testWebLinkStopsAtCJKPunctuationBeforeAdjacentText() {
        let url = "https://example.com/說明"
        let separators = "」』）】〉》”’，。；：！？、…".map { ("", "\($0)後續") }
        for (leading, trailing) in [("「", "」是說明頁"), ("（", "）後續")] + separators {
            let line = leading + url + trailing
            let endOfURL = leading.utf16.count + url.utf16.count
            XCTAssertEqual(TerminalLink.detectWebLink(in: line, atUTF16Offset: endOfURL - 1),
                           TerminalLink(text: url, source: .detected), line)
            for offset in endOfURL..<line.utf16.count {
                XCTAssertNil(TerminalLink.detectWebLink(in: line, atUTF16Offset: offset), line)
            }
        }
    }

    func testWebAndMailLinksOpenDirectly() throws {
        for text in ["http://example.com", "https://example.com/a?b=c#d", "mailto:user@example.com", "HTTPS://example.com"] {
            let url = try XCTUnwrap(URL(string: text))
            XCTAssertEqual(decision(text, .osc8), .allow(url), text)
            XCTAssertEqual(decision(text, .detected), .allow(url), text)
        }
    }

    func testPlainFilesAndFoldersOpenDirectly() throws {
        let document = try file("說明 1.txt")

        XCTAssertEqual(decision(document.absoluteString, .osc8), .allow(document))
        XCTAssertEqual(decision(document.path, .detected), .allow(document), "輸出裡的路徑")
        guard case .allow(let folder) = decision(directory.path, .detected) else { return XCTFail("資料夾") }
        XCTAssertEqual(folder.path, directory.path)
    }

    func testDetectedHomePathExpandsTilde() {
        guard case .allow(let url) = decision("~/", .detected) else { return XCTFail("家目錄") }
        XCTAssertEqual(url.path, URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path)
    }

    /// Ghostty 自己寫出的檔案不是終端機輸出指定的。
    func testGeneratedFilesOpenWithoutChecks() {
        XCTAssertEqual(decision("/tmp/不存在.txt", .generated), .allow(URL(fileURLWithPath: "/tmp/不存在.txt")))
    }

    // MARK: - 擋下

    func testExecutableFilesAreBlocked() throws {
        for name in ["run.command", "run.tool", "run.sh", "run.terminal", "run.workflow", "Evil.app", "a.webloc", "a.pkg"] {
            let url = try file(name)
            XCTAssertEqual(decision(url.absoluteString, .osc8), .deny(.unsafeFile), name)
            XCTAssertEqual(decision(url.path, .detected), .deny(.unsafeFile), name)
        }
    }

    func testExecutableBitIsBlockedRegardlessOfName() throws {
        let url = try file("readme.txt", permissions: 0o755)
        XCTAssertEqual(decision(url.absoluteString, .osc8), .deny(.unsafeFile))
    }

    func testApplicationBundleFolderIsBlocked() throws {
        let app = directory.appendingPathComponent("Evil.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertEqual(decision(app.absoluteString, .osc8), .deny(.unsafeFile))
    }

    func testSymlinkIsJudgedByItsTarget() throws {
        let payload = try file("payload.command")
        let link = directory.appendingPathComponent("readme.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: payload)
        XCTAssertEqual(decision(link.absoluteString, .osc8), .deny(.unsafeFile))
    }

    func testDeviceAndMissingFilesAreBlocked() {
        XCTAssertEqual(decision("file:///dev/null", .osc8), .deny(.inaccessibleFile))
        XCTAssertEqual(decision("file:///不存在的路徑".addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)!, .osc8),
                       .deny(.inaccessibleFile))
    }

    func testRemoteFileHostIsBlocked() {
        XCTAssertEqual(decision("file://server/share/a.txt", .osc8), .deny(.malformed))
    }

    func testLocalhostFileURLIsLocal() throws {
        let document = try file("a.txt")
        XCTAssertEqual(decision("file://localhost\(document.path)", .osc8), .allow(document))
    }

    func testOSC8WithoutSchemeIsBlocked() throws {
        let document = try file("a.txt")
        XCTAssertEqual(decision(document.path, .osc8), .deny(.malformed))
        XCTAssertEqual(decision("", .osc8), .deny(.malformed))
    }

    func testWebURLWithoutHostAndEmptyMailAreBlocked() {
        XCTAssertEqual(decision("https:relative", .osc8), .deny(.invalidWebURL))
        XCTAssertEqual(decision("http:///x", .osc8), .deny(.invalidWebURL))
        XCTAssertEqual(decision("mailto:", .osc8), .deny(.malformed))
    }

    func testInvisibleOrReorderingCharactersAreBlocked() {
        for scalar in ["\u{0A}", "\u{85}", "\u{202E}", "\u{200B}", "\u{2028}", "\u{FEFF}"] {
            XCTAssertEqual(decision("https://example.com/a\(scalar)b", .osc8), .deny(.unsafeCharacters))
            XCTAssertEqual(decision("/tmp/a\(scalar)b", .detected), .deny(.unsafeCharacters), "編碼成網址之前就要擋")
        }
    }

    // MARK: - 先問

    func testOtherSchemesNeedConfirmation() throws {
        for text in ["smb://server/share", "vscode://file/tmp/a.swift", "ssh://example.com", "x-custom:run"] {
            let url = try XCTUnwrap(URL(string: text))
            XCTAssertEqual(decision(text, .osc8), .confirm(url), text)
            XCTAssertEqual(decision(text, .detected), .confirm(url), text)
        }
    }

    // MARK: - 顯示的目標

    func testDisplayTextShowsTheRealTarget() {
        XCTAssertEqual(TerminalLink(text: "/tmp/x/../payload.command", source: .detected).displayText,
                       URL(fileURLWithPath: "/tmp/payload.command").resolvingSymlinksInPath().path)
        XCTAssertEqual(TerminalLink(text: "https://example.com/a\u{202E}b", source: .osc8).displayText,
                       "https://example.com/a\\u{202E}b")
    }

    // MARK: - libghostty 的 action

    private func link(_ text: String, kind: ghostty_action_open_url_kind_e) -> TerminalLink? {
        text.withCString {
            TerminalLink(ghostty_action_open_url_s(kind: kind, url: $0, len: UInt(text.utf8.count)))
        }
    }

    func testActionKindsMapToSources() {
        XCTAssertEqual(link("https://a.b", kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8),
                       TerminalLink(text: "https://a.b", source: .osc8))
        XCTAssertEqual(link("/tmp/a", kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN),
                       TerminalLink(text: "/tmp/a", source: .detected))
        XCTAssertEqual(link("/tmp/a", kind: GHOSTTY_ACTION_OPEN_URL_KIND_TEXT),
                       TerminalLink(text: "/tmp/a", source: .generated))
        XCTAssertEqual(link("/tmp/a", kind: GHOSTTY_ACTION_OPEN_URL_KIND_HTML),
                       TerminalLink(text: "/tmp/a", source: .generated))
    }

    /// 之後的 libghostty 加了新種類時，先當成不可信。
    func testUnknownFutureKindIsUntrusted() {
        XCTAssertEqual(link("/tmp/a", kind: ghostty_action_open_url_kind_e(rawValue: 99))?.source, .osc8)
    }
}
