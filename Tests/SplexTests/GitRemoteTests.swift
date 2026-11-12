import XCTest
@testable import Splex

final class GitRemoteTests: XCTestCase {
    private func assertRemote(_ input: String, _ host: String, _ path: String, _ isSSH: Bool,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(GitRemote.parse(input), GitRemote(host: host, path: path, isSSH: isSSH), file: file, line: line)
    }

    func testHTTPS() {
        assertRemote("https://github.com/StalicJi/Splex.git", "github.com", "StalicJi/Splex", false)
    }

    func testHTTPSWithCredentialsAndNewline() throws {
        let remote = try XCTUnwrap(GitRemote.parse("https://User:pw@GitHub.com/StalicJi/Splex.git\n"))
        XCTAssertEqual(remote.host, "github.com")
        XCTAssertEqual(remote.path, "StalicJi/Splex")
        XCTAssertFalse(String(describing: remote).contains("pw"))
    }

    func testSCPStyle() {
        assertRemote("git@10.0.0.5:group/sub/proj.git", "10.0.0.5", "group/sub/proj", true)
    }

    func testSSHWithPort() {
        assertRemote("ssh://git@ssh.github.com:443/o/r.git", "ssh.github.com", "o/r", true)
    }

    func testSSHAlias() throws {
        let remote = try XCTUnwrap(GitRemote.parse("git@github.com-work:o/r"))
        XCTAssertEqual(remote.host, "github.com-work")
        XCTAssertTrue(remote.isSSH)
    }

    func testWWWAndTrailingSlash() {
        assertRemote("https://www.github.com/o/r.git/", "github.com", "o/r", false)
    }

    func testGitProtocol() {
        assertRemote("git://host/a/b.git", "host", "a/b", false)
    }

    func testIPv6() throws {
        let remote = try XCTUnwrap(GitRemote.parse("ssh://git@[::1]:2222/a/b"))
        XCTAssertEqual(remote.host, "::1")
    }

    func testSubgroupKeepsCase() {
        assertRemote("https://host/Group/Sub/Proj", "host", "Group/Sub/Proj", false)
    }

    func testUnparsable() {
        for input in ["file:///tmp/r", "/Users/x/repo", "../repo", "", "???", "https://host"] {
            XCTAssertNil(GitRemote.parse(input), input)
        }
    }
}
