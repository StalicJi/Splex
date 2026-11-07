import XCTest
@testable import Splex

final class SSHCommandTests: XCTestCase {
    func testDetectRecognizesInteractiveForms() {
        for args in [["ssh","host"], ["/usr/bin/ssh","u@host"], ["ssh","-p","2222","host"], ["ssh","-p2222","host"],
                     ["ssh","host","-p","2222"], ["ssh","-tt","host"], ["ssh","-A","-i","/k","-J","b","-o","Port=22","-L","80:x:80","host"],
                     ["ssh","-lNancy","host"], ["ssh","--","host"], ["ssh","-o","SessionType=default","host"], ["ssh","-o","ForkAfterAuthentication=no","host"]] {
            XCTAssertEqual(SSHCommand.detect(arguments: args)?.arguments, Array(args.dropFirst()), "\(args)")
        }
    }

    func testDetectRejectsNonInteractiveForms() {
        for args in [["ssh"], ["ssh","host","uptime"], ["ssh","host","--","uptime"], ["ssh","-t","host","tmux","attach"],
                     ["ssh","-N","host"], ["ssh","-f","host"], ["ssh","-n","host"], ["ssh","-W","a:1","host"], ["ssh","-O","check","host"],
                     ["ssh","-G","host"], ["ssh","-V"], ["ssh","-Q","cipher"], ["ssh","-s","host","sftp"], ["ssh","-Z","host"],
                     ["ssh","-fNL","8080:x:80","host"], ["ssh","-@","host"],
                     ["ssh","-o","SessionType=none","host"], ["ssh","-osessiontype=subsystem","host"], ["ssh","-oForkAfterAuthentication=yes","host"],
                     ["ssh","-o","RemoteCommand=ls","host"], ["ssh","-o","RemoteCommand ls","host"], ["ssh","-o","StdinNull=yes","host"],
                     ["autossh","host"], ["sshd"], ["scp","a","b:c"], ["rsync","a","b:c"]] {
            XCTAssertNil(SSHCommand.detect(arguments: args), "\(args)")
        }
    }

    func testDestination() {
        XCTAssertEqual(SSHCommand(arguments: ["-l","bob","host"]).destination, "bob@host")
        XCTAssertEqual(SSHCommand(arguments: ["-lbob","-p","22","host"]).destination, "bob@host")
        XCTAssertEqual(SSHCommand(arguments: ["u@host","-p","22"]).destination, "u@host")
    }

    func testLaunchInputQuotesOnlyWhenNeeded() {
        XCTAssertEqual(SSHCommand(arguments: ["u@host","-p","2222"]).launchInput, "ssh u@host -p 2222\n")
        XCTAssertEqual(SSHCommand(arguments: ["-o","ProxyCommand=a b","host"]).launchInput, "ssh -o 'ProxyCommand=a b' host\n")
        XCTAssertEqual(SSHCommand(arguments: ["it's"]).launchInput, "ssh 'it'\\''s'\n")
    }

    /// `env -i PATH=<假目錄>:/usr/bin:/bin /bin/sh -c "$launchInput"`，假的 ssh 把參數逐行寫進檔案。
    func testLaunchInputPassesArgumentsVerbatimToSsh() throws {
        let args = ["-o", "ProxyCommand=a b", "-o", "X=it's", "host"]
        XCTAssertEqual(try runWithFakeSsh(SSHCommand(arguments: args).launchInput), args)
    }

    func testParse() {
        XCTAssertEqual(try SSHCommand.parse("u@host -p 2222").get().arguments, ["u@host","-p","2222"])
        XCTAssertEqual(try SSHCommand.parse("ssh u@host").get().arguments, ["u@host"])
        XCTAssertEqual(try SSHCommand.parse(#"-o "ProxyCommand=a b" host"#).get().arguments, ["-o","ProxyCommand=a b","host"])
        XCTAssertEqual(try SSHCommand.parse("-i ~/.ssh/k host", homeDirectory: "/Users/me").get().arguments, ["-i","/Users/me/.ssh/k","host"])
        XCTAssertEqual(SSHCommand.parse("  "), .failure(.empty))
        XCTAssertEqual(SSHCommand.parse(#"a "b"#), .failure(.unbalancedQuotes))
        XCTAssertEqual(SSHCommand.parse("host uptime"), .failure(.notInteractive))
        XCTAssertEqual(SSHCommand.parse(#"-o "ProxyCommand=sshpass -p x nc %h %p" host"#), .failure(.secretTool))
    }

    /// 引號包住的空字串不是連線目標：當成沒輸入，偵測也不認。
    func testEmptyQuotedDestinationIsRejected() {
        for text in [#""""#, "''", #"ssh """#, "-p 22 ''"] {
            XCTAssertEqual(SSHCommand.parse(text), .failure(.empty), text)
        }
        XCTAssertNil(SSHCommand.detect(arguments: ["ssh", ""]))
        XCTAssertNil(SSHCommand.detect(arguments: ["ssh", "-p", "22", ""]))
    }

    func testContainsSecretTool() {
        XCTAssertTrue(SSHCommand(arguments: ["-o", "ProxyCommand=sshpass -p x nc %h %p", "host"]).containsSecretTool)
        XCTAssertFalse(SSHCommand(arguments: ["host"]).containsSecretTool)
    }

    func testDisplayTextKeepsRawArguments() {
        XCTAssertEqual(SSHCommand(arguments: ["-p", "2222", "u@host"]).displayText, "ssh -p 2222 u@host")
    }

    // MARK: - 輔助

    private func runWithFakeSsh(_ launchInput: String) throws -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SSHCommandTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let outputFile = directory.appendingPathComponent("arguments.txt")
        let fakeSsh = directory.appendingPathComponent("ssh")
        let script = "#!/bin/sh\nfor argument in \"$@\"; do printf '%s\\n' \"$argument\"; done > '\(outputFile.path)'\n"
        try script.write(to: fakeSsh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSsh.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["-i", "PATH=\(directory.path):/usr/bin:/bin", "/bin/sh", "-c", launchInput]
        try process.run()
        process.waitUntilExit()

        let output = try String(contentsOf: outputFile, encoding: .utf8)
        return output.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }
}
