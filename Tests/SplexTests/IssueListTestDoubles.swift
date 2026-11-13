import XCTest
@testable import Splex

/// 主視窗測試用的「我的單」依賴：獨立的 UserDefaults（測試結束時清掉）、假 token、假傳輸層、
/// 沒有任何 origin 的假範圍探測器。主視窗會把作用中終端機的位置交給清單（spec 5.5），
/// 打開清單就會判斷範圍並讀取來源；不注入的話會用正式版的 GitHub board 與 `IssueLocationProbe`，
/// 執行 gh、git、ssh 並讀到 Debug 版的設定。`IssueListTestIsolationTests` 檢查有沒有漏掉的建構點。
@MainActor
struct IssueListTestDoubles {
    let gitLab: GitLabBoard
    let gitHub: GitLabBoard
    let scopeResolver: IssueScopeResolver
    /// 兩個 board 共用的隔離 UserDefaults；清單自己的偏好（已關閉收合）也可以注入這一組。
    let defaults: UserDefaults
}

extension XCTestCase {
    /// 兩個來源預設都關（工具列沒有「我的單」按鈕）；`isGitHubEnabled` 為 true 時按鈕會出現。
    @MainActor
    func makeIssueListDoubles(isGitHubEnabled: Bool = false) -> IssueListTestDoubles {
        let suiteName = "SplexTests-\(UUID())"
        let defaults: UserDefaults! = UserDefaults(suiteName: suiteName)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let gitLab = GitLabBoard(environment: .gitLab(
            preferences: GitLabPreferences(defaults: defaults),
            tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()),
            makeTransport: { GitLabFakeTransport() },
            seenStore: GitLabSeenStore(defaults: defaults),
            now: { Date() }))
        let gitHub = GitLabBoard(environment: .fakeGitHub(
            isEnabled: { isGitHubEnabled }, transport: GitLabFakeTransport(), defaults: defaults))
        return IssueListTestDoubles(
            gitLab: gitLab, gitHub: gitHub, scopeResolver: IssueScopeResolver(probe: ScopeFakeProbe()),
            defaults: defaults)
    }
}

/// 設定視窗的 GitHub 組用的依賴：獨立的 UserDefaults 與假 gh token reader，
/// 不讀 Debug 版的 `SplexGitHubEnabled`、不執行 gh。
@MainActor
struct GitHubSettingsDoubles {
    let preferences: GitHubPreferences
    let tokenReader: GitHubFakeTokenReader
}

extension XCTestCase {
    @MainActor
    func makeGitHubSettingsDoubles() -> GitHubSettingsDoubles {
        let suiteName = "SplexTests-\(UUID())"
        let defaults: UserDefaults! = UserDefaults(suiteName: suiteName)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        return GitHubSettingsDoubles(preferences: GitHubPreferences(defaults: defaults), tokenReader: GitHubFakeTokenReader())
    }
}

/// 防線：測試裡每個建立主視窗或內容區的呼叫都要注入「我的單」的三個依賴（GitLab、GitHub board 與範圍判斷）。
/// 正式版的預設值會執行 gh、git、ssh，單元測試不能走到；直接掃測試原始碼，新增的測試漏掉時這裡會失敗。
final class IssueListTestIsolationTests: XCTestCase {
    private static let requiredArguments = ["gitLab:", "gitHub:", "scopeResolver:"]

    func testEveryWindowInTestsInjectsIssueListDoubles() throws {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: testsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var constructionCount = 0
        var missing: [String] = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for arguments in Self.constructorArguments(in: source) {
                constructionCount += 1
                if !Self.requiredArguments.allSatisfy(arguments.contains) {
                    missing.append("\(file.lastPathComponent)：\(arguments.prefix(80))")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(constructionCount, 30, "前提：掃得到測試裡的建構點")
        XCTAssertEqual(missing.sorted(), [], "沒有注入假的「我的單」依賴")
    }

    func testEverySettingsWindowInTestsInjectsGitHubDoubles() throws {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: testsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var missing: [String] = []
        for file in files where file.lastPathComponent != "IssueListTestDoubles.swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            let constructions = Self.arguments(of: "SettingsWindowController", in: source)
            for arguments in constructions where !arguments.contains("gitHubPreferences:") {
                missing.append("\(file.lastPathComponent)：\(arguments.prefix(80))")
            }
            // 經由主視窗打開設定視窗時，主視窗要收到隔離的 GitHub 設定。
            if source.contains(".showSettings(nil") {
                let windows = Self.arguments(of: "MainWindowController", in: source)
                if windows.contains(where: { !$0.contains("gitHubPreferences:") }) {
                    missing.append("\(file.lastPathComponent)：打開設定視窗的主視窗沒有注入 gitHubPreferences")
                }
            }
        }
        XCTAssertEqual(missing.sorted(), [], "設定視窗沒有注入隔離的 GitHub 設定")
    }

    func testScannerFindsNestedArguments() {
        // 範例用代號再換成類別名稱，這個檔案本身被掃描時才不會把範例算成建構點。
        let source = """
            let a = WINDOW(manager: m, makeGitRepository: { F(directory: $0) },
                gitLab: d.gitLab, gitHub: d.gitHub, scopeResolver: d.scopeResolver)
            let b = CONTENT(manager: m)
            let c = FakeWINDOW(manager: m)
            """
            .replacingOccurrences(of: "WINDOW", with: "MainWindowController")
            .replacingOccurrences(of: "CONTENT", with: "WorkspaceContentViewController")
        let found = Self.constructorArguments(in: source)

        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(found.first?.contains("scopeResolver:") == true, "括號內的閉包不會提早結束")
        XCTAssertEqual(found.last, "manager: m")
    }

    /// 每個主視窗或內容區建構呼叫的括號內文字（括號成對計算，閉包裡的呼叫不會提早結束）。
    private static func constructorArguments(in source: String) -> [String] {
        arguments(of: "(?:MainWindowController|WorkspaceContentViewController)", in: source)
    }

    private static func arguments(of typeNamePattern: String, in source: String) -> [String] {
        let pattern = #"\b"# + typeNamePattern + #"\("#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = source as NSString
        return regex.matches(in: source, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let start = match.range.location + match.range.length
            var depth = 1
            var index = start
            while index < text.length {
                switch text.character(at: index) {
                case 0x28: depth += 1
                case 0x29: depth -= 1
                default: break
                }
                if depth == 0 { return text.substring(with: NSRange(location: start, length: index - start)) }
                index += 1
            }
            return nil
        }
    }
}
