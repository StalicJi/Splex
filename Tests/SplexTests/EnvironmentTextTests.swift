import XCTest
@testable import Splex

/// 環境變數的多行文字格式（類似 .env 檔）。
final class EnvironmentTextTests: XCTestCase {
    func testParsesKeyValueLinesIgnoringBlankLinesAndComments() throws {
        let text = """
            # API 設定
            API_URL=https://example.com/a=b

            export NODE_ENV = production
            EMPTY=
            """
        XCTAssertEqual(try EnvironmentText.parse(text), [
            "API_URL": "https://example.com/a=b",
            "NODE_ENV": "production",
            "EMPTY": "",
        ])
    }

    func testStripsMatchingQuotesAroundValue() throws {
        XCTAssertEqual(try EnvironmentText.parse("A=\"hello world\"\nB='x'\nC=\"unclosed"), [
            "A": "hello world", "B": "x", "C": "\"unclosed",
        ])
    }

    func testRejectsLineWithoutEqualsSign() {
        XCTAssertThrowsError(try EnvironmentText.parse("A=1\nNOT_A_PAIR")) { error in
            XCTAssertEqual(error as? EnvironmentText.ParseError, .missingEqualsSign(line: 2))
        }
    }

    func testRejectsInvalidName() {
        XCTAssertThrowsError(try EnvironmentText.parse("1ABC=x")) { error in
            XCTAssertEqual(error as? EnvironmentText.ParseError, .invalidName("1ABC", line: 1))
        }
        XCTAssertThrowsError(try EnvironmentText.parse("MY-VAR=x"))
    }

    func testRejectsDuplicateName() {
        XCTAssertThrowsError(try EnvironmentText.parse("A=1\n\nA=2")) { error in
            XCTAssertEqual(error as? EnvironmentText.ParseError, .duplicateName("A", line: 3))
        }
    }

    func testErrorMessageMentionsLineNumber() {
        XCTAssertTrue(EnvironmentText.ParseError.missingEqualsSign(line: 4).localizedDescription.contains("第 4 行"))
    }

    func testFormatSortsByNameAndRoundTrips() throws {
        let environment = ["B": "2", "A": "has space", "C": ""]
        let text = EnvironmentText.format(environment)
        XCTAssertEqual(text, "A=has space\nB=2\nC=")
        XCTAssertEqual(try EnvironmentText.parse(text), environment)
    }

    func testFormatQuotesOnlyValuesThatWouldChangeWhenParsed() throws {
        let environment = [
            "DOUBLE": #""a""#, "EMPTY": "", "JSON": #"{"a": "b"}"#, "ONE": "'", "PADDED": " x ",
            "PAIR": "\"\"", "PLAIN": "two words", "SINGLE": "'a'", "SPACE": " ", "TAB": "\tx\t",
        ]
        let text = EnvironmentText.format(environment)
        XCTAssertEqual(try EnvironmentText.parse(text), environment)
        XCTAssertEqual(text, #"""
            DOUBLE=""a""
            EMPTY=
            JSON={"a": "b"}
            ONE='
            PADDED=" x "
            PAIR=""""
            PLAIN=two words
            SINGLE="'a'"
            SPACE=" "
            TAB="\#("\tx\t")"
            """#)
    }

    func testFormatDoesNotQuoteWhenParserWouldRetainTheAddedQuotes() {
        let value = " x\u{0600}"
        XCTAssertEqual(EnvironmentText.format(["VALUE": value]), "VALUE=\(value)")
    }
}
