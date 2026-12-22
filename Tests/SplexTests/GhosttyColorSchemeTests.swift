import AppKit
import XCTest
@testable import Splex

/// 終端機配色跟著 Splex 的淺色／深色外觀切換：透過 libghostty 實際載入設定檔。
///
/// 以暫時的設定檔取代使用者的 Ghostty 設定（`GhosttyConfigSource.files`）。
@MainActor
final class GhosttyColorSchemeTests: XCTestCase {
    private static let lightBackground = NSColor(srgbRed: 0xFA / 255, green: 0xF0 / 255, blue: 0xE6 / 255, alpha: 1)
    private static let darkBackground = NSColor(srgbRed: 0x10 / 255, green: 0x20 / 255, blue: 0x30 / 255, alpha: 1)

    private var engine: GhosttyTerminalEngine?
    private var sessions: [GhosttyTerminalSession] = []
    private var windows: [NSWindow] = []
    private var configHome: URL?
    private var originalAppearance: NSAppearance?

    override func setUp() async throws {
        try await super.setUp()
        originalAppearance = NSApp.appearance
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexColorScheme-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        configHome = home
    }

    override func tearDown() async throws {
        sessions.forEach { $0.close() }
        sessions = []
        windows.forEach { $0.close() }
        windows = []
        engine?.shutdown()
        engine = nil
        NSApp.appearance = originalAppearance
        if let configHome {
            try? FileManager.default.removeItem(at: configHome)
        }
        try await super.tearDown()
    }

    func testConditionalThemeFollowsSplexAppearance() throws {
        let themes = try XCTUnwrap(configHome).appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        let lightTheme = themes.appendingPathComponent("splex-test-light")
        let darkTheme = themes.appendingPathComponent("splex-test-dark")
        try "background = #FAF0E6\nforeground = #202020\n".write(to: lightTheme, atomically: true, encoding: .utf8)
        try "background = #102030\nforeground = #E0E0E0\n".write(to: darkTheme, atomically: true, encoding: .utf8)
        try writeConfig("theme = light:\(lightTheme.path),dark:\(darkTheme.path)\n")

        NSApp.appearance = NSAppearance(named: .aqua)
        let engine = try startEngine()
        XCTAssertEqual(engine.terminalTheme.background, Self.lightBackground, "淺色外觀用 light 主題")
        try assertSurfaceBackground("rgb:fafa/f0f0/e6e6", description: "終端機背景是 light 主題")

        var reported: [TerminalTheme] = []
        engine.onTerminalThemeChange = { reported.append($0) }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        waitUntil("切到深色後換成 dark 主題") { engine.terminalTheme.background == Self.darkBackground }
        XCTAssertEqual(reported.last?.background, Self.darkBackground, "外框收到主題變更")
        try assertSurfaceBackground("rgb:1010/2020/3030", description: "終端機背景換成 dark 主題")

        NSApp.appearance = NSAppearance(named: .aqua)
        waitUntil("切回淺色後換回 light 主題") { engine.terminalTheme.background == Self.lightBackground }
        try assertSurfaceBackground("rgb:fafa/f0f0/e6e6", description: "終端機背景換回 light 主題")
    }

    func testWithoutUserBackgroundTerminalUsesLightGrayAndDarkWindowBackground() throws {
        try writeConfig("")

        NSApp.appearance = NSAppearance(named: .aqua)
        let engine = try startEngine()
        let lightGray = NSColor(srgbRed: 0xEC / 255, green: 0xEE / 255, blue: 0xF1 / 255, alpha: 1)
        XCTAssertEqual(engine.terminalTheme.background, lightGray)
        try assertSurfaceBackground("rgb:ecec/eeee/f1f1", description: "淺色用淡灰背景")

        NSApp.appearance = NSAppearance(named: .darkAqua)
        waitUntil("切到深色後跟著深色視窗背景") {
            engine.terminalTheme.background == Self.windowBackground(.darkAqua)
        }

        NSApp.appearance = NSAppearance(named: .aqua)
        waitUntil("切回淺色後跟著淡灰背景") { engine.terminalTheme.background == lightGray }
        try assertSurfaceBackground("rgb:ecec/eeee/f1f1", description: "既有終端機切回淺色後用淡灰背景")
    }

    func testUserBackgroundIsNotOverridden() throws {
        try writeConfig("background = #102030\n")

        NSApp.appearance = NSAppearance(named: .aqua)
        let engine = try startEngine()
        XCTAssertEqual(engine.terminalTheme.background, Self.darkBackground, "使用者指定的背景優先")
    }

    // MARK: - 輔助

    private func writeConfig(_ contents: String) throws {
        let file = try configFile()
        try contents.write(to: file, atomically: true, encoding: .utf8)
    }

    private func configFile() throws -> URL {
        try XCTUnwrap(configHome).appendingPathComponent("config")
    }

    /// 開一個終端機，surface 也要跟著淺色／深色切換。
    private func startEngine() throws -> GhosttyTerminalEngine {
        let engine = GhosttyTerminalEngine(configSource: .files([try configFile().path]))
        self.engine = engine
        let session = try engine.makeGhosttySession(
            configuration: TerminalSessionConfiguration(command: "/bin/zsh -f"))
        sessions.append(session)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = session.view
        window.makeFirstResponder(session.focusView)
        windows.append(window)
        return engine
    }

    /// 與 `GhosttyRuntime` 相同：轉成 Ghostty 的 #RRGGBB 後再讀回來，比較時才不會有小數誤差。
    private static func windowBackground(_ name: NSAppearance.Name) -> NSColor? {
        var color: NSColor?
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            color = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)
        }
        guard let color else { return nil }
        func rounded(_ value: CGFloat) -> CGFloat { (value * 255).rounded() / 255 }
        return NSColor(
            srgbRed: rounded(color.redComponent), green: rounded(color.greenComponent),
            blue: rounded(color.blueComponent), alpha: 1)
    }

    /// 用 OSC 11 向終端機查詢背景色，確認 surface 本身也換了主題，而不只是 app 層級的設定。
    private func assertSurfaceBackground(_ expected: String, description: String) throws {
        let session = try XCTUnwrap(sessions.first)
        let marker = UUID().uuidString.prefix(8)
        run(#"printf '\e]11;?\a'; read -rs -t 2 -d $'\a' reply; printf '\nBG\#(marker)=%s\n' "${reply#*;}""#, in: session)
        waitForLine(in: session, description: description) { $0 == "BG\(marker)=\(expected)" }
        run("clear", in: session)
    }
}
