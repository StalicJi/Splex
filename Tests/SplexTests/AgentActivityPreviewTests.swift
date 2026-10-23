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
