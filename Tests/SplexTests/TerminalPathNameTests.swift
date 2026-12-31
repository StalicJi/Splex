import Foundation
import XCTest
@testable import Splex

final class TerminalPathNameTests: XCTestCase {
    private var directory: URL!
    private var cwd: String { directory.appendingPathComponent("work").path }
    private var home: String { directory.appendingPathComponent("home").path }
    private let readme = "README.md"
    private let docsFile = "Docs/a.md"
    private let parser = "Sources/Parser.swift"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        for name in ["README.md", "Docs/a.md", "Docs/b.md", "LICENSE", "Sources/Parser.swift", "src/foo.ts",
                     "說明.md", "讀我.md", "Docs/讀我.md", "a.md", "page.tsx", "a(1).md", "+page.svelte",
                     "報告（新）.md", "計畫，第一版.md", "app/(group)/[slug]/(x)/page.tsx", "Docs/甲、乙.md",
                     "../home/h.md", "../x.md"] { try put(name) }
        try FileManager.default.createSymbolicLink(atPath: cwd + "/link.md", withDestinationPath: docsFile)
        XCTAssertEqual(mkfifo(cwd + "/pipe.md", 0o600), 0)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func put(_ name: String) throws {
        let url = URL(fileURLWithPath: cwd + "/" + name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try name.write(to: url, atomically: true, encoding: .utf8)
    }

    private func check(_ text: String, _ part: String, _ target: String?, line: UInt = #line) {
        guard let range = text.range(of: part) else { return XCTFail(part, line: line) }
        for i in text[range].indices {
            let result = TerminalPathName.resolve(text: text, offset: text[..<i].utf16.count, directory: cwd, home: home)
            let expected = target.map {
                ($0 == "home/h.md" || $0 == "x.md" ? directory.path : cwd) + "/" + $0
            }
            XCTAssertEqual(result, expected, "\(text) 點 \(text[i])", line: line)
        }
    }

    func testD1() {
        check("- README.md", "README.md", readme)
        check("見 README.md.", "README.md", readme)
        check("LICENSE file", "LICENSE", "LICENSE")
        check("說明.md", "說明.md", "說明.md")
    }

    func testD2() {
        check("Read(Docs/a.md)", "Docs/a.md", docsFile)
        check("`README.md`。", "README.md", readme)
        check("**README.md**", "README.md", readme)
        check("│README.md│", "README.md", readme)
        check("Docs/讀我.md（新）", "Docs/讀我.md", "Docs/讀我.md")
        check("(see README.md)", "README.md", readme)
        check("[讀我](Docs/a.md)", "Docs/a.md", docsFile)
    }

    func testD3() {
        check("看README.md的說明", "README.md", readme)
        check("看Docs/a.md的說明", "Docs/a.md", docsFile)
    }

    func testD4() {
        check("\(parser):12", "\(parser):12", parser)
        check("\(parser):12:5: error: x", "\(parser):12:5", parser)
        check("Docs/a.md#L12", "Docs/a.md#L12", docsFile)
        check("README.md:let x = 1", "README.md", readme)
        check("\(parser):備註", parser, parser)
        check("src/foo.ts(12,5): error", "src/foo.ts", "src/foo.ts")
    }

    func testD5() {
        check("@README.md", "README.md", readme)
        check("--file=README.md", "README.md", readme)
        check("README.md,LICENSE", "LICENSE", "LICENSE")
        check("README.md,LICENSE", "README.md", readme)
    }

    func testD6() {
        check("a(1).md", "a(1).md", "a(1).md")
        check("Update(app/(group)/[slug]/(x)/page.tsx)", "app/(group)/[slug]/(x)/page.tsx", "app/(group)/[slug]/(x)/page.tsx")
        check("+page.svelte", "+page.svelte", "+page.svelte")
        check("報告（新）.md", "報告（新）.md", "報告（新）.md")
    }

    func testD7() {
        check(cwd + "/Docs/a.md", cwd + "/Docs/a.md", docsFile)
        check("~/h.md", "~/h.md", "home/h.md")
        check("./README.md", "./README.md", readme)
        check("../x.md", "../x.md", "x.md")
        check("link.md", "link.md", docsFile)
    }

    func testD8() {
        check("⏺ Read(Docs/a.md)", "Docs/a.md", docsFile)
        check("⎿  README.md", "README.md", readme)
        check("⏺README.md", "README.md", readme)
        check("⎿README.md", "README.md", readme)
    }

    func testD9() {
        check("Other/README.md", "README.md", nil)
        check("Other/讀我.md", "讀我.md", nil)
        check("Other/中文README.md", "README.md", nil)
        check("Other/(x)/page.tsx", "page.tsx", nil)
        check("app/(old)/page.tsx", "page.tsx", nil)
        check("Other/（舊）README.md", "README.md", nil)
        check("b/Docs/a.md", "Docs/a.md", nil)
        check("Other/│README.md", "README.md", nil)
        check("Other/a=README.md", "README.md", nil)
        check("README.md:old/other", "README.md", nil)
    }

    func testD10() {
        check("old-README.md", "README.md", nil)
        check("README.md.bak", "README.md", nil)
        check("…/README.md", "README.md", nil)
        check("README(old).md", "README(old).md", nil)
        check("pipe.md", "pipe.md", nil)
        check("README\u{200B}.md", "README", nil)
        check("\u{202E}README.md", "README.md", nil)
        check("README.md👩\u{200D}💻", "README.md", nil)
        check("README.md👍", "README.md", readme)
    }

    func testD13() {
        check(String(repeating: "x", count: 507) + ",README.md," + String(repeating: "y", count: 506), readme, readme)
        check(String(repeating: "x", count: 507) + ",README.md," + String(repeating: "y", count: 507), readme, nil)
    }

    func testD11() {
        check("very/long/\nREADME.md", "README.md", nil)
        check("Other/\n  `README.md`", "README.md", nil)
    }

    func testD12() {
        check("https://example.test/README.md", "README.md", nil)
        check("https://example.test/?f=README.md", "README.md", nil)
        check("[README.md](https://example.test/x)", "README.md", nil)
        check("file://\(cwd)/README.md", "README.md", nil)
        check("見 https://example.test 與 README.md", "README.md", readme)
    }

    func testD15() {
        check("計畫，第一版.md", "，", nil)
        check("Docs/a.md、Docs/b.md", "、", nil)
        check("README.md，見https://example.test/README.md", "README.md", readme)
        check("README.md，見https://example.test/README.md", "https://example.test/README.md", nil)
        check("Docs/a.md、Docs/b.md", "Docs/a.md", docsFile)
        check("Docs/a.md、Docs/b.md", "Docs/b.md", "Docs/b.md")
        check("改了Docs/a.md，也改了README.md。", "Docs/a.md", docsFile)
        check("改了Docs/a.md，也改了README.md。", "README.md", readme)
        check("計畫，第一版.md", "計畫", "計畫，第一版.md")
        check("計畫，第一版.md", "第一版.md", "計畫，第一版.md")
        check("Docs/甲、乙.md", "乙.md", "Docs/甲、乙.md")
        check("README.md：說明", "README.md", readme)
        check("網址是https://example.test/a，檔案是README.md", "README.md", readme)
    }

    func testD14() throws {
        for name in ["README.md.", "a,b", parser + ":12"] { try put(name) }
        check("README.md..", "README.md", "README.md.")
        check("a,b", "a", "a,b")
        check("a,b", "b", "a,b")
        check("a,b", ",", nil)
        check(parser + ":12", parser + ":12", parser + ":12")
    }
}
