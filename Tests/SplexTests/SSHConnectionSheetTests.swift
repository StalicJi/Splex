import AppKit
import XCTest
@testable import Splex

/// 連線 sheet 的實際操作：不合法的輸入留在 sheet 內顯示原因；hosts 一律注入，不讀真的 ~/.ssh/config。
@MainActor
final class SSHConnectionSheetTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        if let window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        window = nil
        try await super.tearDown()
    }

    func testInvalidInputShowsReasonAndStaysOpen() throws {
        let (manager, id, window) = try makeFixture()
        SSHConnectionSheet.present(workspaceID: id, editing: nil, manager: manager, window: window, hosts: [])
        let sheet = try XCTUnwrap(window.attachedSheet)

        try destinationField(in: sheet).stringValue = "host uptime"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertTrue(window.attachedSheet === sheet, "不合法時不關閉")
        XCTAssertTrue(labels(in: sheet).contains { !$0.isHidden && $0.stringValue == SSHCommandError.notInteractive.message })
        XCTAssertEqual(manager.sshConnections(in: id), [])
    }

    func testValidInputAddsAndCloses() throws {
        let (manager, id, window) = try makeFixture()
        SSHConnectionSheet.present(workspaceID: id, editing: nil, manager: manager, window: window, hosts: [])
        let sheet = try XCTUnwrap(window.attachedSheet)

        try destinationField(in: sheet).stringValue = "u@host -p 2222"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet)
        let connections = manager.sshConnections(in: id)
        XCTAssertEqual(connections.count, 1)
        XCTAssertEqual(connections.first?.name, "u@host")
    }

    func testDuplicateShowsReason() throws {
        let (manager, id, window) = try makeFixture()
        let command = try XCTUnwrap(try? SSHCommand.parse("u@host").get())
        try manager.addSSHConnection(name: "", command: command, to: id)
        SSHConnectionSheet.present(workspaceID: id, editing: nil, manager: manager, window: window, hosts: [])
        let sheet = try XCTUnwrap(window.attachedSheet)

        try destinationField(in: sheet).stringValue = "ssh u@host"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertTrue(labels(in: sheet).contains { !$0.isHidden && $0.stringValue == SSHConnectionError.duplicate.message })
        XCTAssertEqual(manager.sshConnections(in: id).count, 1)
    }

    func testEditingPrefillsAndUpdates() throws {
        let (manager, id, window) = try makeFixture()
        let command = try XCTUnwrap(try? SSHCommand.parse("u@host -p 2222").get())
        let connectionID = try manager.addSSHConnection(name: "prod", command: command, to: id)
        SSHConnectionSheet.present(workspaceID: id, editing: connectionID, manager: manager, window: window, hosts: [])
        let sheet = try XCTUnwrap(window.attachedSheet)

        XCTAssertEqual(try destinationField(in: sheet).stringValue, "u@host -p 2222")
        XCTAssertEqual(try nameField(in: sheet).stringValue, "prod")

        try destinationField(in: sheet).stringValue = "u@other"
        try nameField(in: sheet).stringValue = "staging"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertNil(window.attachedSheet)
        let updated = try XCTUnwrap(manager.sshConnections(in: id).first)
        XCTAssertEqual(updated.id, connectionID)
        XCTAssertEqual(updated.name, "staging")
        XCTAssertEqual(updated.command.arguments, ["u@other"])
    }

    func testComboBoxOffersConfigHosts() throws {
        let (manager, id, window) = try makeFixture()
        SSHConnectionSheet.present(workspaceID: id, editing: nil, manager: manager, window: window, hosts: ["alpha", "beta"])
        let sheet = try XCTUnwrap(window.attachedSheet)

        let combo = try destinationField(in: sheet)
        XCTAssertEqual(combo.objectValues as? [String], ["alpha", "beta"])
    }

    func testSavingAfterWorkspaceDeletedShowsErrorInsteadOfCrashing() throws {
        let (manager, id, window) = try makeFixture()
        SSHConnectionSheet.present(workspaceID: id, editing: nil, manager: manager, window: window, hosts: [])
        let sheet = try XCTUnwrap(window.attachedSheet)

        manager.deleteWorkspace(id)
        try destinationField(in: sheet).stringValue = "u@host"
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertTrue(labels(in: sheet).contains { !$0.isHidden && $0.stringValue == SSHConnectionError.workspaceNotFound.message })
    }

    func testSavingAfterConnectionDeletedShowsErrorAndStaysOpen() throws {
        let (manager, id, window) = try makeFixture()
        let command = try XCTUnwrap(try? SSHCommand.parse("u@host").get())
        let connectionID = try manager.addSSHConnection(name: "prod", command: command, to: id)
        SSHConnectionSheet.present(workspaceID: id, editing: connectionID, manager: manager, window: window, hosts: [])
        let sheet = try XCTUnwrap(window.attachedSheet)

        manager.removeSSHConnection(connectionID, in: id)
        try button("儲存", in: sheet).performClick(nil)

        XCTAssertTrue(window.attachedSheet === sheet, "不能當成成功關掉")
        XCTAssertTrue(labels(in: sheet).contains { !$0.isHidden && $0.stringValue == SSHConnectionError.connectionNotFound.message })
        XCTAssertEqual(manager.sshConnections(in: id), [])
    }

    // MARK: - 輔助

    private func makeFixture() throws -> (WorkspaceManager, WorkspaceID, NSWindow) {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.orderFront(nil)
        self.window = window
        return (manager, id, window)
    }

    private func destinationField(in sheet: NSWindow) throws -> NSComboBox {
        try XCTUnwrap(descendants(of: NSComboBox.self, in: sheet.contentView).first)
    }

    private func nameField(in sheet: NSWindow) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: sheet.contentView).first {
            $0.isEditable && !($0 is NSComboBox)
        })
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView).first { $0.title == title })
    }

    private func labels(in sheet: NSWindow) -> [NSTextField] {
        descendants(of: NSTextField.self, in: sheet.contentView).filter { !$0.isEditable }
    }
}
