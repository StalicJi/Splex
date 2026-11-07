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

    func testDuplicateHostsAreListedOnce() {
        XCTAssertEqual(SSHConfigHosts.hosts(fromConfigText: "Host a\nHost a b\n"), ["a", "b"])
    }
}
