import Testing
@testable import Splex

@Suite("AgentActivity.preview")
struct AgentActivityPreviewTests {
    @Test("粗體標記被移除、保留文字")
    func removesBoldMarkers() {
        #expect(AgentActivity.preview("**安裝結果:** 完成") == "安裝結果: 完成")
    }

    @Test("行內程式碼的反引號被移除")
    func removesInlineCodeBackticks() {
        #expect(AgentActivity.preview("已合併 `5ea7949` 到 `main`") == "已合併 5ea7949 到 main")
    }

    @Test("程式碼區塊的圍欄與語言標籤被移除、保留程式碼")
    func removesFencesAndLanguageTag() {
        let text = "範例：\n```swift\nlet a = 1\nlet b = 2\n```\n結束"
        #expect(AgentActivity.preview(text) == "範例： let a = 1 let b = 2 結束")
    }

    @Test("結尾圍欄後面緊接的文字保留")
    func keepsTextGluedToClosingFence() {
        #expect(AgentActivity.preview("```swift\nlet a = 1\n```。") == "let a = 1 。")
        #expect(AgentActivity.preview("```\nlet a = 1\n```Done") == "let a = 1 Done")
        #expect(AgentActivity.preview("```sh\nexit\n```3") == "exit 3")
        #expect(AgentActivity.preview("```sh\nexit\n```ok.") == "exit ok.")
        #expect(AgentActivity.preview("跑 ```make```。") == "跑 make。")
    }

    @Test("開頭圍欄的語言標籤移除，結尾圍欄只移除反引號")
    func removesLanguageTagOnlyAfterOpeningFence() {
        #expect(AgentActivity.preview("```objective-c\n[a b];\n```") == "[a b];")
        #expect(AgentActivity.preview("說明：\n   ```swift\nlet a = 1\n```") == "說明： let a = 1", "縮排 3 格以內仍是行首")
        #expect(AgentActivity.preview("```swift let a = 1```") == "let a = 1")
    }

    @Test("程式碼區塊開頭那行的資訊字串（語言標籤後的屬性）整行移除")
    func removesInfoStringOfFencedBlock() {
        #expect(AgentActivity.preview("```swift title=x\ncode\n```") == "code")
    }

    @Test("行中的三個反引號是行內程式碼：只移除反引號，每個字都保留")
    func keepsWordsAfterMidLineTripleBackticks() {
        #expect(AgentActivity.preview("請執行 ```npm install```") == "請執行 npm install")
        #expect(AgentActivity.preview("請執行 ```npm install") == "請執行 npm install")
        #expect(AgentActivity.preview("說明：```swift\nlet a = 1") == "說明：swift let a = 1")
    }

    @Test("行中的三個反引號不影響後面程式碼區塊的開頭與結尾判斷")
    func midLineTripleBackticksDoNotShiftFencePairing() {
        let text = "用 ```ls``` 看，或 ```npm test\n```sh\nls -la\n```。\n完成"
        #expect(AgentActivity.preview(text) == "用 ls 看，或 npm test ls -la 。 完成")
    }

    @Test("單一 * 與 _ 保留")
    func keepsSingleAsteriskAndUnderscore() {
        #expect(AgentActivity.preview("a * b 與 snake_case_name") == "a * b 與 snake_case_name")
    }

    @Test("標記先移除再截斷：可見字元剛好 200 個加上省略號")
    func truncatesVisibleTextAfterStripping() throws {
        let visible = String(repeating: "字", count: 210)
        let preview = try #require(AgentActivity.preview("**\(visible)**"))
        #expect(preview == String(repeating: "字", count: 200) + "…")
        #expect(!preview.contains("*"))
    }

    @Test("只有標記時回傳 nil")
    func onlyMarkersReturnsNil() {
        #expect(AgentActivity.preview("``````") == nil)
        #expect(AgentActivity.preview("**  **") == nil)
    }

    @Test("原有行為：空白合併、控制字元移除")
    func keepsExistingBehavior() {
        #expect(AgentActivity.preview("  a \n\n b\t c \u{07}d ") == "a b c d")
        #expect(AgentActivity.preview("   ") == nil)
    }
}
