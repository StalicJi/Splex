import AppKit
import XCTest
@testable import Splex

/// 狀態欄位：狀態的合併順序、Workspace 狀態的來源，以及任何終端機主題下的文字對比。
@MainActor
final class SessionStatusTests: XCTestCase {
    private var engine = FakeTerminalEngine()

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/b"].contains($0) },
            isAppActive: { true }, locateConversation: { _ in nil })
    }

    // MARK: - 狀態規則

    func testSummaryPicksWhatNeedsTheUserMost() {
        XCTAssertEqual(SessionStatus.summary(of: [.running, .waiting, .exited]), .waiting)
        XCTAssertEqual(SessionStatus.summary(of: [.running, .failed, .exited]), .failed)
        XCTAssertEqual(SessionStatus.summary(of: [.exited, .failed]), .failed)
        XCTAssertEqual(SessionStatus.summary(of: [.failed, .waiting]), .waiting)
        XCTAssertEqual(SessionStatus.summary(of: [.running]), .running)
        XCTAssertNil(SessionStatus.summary(of: []), "沒有終端機時沒有狀態")
    }

    func testSummaryShowsExitedOnlyWhenNothingIsRunning() {
        XCTAssertEqual(
            SessionStatus.summary(of: [.running, .exited]), .running,
            "結束一個 Shell 不需要處理，還有終端機在跑時不蓋過 RUN")
        XCTAssertEqual(SessionStatus.summary(of: [.exited, .running, .exited]), .running, "與順序無關")
        XCTAssertEqual(SessionStatus.summary(of: [.exited, .exited]), .exited, "全部結束才是 EXIT")
        XCTAssertEqual(SessionStatus.summary(of: [.exited]), .exited)
    }

    func testSummaryRanksIdleBetweenRunningAndExited() {
        XCTAssertEqual(SessionStatus.summary(of: [.idle, .running]), .running, "有終端機在跑就是 RUN")
        XCTAssertEqual(SessionStatus.summary(of: [.exited, .idle]), .idle, "還開著的終端機不被結束的蓋過")
        XCTAssertEqual(SessionStatus.summary(of: [.idle, .waiting]), .waiting)
        XCTAssertEqual(SessionStatus.summary(of: [.idle]), .idle)
    }

    /// Shell 停在提示字元、或 AI CLI 主對話閒置是 IDLE；前景有指令在跑才是 RUN。
    func testLiveSessionIsIdleUntilSomethingRuns() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)

        session.isAtShellPrompt = true
        XCTAssertEqual(manager.status(of: sessionID, in: a), .idle)
        XCTAssertEqual(manager.status(ofWorkspace: a), .idle)

        session.isAtShellPrompt = false
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running, "前景執行指令")

        manager.setAgentIdle(true, for: sessionID)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .idle, "claude 主對話閒置")
        manager.setAgentIdle(false, for: sessionID)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running, "claude 開始忙")

        manager.terminateSessions(in: a)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .exited)
    }

    /// 前景指令開始、結束沒有事件，定期重算時狀態有變才通知畫面重繪。
    func testRefreshStatusesNotifiesOnlyWhenSomethingChanged() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        manager.refreshStatuses()
        var changes: [WorkspaceChange] = []
        manager.onChange = { changes.append($0) }

        manager.refreshStatuses()
        XCTAssertTrue(changes.isEmpty, "狀態沒變不重繪")

        session.isAtShellPrompt = true
        manager.refreshStatuses()
        XCTAssertEqual(changes, [.attention])
    }

    func testWorkspaceStatusFollowsAttentionAndProcessLifecycle() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        XCTAssertEqual(manager.status(ofWorkspace: a), .running)

        session.simulateAttention(.notification(title: "Claude Code", body: "等待你的回覆"))
        XCTAssertEqual(manager.status(ofWorkspace: a), .waiting, "背景終端機送出通知")

        manager.terminateSessions(in: a)
        XCTAssertEqual(manager.status(ofWorkspace: a), .exited, "結束後提示也一併清除")
    }

    /// 狀態欄位只看得到 WAIT，每個終端機的狀態要另外列得出來，Sidebar 才能算出還有幾個在跑。
    func testSessionStatusesListEveryTerminalInTheWorkspace() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let first = try XCTUnwrap(engine.createdSessions.last)
        manager.newTab(in: a)
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)

        first.simulateAttention(.notification(title: "Claude Code", body: "等待你的回覆"))

        XCTAssertEqual(manager.sessionStatuses(ofWorkspace: a).sorted(), [.running, .waiting])
        XCTAssertEqual(manager.status(ofWorkspace: a), .waiting, "狀態欄位仍然是合併後最優先的一個")
        XCTAssertEqual(
            StatusTally(manager.sessionStatuses(ofWorkspace: a)).displayedItems,
            [.init(status: .waiting, count: 1), .init(status: .running, count: 1)])
        XCTAssertEqual(manager.sessionStatuses(ofWorkspace: WorkspaceID()), [], "不存在的 Workspace 沒有終端機")
    }

    func testFailedLaunchIsReportedAsFailed() throws {
        let manager = makeManager()
        engine.failNextSession = true
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        XCTAssertEqual(manager.status(ofWorkspace: id), .failed)
    }

    // MARK: - 對比

    /// 低對比的主題（Solarized 的黃、綠在淺色背景上不到 3:1）也要讓狀態符號達到 4.5:1。
    func testStatusTextKeepsContrastWithLowContrastThemes() throws {
        let solarized = ANSIPalette(
            red: color(0xDC322F), green: color(0x859900), yellow: color(0xB58900), brightBlack: color(0x93A1A1))
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            var background = NSColor.black
            appearance.performAsCurrentDrawingAppearance { background = NSColor.windowBackgroundColor.resolvedSRGB }
            for status in SessionStatus.allCases {
                let symbol = StatusColors.color(for: status, palette: solarized, appearance: appearance)
                XCTAssertGreaterThanOrEqual(
                    symbol.contrastRatio(with: background), StatusColors.minimumTextContrast,
                    "\(status) 在 \(appearanceName.rawValue)")
            }
        }
    }

    func testDarkStatusTextAndSymbolsContrastWithAllChromeBackgrounds() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let ghostty = ANSIPalette(red: color(0xCC6666), green: color(0xB5BD68),
                                  yellow: color(0xF0C674), brightBlack: color(0x666666))
        let muted = ANSIPalette(red: color(0xA44242), green: color(0x183426),
                                yellow: color(0x594719), brightBlack: color(0x4A4A4A))
        for (theme, palette) in [("Ghostty", ghostty), ("偏暗", muted)] {
            for status in SessionStatus.allCases {
                let text = StatusColors.color(for: status, palette: palette, appearance: appearance)
                let symbol = StatusColors.symbolColor(for: status, palette: palette, appearance: appearance)
                for background in [0x0A0A0A, 0x141414, 0x2B2B2B] {
                    let label = "\(theme) \(status) / \(String(background, radix: 16))"
                    XCTAssertGreaterThanOrEqual(text.contrastRatio(with: color(background)), 4.5, "文字 \(label)")
                    XCTAssertGreaterThanOrEqual(symbol.contrastRatio(with: color(background)), 4.5, "符號 \(label)")
                }
            }
        }
    }

    func testWellContrastedThemeColorIsKeptAsIs() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let red = color(0xF38BA8)
        let palette = ANSIPalette(red: red, green: color(0xA6E3A1), yellow: color(0xF9E2AF), brightBlack: color(0x9399B2))
        let resolved = StatusColors.color(for: .failed, palette: palette, appearance: appearance)
        XCTAssertEqual(resolved.contrastRatio(with: red), 1, accuracy: 0.01, "對比足夠時沿用主題原色")
    }

    /// RUN 不跟終端機主題的綠：深色外觀用亮綠 #4CD964，淺色外觀用深綠 #18773A，所有顯示 RUN 的地方同一個顏色。
    func testRunningUsesFixedGreenRegardlessOfTheme() throws {
        let olive = ANSIPalette(
            red: color(0xCC6666), green: color(0xB5BD68), yellow: color(0xF0C674), brightBlack: color(0x666666))
        let expected: [(NSAppearance.Name, Int)] = [(.darkAqua, 0x4CD964), (.aqua, 0x18773A)]
        for (appearanceName, hex) in expected {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            for palette in [olive, nil] {
                let resolved = StatusColors.color(for: .running, palette: palette, appearance: appearance)
                XCTAssertEqual(resolved.contrastRatio(with: color(hex)), 1, accuracy: 0.01,
                               "\(appearanceName.rawValue)，色盤 \(palette == nil ? "無" : "橄欖綠")")
            }
        }
    }

    private func color(_ hex: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
