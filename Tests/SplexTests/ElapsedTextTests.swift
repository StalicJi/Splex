import XCTest
@testable import Splex

final class ElapsedTextTests: XCTestCase {
    func testFormatsBoundaries() {
        XCTAssertEqual([-5, 0, 59, 59.9, 60, 3599, 3600, 3725].map { ElapsedText.format(seconds: $0) },
                       ["0 秒", "0 秒", "59 秒", "59 秒", "1 分 0 秒", "59 分 59 秒", "1 小時 0 分", "1 小時 2 分"])
    }
}
