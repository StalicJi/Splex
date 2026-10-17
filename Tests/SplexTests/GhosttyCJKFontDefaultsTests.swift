import XCTest
@testable import Splex

/// 預設的 CJK 字型對應：依偏好語言選字型，注音也要包含在內（注音組字曾讓整串中文變成標楷體）。
final class GhosttyCJKFontDefaultsTests: XCTestCase {
    func testTraditionalChineseMapsHanAndBopomofoToPingFangTC() throws {
        let line = try XCTUnwrap(GhosttyCJKFontDefaults.configLine(preferredLanguages: ["zh-Hant-TW", "en-TW"]))
        XCTAssertTrue(line.hasPrefix("font-codepoint-map = "))
        XCTAssertTrue(line.hasSuffix("=PingFang TC"))
        XCTAssertTrue(line.contains("U+4E00-U+9FFF"))
        XCTAssertTrue(line.contains("U+3100-U+312F"), "注音（例如 ㄨ U+3128）要對應到同一個字型")
    }

    func testFontFollowsFirstCJKLanguage() {
        func font(_ languages: [String]) -> String? {
            GhosttyCJKFontDefaults.configLine(preferredLanguages: languages)?.components(separatedBy: "=").last
        }
        XCTAssertEqual(font(["en-US", "zh-Hans-CN"]), "PingFang SC", "略過非 CJK 語言")
        XCTAssertEqual(font(["zh-HK"]), "PingFang HK")
        XCTAssertEqual(font(["ja-JP"]), "Hiragino Sans")
        XCTAssertEqual(font(["ko-KR"]), "Apple SD Gothic Neo")
        XCTAssertNil(font(["en-US", "fr-FR"]), "沒有 CJK 語言時不改 Ghostty 的行為")
    }
}
