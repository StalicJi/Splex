import XCTest
@testable import Splex

final class SSHConfigHostsTests: XCTestCase {
    func testParsesCommonConfigForms() {
        let text = "# c\nHost a b\n  host\tc\nHost=d\nHost *\nHost e*\nHost !f\nHost g?\n  HostName x\n"
        XCTAssertEqual(SSHConfigHosts.hosts(fromConfigText: text), ["a", "b", "c", "d"])
    }

    func testMissingFileReturnsEmpty() {
        XCTAssertEqual(SSHConfigHosts.load(path: "/no/such/file"), [])
    }

    func testLoadReadsHostsFromFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-config-\(UUID().uuidString)")
        try "Host alpha\n  HostName a.example\nHost beta\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(SSHConfigHosts.load(path: url.path), ["alpha", "beta"])
    }

    /// 行尾註解從第一個 `#` 起截掉，`#`、註解文字不能列進下拉清單。
    func testTrailingCommentIsIgnored() {
        XCTAssertEqual(SSHConfigHosts.hosts(fromConfigText: "Host foo # 公司\nHost bar baz#備註\nHost # 只有註解\n"), ["foo", "bar", "baz"])
    }

    func testDuplicateHostsAreListedOnce() {
        XCTAssertEqual(SSHConfigHosts.hosts(fromConfigText: "Host a\nHost a b\n"), ["a", "b"])
    }
}
