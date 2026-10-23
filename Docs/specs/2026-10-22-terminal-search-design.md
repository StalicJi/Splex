# 終端機 scrollback 搜尋設計

日期：2026-10-22
狀態：已實作（實作計畫 `Docs/plans/2026-10-22-terminal-search.md`）；2026-10-22 Debug 版實機驗收完成（見 9.1）
修訂：2026-10-22 搜尋列改放在容器 View，不放進 surface view（surface 是 layer-hosting view，見第 5 節）
修訂：2026-10-23 搜尋列從窗格右上角搬到標題列 Tab 列的右端（Git 按鈕左邊），並加高、放大字與按鈕；第 2–5 節關於「窗格右上角、每個窗格各一條」的描述以第 10 節為準

## 1. 目的

Splex 目前沒有終端機搜尋（`Docs/KNOWN_ISSUES.md` 列為已知缺口）。要在 claude 很長的輸出、build log 裡找某個字，只能捲動畫面用眼睛找。按 ⌘F 時 libghostty 其實會送出 `START_SEARCH`，但 `GhosttyTerminalSession.handle(action:)` 沒有處理，畫面毫無反應。

libghostty 已經內建搜尋：比對、在畫面上反白、在背景執行緒持續更新結果都由它負責，App 只要送 binding action、接四個回呼 action，再提供搜尋列 UI。這份設計補上這一段。

**成功標準**

- 在終端機按 ⌘F，窗格右上角出現搜尋列，焦點在輸入框；打字後畫面上的結果反白，並顯示「第幾個／共幾個」。
- ↩、⌘G 往上找，⇧↩、⌘⇧G 往下找；按 Esc 或 ✕ 關閉後，焦點回到終端機。
- claude 持續輸出、標題一直變動時，在搜尋框打字不會被搶走焦點。
- 分割窗格時每個窗格各自搜尋，互不影響。
- 「Git 歷史」改用 ⌘⌥G，主選單沒有重複的快捷鍵。

## 2. 範圍

**包含**

- 每個窗格各自的搜尋列：輸入框、計數、↑ ↓ ✕ 三個按鈕。
- 「編輯 > 尋找」子選單：尋找…、尋找下一個、尋找上一個、使用所選範圍尋找。
- 搜尋字串和系統的尋找剪貼簿（`NSPasteboard.find`）同步。
- 「Git 歷史」快捷鍵從 ⌘⇧G 改成 ⌘⌥G，把 ⌘⇧G 讓給「尋找上一個」。
- 搜尋框取得焦點時不被 reload 搶走，點搜尋框會讓該窗格變成作用中窗格。

**不包含**

- regex、大小寫開關：libghostty 只支援純文字比對，英文字母不分大小寫（`std.ascii.indexOfIgnoreCase`），中文、日文完全比對。
- 拖動搜尋列到其他角落（upstream 有，YAGNI）。
- 跨 App 重啟保存搜尋狀態。
- Git 歷史、審閱畫面 diff 裡的搜尋。
- 在搜尋列裡顯示「結束搜尋」以外的選項（例如只搜尋選取範圍）。

## 3. 互動流程

```
終端機 ──⌘F／選單「尋找…」／自訂 keybind──▶ libghostty START_SEARCH
                                              │
                                              ▼
                                  搜尋列出現，焦點在輸入框，帶入尋找剪貼簿的字並全選
                                              │
                           打字 ──▶ search:<字> ──▶ libghostty 反白、回報 total／selected
                           ↩／⌘G／↑ ──▶ navigate_search:next（往上、較舊）
                           ⇧↩／⌘⇧G／↓ ──▶ navigate_search:previous（往下、較新）
                                              │
              ✕／搜尋框沒字時 Esc／終端機有焦點時 Esc ──▶ end_search ──▶ END_SEARCH ──▶ 搜尋列隱藏
```

所有開關與導覽都經過 libghostty 的 binding action，搜尋列只依 libghostty 的回呼顯示或隱藏。使用者在 `~/.config/ghostty/config` 自訂的 `start_search`、`search_selection` keybind 也走同一條路。

### 3.1 開啟搜尋

- ⌘F、選單「尋找…」：送出 `start_search`。
- ⌘E、選單「使用所選範圍尋找」：送出 `search_selection`，以**終端機**裡選取的文字當搜尋字（不是輸入框裡選取的文字）。
- 收到 `START_SEARCH`：
  - 帶了字（⌘E）→ 用這個字，寫回尋找剪貼簿。
  - 沒帶字 → 讀尋找剪貼簿，有內容就帶入。
  - 搜尋列顯示，焦點移到輸入框並全選。
  - 已經在搜尋時再收到 → 不重建狀態；帶了字就換掉搜尋字；一律把焦點移回輸入框並全選。

### 3.2 輸入與計數

- 輸入框內容改變時，先把換行（`\n`、`\r`）改成空白，再依字數（Swift `String.count`，一個中文字或 emoji 算一個字）決定何時送出：
  - 空字串或 3 個字以上：立刻送出 `search:<字>`。
  - 1–2 個字：延遲 300ms；延遲期間再改內容會取消前一次排程，只送最後的內容。
- 同一次送出時寫入尋找剪貼簿，不是每打一個字就寫一次。
- `search:` 後面原樣接搜尋字，不修剪頭尾空白；字裡的冒號不影響（libghostty 取第一個冒號後的整段）。
- 空字串會讓 libghostty 清掉反白和計數，但搜尋列不關閉。
- 計數由 `SEARCH_TOTAL`（`total`）與 `SEARCH_SELECTED`（`selected`）決定，C 介面以 `-1` 表示沒有值。`selected` 從最新（最下面）一筆算起，0 是最新的。輸入後 libghostty 不會自動選取任何一筆（計數顯示 `-/N`），`SEARCH_TOTAL` 到達時也不會導覽。

| 狀態 | 計數文字 | ↑（往上、較舊） | ↓（往下、較新） |
|---|---|---|---|
| `total == -1`（還沒算完） | 不顯示 | 可用 | 可用 |
| `total == 0` | 「無結果」（次要文字色） | 停用 | 停用 |
| `total > 0`，`selected == -1` | `-/12` | 可用 | 可用 |
| `selected + 1 == total`（最舊一筆） | `12/12` | 可用 | 可用 |
| `selected == 0`（最新一筆） | `1/12` | 可用 | 可用 |
| 其他 | `(selected + 1)/total` | 可用 | 可用 |

導覽會循環（3.3），所以只有 `total == 0` 時兩個按鈕才停用。

### 3.3 導覽

- libghostty 的 `navigate_search:next` 從新往舊（畫面往上）走，`previous` 從舊往新，到盡頭會循環（在最舊一筆再 next 會到最新一筆，在最新一筆再 previous 會到最舊一筆），和 upstream Ghostty 與 macOS 的尋找列一致；按鈕只在沒有結果時停用（3.2）。
- 搜尋框裡：↩ 是 next，⇧↩ 是 previous。
- 按鈕：↑ 是 next（tooltip「往上找（⌘G）」），↓ 是 previous（tooltip「往下找（⇧⌘G）」），✕ 是結束搜尋（tooltip「結束搜尋（Esc）」）。
- 選單「尋找下一個」⌘G、「尋找上一個」⌘⇧G：焦點在終端機或搜尋框時都可用（4.2）。選單名稱照 macOS 慣例，方向照 Ghostty：「下一個」是往上（較舊）。

### 3.4 焦點

| 情境 | 行為 |
|---|---|
| ⌘F 開啟，或搜尋中再按 ⌘F | 焦點移到輸入框，字全選 |
| 搜尋框有焦點時發生 reload（標題變動、需要注意、版面變動等） | 不搶焦點：`focusActiveTerminal` 把「first responder 是作用中 session 的 `view`（容器），或是它的子 View」都當作已經有焦點；搜尋框與 surface 都在容器底下 |
| 點另一個窗格還開著的搜尋框 | 那個窗格變成作用中窗格，並清除它的「需要注意」：輸入框取得焦點時由容器呼叫 surface 的 `onBecomeFirstResponder`，走既有的 `terminalSessionDidBecomeFocused` |
| 焦點在搜尋框時 libghostty 看到的焦點 | surface 失去焦點（游標變空心；開了 focus reporting 的程式會收到 `\e[O`）。沿用 `SurfaceFocusTracker`，不特別處理，和 upstream 一致 |
| 關閉搜尋列 | 焦點原本在搜尋列裡，就還給該窗格的終端機（surface）；原本在別處（例如 Sidebar），就不動 |
| 搜尋中切換 Tab 或 Workspace 再切回來 | 搜尋列、反白、計數都還在；焦點回到終端機，不是搜尋框 |
| 點終端機 | 終端機取得焦點，搜尋列與反白保留 |

### 3.5 Esc 與 Return

| 焦點位置 | 按鍵 | 行為 |
|---|---|---|
| 搜尋框，有字 | Esc | 焦點回到終端機；搜尋列與反白保留 |
| 搜尋框，沒字 | Esc | 結束搜尋（送 `end_search`） |
| 終端機，搜尋中 | Esc | libghostty 預設 keybind `escape → end_search`（performable）處理，搜尋列關閉；**這次 Esc 不會送進程式** |
| 終端機，沒在搜尋 | Esc | 照舊送進程式（例如中斷 claude） |
| 搜尋框 | ↩ / ⇧↩ | next / previous；在 `control(_:textView:doCommandBy:)` 攔截 `insertNewline:`，以目前事件是否按著 ⇧ 區分 |
| 搜尋框，注音等輸入法組字中 | ↩ | 只確認組字，不跳結果（組字時輸入法先處理按鍵，`doCommandBy` 不會被呼叫） |
| 搜尋框，注音等輸入法組字中 | （結果更新） | 計數與按鈕照常更新，但不改寫輸入框的字，避免組字被提前確認、送出半成品搜尋 |

### 3.6 尋找剪貼簿

| 情況 | 處理 |
|---|---|
| 開始搜尋，沒帶字 | 讀 `NSPasteboard.find`，有內容就帶入並全選 |
| 開始搜尋，帶了字（⌘E） | 用帶來的字，寫回剪貼簿 |
| 輸入框內容改變 | 和送出搜尋同一時間寫入（3.2） |
| 從別的 App 切回 Splex、搜尋列開著 | 只有別的 App 在 Splex 最後一次寫入後改過尋找剪貼簿，才把每個搜尋中的窗格（包括藏在其他 Tab、Workspace 裡的）換成剪貼簿的字並送出搜尋；同一次改動每個窗格只套用一次，不強制全選（此時焦點不一定在輸入框）。Splex 某個窗格自己寫入的字不會蓋掉其他窗格的字 |

## 4. 快捷鍵與選單

### 4.1 「編輯 > 尋找」子選單

放在「全選」之後，中間一條分隔線。action 送往 first responder；surface 不處理這四個 action，沿 responder chain 交給它的 superview `GhosttyTerminalContainerView`，由容器轉成 binding action 或呼叫 controller（5.1）。

| 項目 | 快捷鍵 | action | binding action | 何時可用 |
|---|---|---|---|---|
| 尋找… | ⌘F | `startSearch(_:)` | `start_search` | responder chain 上有終端機 |
| 尋找下一個 | ⌘G | `findNext(_:)` | `navigate_search:next` | 該窗格搜尋中、且不是確定沒有結果（與搜尋列 ↑ 相同，`canGoOlder`） |
| 尋找上一個 | ⌘⇧G | `findPrevious(_:)` | `navigate_search:previous` | 該窗格搜尋中、且不是確定沒有結果（與搜尋列 ↓ 相同，`canGoNewer`） |
| 使用所選範圍尋找 | ⌘E | `searchSelection(_:)` | `search_selection` | 終端機有選取文字 |

- 可用與否由 `GhosttyTerminalContainerView.validateUserInterfaceItem` 判斷。焦點在 Sidebar、Git 歷史、審閱畫面時 responder chain 上沒有終端機，四項自動停用。
- 「結束搜尋」不進選單；Ghostty 預設的 ⌘⇧F 沒被 Splex 選單占用，照樣由 libghostty 處理。
- 選單快捷鍵優先於使用者在 Ghostty 設定裡的同一組按鍵（和現有拷貝、貼上相同）；綁到其他按鍵的 `start_search` 仍然有效。

### 4.2 焦點在搜尋框時的按鍵

- ⌘C、⌘V、⌘A 由 field editor 處理，作用在輸入框的文字。
- ⌘F、⌘G、⌘⇧G、⌘E 輸入框不處理，沿 responder chain 經 `TerminalSearchBar` 傳到 `GhosttyTerminalContainerView`，所以在搜尋框裡也能導覽。

### 4.3 「Git 歷史」改成 ⌘⌥G

| 位置 | 修改 |
|---|---|
| `UI/MainMenu.swift:144` | modifiers `[.command, .shift]` → `[.command, .option]` |
| `UI/MainWindowController.swift:314-315` | 註解改成 ⌥⌘G |
| `UI/MainWindowController.swift:398` | tooltip 改成「Git 歷史（⌥⌘G）」 |
| `Docs/specs/2026-10-17-git-history-view-design.md` 第 14、39、69、200 行 | 改成 ⌘⌥G，加註「2026-10-22 因終端機搜尋改鍵」 |
| `Docs/KNOWN_ISSUES.md:24` | 從缺口清單移除「搜尋」 |

`GitHistoryViewTests` 只呼叫 `toggleGitHistory(nil)` 與選單 selector，不需要改。

## 5. 架構

採「AppKit 搜尋列與 surface 放在同一個容器 View」：`GhosttyTerminalSession.view` 改成回傳新的 `GhosttyTerminalContainerView`，裡面是填滿的 `GhosttySurfaceView` 和右上角的 `TerminalSearchBar`，兩者是兄弟 View。

**為什麼不把搜尋列直接放進 surface view**：libghostty 在 macOS 會把 `GhosttySurfaceView` 設成 layer-hosting view（先指定 `layer` 再設 `wantsLayer = true`，見 `Vendor/ghostty/src/renderer/Metal.zig:96-107`），layer 內容由 libghostty 自己控制。Apple 的規範是 layer-hosting view 不應有子 View，AppKit 不替它管理子 View 的 layer，繪製順序與更新都不保證。upstream 的搜尋框也是和 surface 同層的兄弟 View（SwiftUI ZStack）。

**為什麼放在容器裡仍能用 responder chain**：surface 和搜尋列的 `nextResponder` 都是容器，所以四個搜尋指令放在容器上，焦點在終端機或搜尋框都收得到，不必另外轉送；搜尋列也跟著容器移動、隱藏、縮放、被圓角裁切。

### 5.1 Terminal 層

**`TerminalSession` protocol**（修改，`Terminal/TerminalSession.swift`）

- 新增 `var focusView: NSView { get }`：要取得鍵盤焦點時交給 `makeFirstResponder` 的 View。protocol extension 預設回傳 `view`，`FakeTerminalSession` 不用改；`GhosttyTerminalSession` 回傳 surface。
- `view` 的意義不變：放進版面的那個 View（Ghostty 版現在是容器）。

**`TerminalSearchState`**（`Terminal/TerminalSearch.swift`，新；純值型別，不依賴 AppKit）

- 欄位：`needle: String`、`total: Int?`、`selected: Int?`（`nil` 對應 C 介面的 `-1`）。
- 推導：計數文字、`canGoOlder`（↑）、`canGoNewer`（↓），規則見 3.2 表格。
- 靜態規則：`normalizedNeedle(_:)`（換行改空白）、`sendDelay(for:)`（空字串或 3 個字以上為 0，否則 0.3 秒）。

**`TerminalSearchController`**（同檔；每個 session 一個，深模組）

- 對外介面：`begin(needle:)`、`end()`、`needleDidChange(_:)`、`next()`、`previous()`、`update(total:)`、`update(selected:)`、`refreshFromPasteboard()`、`stop()`，以及唯讀的 `state: TerminalSearchState?`（`nil` 表示沒在搜尋）。
- 內部負責：延遲送出與取消、換行正規化、尋找剪貼簿讀寫、組 binding action 字串、搜尋結束後忽略遲到的回呼。
- 依賴從 init 注入：`perform: (String) -> Void`（送 binding action）、`TerminalFindPasteboard`（預設 `.shared`，包住 `NSPasteboard.find`，記住 Splex 最後一次寫入的 changeCount，分辨外部 App 的改動；3.6）、可手動觸發的計時器。
- 透過 `presenter`（弱參考，由容器實作）通知：顯示或更新、要求輸入框取得焦點並全選、隱藏。

**`GhosttyTerminalContainerView`**（`Terminal/Ghostty/GhosttyTerminalContainerView.swift`，新）

- 一般的 layer-backed `NSView`，`isFlipped` 與 surface 相同（`false`），`acceptsFirstResponder` 為 `false`（焦點一律給 surface 或輸入框）；surface 以 autoresizing 填滿 bounds。
- 實作 presenter：需要時建立 `TerminalSearchBar` 並加為子 View，放在 surface 之上、右上角（內距 `Spacing.gutter`），在 `layout()` 依 bounds 決定寬度（6 節）；隱藏時若焦點在搜尋列內就把焦點交給 surface。
- 新增 `@objc` 指令 `startSearch(_:)`、`findNext(_:)`、`findPrevious(_:)`、`searchSelection(_:)`，實作 `NSUserInterfaceValidations` 判斷可用與否（4.1）。`startSearch`、`searchSelection` 經 surface 送 binding action；`findNext`、`findPrevious` 呼叫 controller。
- 圓角：`TerminalAreaView.roundCardCorners` 原本就作用在 `session.view`，現在變成容器；`roundCorners` 會設 `masksToBounds`，連同 surface 的 layer 一起裁切。

**`GhosttySurfaceView`**（修改）

- 原本 private 的 `performBindingAction(_:)` 改成 internal，供容器與 controller 使用。
- 不加子 View；拷貝、貼上、全選維持原樣。
- 監聽 `NSApplication.didBecomeActiveNotification` 的地方（`observeFocusChanges`）另外通知容器，讓搜尋中的 controller 呼叫 `refreshFromPasteboard()`。

**`GhosttyTerminalSession`**（修改）

- 建立 surface 時一併建立容器與 controller，`perform` 接到 surface 的 `performBindingAction`。
- `view` 回傳容器，`focusView` 回傳 surface。
- `handle(action:)` 新增：`START_SEARCH` → `begin(needle:)`；`END_SEARCH` → `end()`；`SEARCH_TOTAL` → `update(total:)`；`SEARCH_SELECTED` → `update(selected:)`。四者都回傳 true。
- `close()` 時呼叫 `controller.stop()`。

### 5.2 UI 層

**`TerminalSearchBar`**（`UI/TerminalSearchBar.swift`，新）

- AppKit View：輸入框（placeholder「搜尋」）、計數文字、↑ ↓ ✕ 三個按鈕；用 DesignTokens 的間距、字型、顏色，淺色與深色模式都要清楚。
- 只把使用者操作轉給 controller（`needleDidChange`、`next`、`previous`、結束），以及「Esc 且有字」時請容器把焦點交給 surface；自己不保存搜尋狀態。
- 輸入框取得焦點時呼叫 surface 原本的 `onBecomeFirstResponder`（3.4），由容器接線。

**`TerminalAreaView`**（修改）

- `activeTerminalView` 維持回傳作用中 session 的 `view`（容器），用來判斷焦點是否已在這個終端機裡。
- 新增 `activeTerminalFocusView`，回傳作用中 session 的 `focusView`，給 `makeFirstResponder` 使用。

**`WorkspaceContentViewController.focusActiveTerminal`**（修改，`UI/WorkspaceContentViewController.swift:254-262`）

- 「已經有焦點」的判斷從 `window.firstResponder === target` 改成「first responder 是 `activeTerminalView` 或它的子 View」；搜尋框（field editor）與 surface 都在容器底下。
- 需要移動焦點時改成 `makeFirstResponder(activeTerminalFocusView)`。

**`MainMenu`**（修改）：新增 4.1 的子選單、4.3 的改鍵。

### 5.3 資料流

```
⌘F → surface（first responder）不處理 → 容器.startSearch → binding "start_search" → libghostty
   → START_SEARCH(needle) → GhosttyRuntime.handleAction → session.handle → controller.begin
   → presenter（容器）：顯示搜尋列、輸入框取得焦點並全選

打字 → TerminalSearchBar → controller.needleDidChange →（延遲）binding "search:<字>" ＋ 寫尋找剪貼簿
   → libghostty 背景搜尋、反白 → SEARCH_TOTAL / SEARCH_SELECTED → controller.update → presenter 更新計數

↩／↑／⌘G → controller.next → "navigate_search:next"
⇧↩／↓／⌘⇧G → controller.previous → "navigate_search:previous"
✕／Esc → "end_search" → END_SEARCH → controller.end → presenter 隱藏
```

## 6. 錯誤處理與邊界情況

| 情況 | 處理 |
|---|---|
| claude 持續輸出 | libghostty 持續更新 `total`、`selected`，照收到的值顯示 |
| 舊內容超過 scrollback 上限被丟掉 | `selected` 可能變成 `-1`，顯示 `-/N`，不另外處理 |
| 全螢幕程式切到 alternate screen | libghostty 只搜尋目前畫面；claude 用主畫面，scrollback 搜得到 |
| 程式結束，窗格變成已結束的提示 | `close()` 時 `stop()`：取消延遲中的搜尋，之後的回呼一律忽略 |
| 重新啟動已結束的終端機 | 新 session，搜尋列關閉 |
| `END_SEARCH` 之後才收到 `SEARCH_TOTAL` / `SEARCH_SELECTED` | 不在搜尋中，忽略 |
| 窗格比搜尋列窄 | 搜尋列寬度固定 280pt；窗格較窄時改成「窗格寬度減左右內距」，只縮輸入框，計數與按鈕不縮 |
| 非作用中窗格 | 搜尋列跟著變暗；變暗覆蓋層 `hitTest` 回傳 nil，搜尋列照樣點得到 |
| 縮放窗格、Focus Mode、調整分割比例 | 搜尋列是容器的子 View，容器在 `layout()` 重新擺放，不另外處理 |
| 卡片模式的圓角 | `roundCardCorners` 作用在容器並設 `masksToBounds`，surface 與搜尋列一起被裁切；搜尋列在右上角內距內，不會被圓角切到 |
| 審閱畫面或 Git 歷史開著 | 終端機隱藏，搜尋列一起隱藏；狀態保留；選單四項停用 |
| binding action 執行失敗 | 沿用 `performBindingAction`：只寫 warning log，不跳提示 |
| surface 已釋放 | 直接略過 |

## 7. 測試策略

**單元測試（不需 libghostty）**

| 測試類別 | 內容 |
|---|---|
| `TerminalSearchStateTests` | 3.2 表格每一列的計數文字與 ↑↓ 可用狀態；`sendDelay` 對空字串、1、2、3 個字；`normalizedNeedle("a\nb\r") == "a b "` |
| `TerminalSearchControllerTests` | 用 `perform` 記錄器、獨立名稱的 `NSPasteboard`（tearDown `releaseGlobally`）、手動計時器：`begin(needle: "x")` 寫剪貼簿並送 `search:x`；沒帶字時讀剪貼簿；1–2 個字連續修改只送最後一次；3 個字立刻送；`next()` 送 `navigate_search:next`、`previous()` 送 `navigate_search:previous`；`end()` 取消延遲且之後的 `update(total:)` 被忽略；`stop()` 取消延遲；`refreshFromPasteboard()` 只套用別的 App 的改動且內容不同時才換字，兩個 controller 共用同一個 `TerminalFindPasteboard` 時互不覆蓋 |
| `TerminalSearchBarTests` | ↩ 呼叫 next、⇧↩ 呼叫 previous；Esc 有字時要求回到終端機、沒字時結束；計數文字與按鈕停用對應 state；組字中（有 marked text）更新不改寫輸入框；窄於 280pt 時不超出邊界 |
| `MainMenuShortcutTests`（新） | 「編輯 > 尋找」四項與快捷鍵；「Git 歷史」為 ⌘⌥G；**整個主選單沒有重複的快捷鍵組合** |
| 焦點同步（加在現有的 Workspace UI 測試） | 用 `FakeTerminalEngine`，在假 session 的 view 裡放文字框並取得焦點，reload 後焦點仍在文字框；修正前此測試應失敗 |
| `focusView` 預設值 | `FakeTerminalSession` 沒有覆寫時 `focusView === view`；`focusActiveTerminal(force: true)` 讓 `focusView` 成為 first responder；焦點測試用的假 session 其 `focusView` 與 `view` 不同（不可成為焦點的 View 裡含可成為焦點的子 View） |

**整合測試（真的 libghostty，加在既有的 `GhosttyTerminalIntegrationTests`，沿用 `TerminalTestHelpers`）**

註：該類別的 `startSession` 與 tearDown 是 private，所以不另開新類別。

1. `/bin/zsh -f` 裡 `echo` 三行含 `needle`、一行不含。
2. 對容器呼叫 `startSearch(nil)`，等搜尋列出現且輸入框有焦點。
3. 輸入 `needle`，等 `total == 3`；`findNext` 後等計數為 `1/3`。
4. 走到最舊一筆後再往上，循環到最新一筆（3/3 → 1/3），再往下回到 3/3。
5. 結束搜尋，搜尋列隱藏、焦點回到 surface（`focusView`）。
6. 輸入框取得焦點時 `onBecomeFirstResponder` 被呼叫。
7. 容器結構：`session.view` 是 `GhosttyTerminalContainerView`、`session.focusView` 是 `GhosttySurfaceView`，surface 是容器的子 View 且 frame 等於容器 bounds；surface 沒有任何子 View。

**既有測試的調整**：`GhosttyTerminalIntegrationTests` 把 `session.view` 當成 surface 的地方改用 `focusView`（第 62、135、227-228 行）；第 203 行的 `masksToBounds` 檢查保留在 `session.view`（容器，經 `roundCorners` 或容器自己設定），並加一條檢查 surface 的 `masksToBounds`。

**Debug 版實機驗收（不碰穩定版）**

| 項目 | 驗證方式 |
|---|---|
| claude 輸出中搜尋 | claude 忙碌、標題持續變動時打字不被打斷，計數即時更新 |
| 注音 | 在 claude 持續輸出的窗格裡，搜尋框用注音輸入「錯誤」，↩ 只確認組字、組字不被結果更新打斷 |
| 分割窗格 | 兩個窗格各自搜尋；點非作用中窗格的搜尋框，該窗格變成作用中 |
| 分割窗格與尋找剪貼簿 | 分割窗格各搜不同的字，⌘Tab 到別的 App 再回來，兩邊的字都不變；在別的 App 用 ⌘E 換字後回來，兩邊都換成新字 |
| Esc | 3.5 表格四種情況；搜尋中在終端機按 Esc，claude 沒收到 |
| 尋找剪貼簿 | Safari 用 ⌘E 選字，回 Splex 按 ⌘F 帶入該字 |
| 快捷鍵 | ⌘⌥G 開關 Git 歷史；⌘⇧G 往下找；焦點在 Sidebar 時 ⌘F 停用 |
| 外觀 | 淺色、深色、卡片模式下搜尋列清楚 |
| 審閱畫面 | 審閱中搜尋列跟著隱藏，回到終端機後還在 |

**完成標準**：完整測試套件通過；`GitHistoryViewTests.testLogColumnCollapsesAndRestores` 在基準 commit 上就固定失敗（不是偶發，與本功能無關），`GhosttyColorSchemeTests` 仍偶發失敗，出現時照實列出名稱。實機驗收每項附結果。

## 8. 預設值

| 項目 | 值 |
|---|---|
| 位置 | 窗格右上角，內距 `Spacing.gutter` |
| 搜尋列寬度 | 280pt（窗格較窄時縮到窗格寬度減左右內距） |
| 延遲送出 | 1–2 個字 300ms；空字串或 3 個字以上立刻 |
| 輸入框 placeholder | 搜尋 |
| 無結果文字 | 無結果 |
| 尋找剪貼簿 | `NSPasteboard.find` |
| 快捷鍵 | ⌘F 尋找、⌘G 往上找、⌘⇧G 往下找、⌘E 使用所選範圍、Esc／⌘⇧F 結束；Git 歷史 ⌘⌥G |

## 9. 風險與待驗證事項

| 風險 | 等級 | 說明與對策 |
|---|---|---|
| libghostty 搜尋 API 隨 Vendor 更新變動 | 中 | 搜尋是 upstream 較新的功能。四個 action 與 binding 字串集中在 `TerminalSearchController` 和 `handle(action:)`，整合測試會在更新 Vendor 後抓到變動 |
| 搜尋中在終端機按 Esc，第一下只關搜尋 | 低 | Ghostty 原本設計，只在搜尋列看得到時發生 |
| 搜尋框有焦點時 claude 收到 focus-out | 低 | 事實上鍵盤確實不在終端機，和 upstream 一致 |
| 使用者已習慣 ⌘⇧G 開 Git 歷史 | 低 | 使用者已同意改成 ⌘⌥G；選單與 tooltip 都會顯示新快捷鍵 |
| field editor 是否會攔下 ⌘E | 低（已確認） | field editor 不實作 `searchSelection(_:)`，會往上傳；2026-10-22 實機確認焦點在搜尋框時 ⌘E 改用終端機選取的文字搜尋 |
| 注音組字中按 ↩ 是否誤跳結果 | 低（已確認） | 輸入法先處理；2026-10-22 實機確認組字中的 ↩ 只確認組字，計數仍是 `-/N` |
| 在別的 App 換了尋找剪貼簿，切回時正在看的搜尋字被換掉 | 低 | 刻意的行為，和 upstream、macOS 尋找列一致；只在其他 App 改過剪貼簿、內容又不同時才換，同一次改動只套用一次（Splex 自己的寫入見下一列） |
| 組字中結果更新改寫輸入框 | 低（已處理） | `update(with:)` 在 field editor 有 marked text 時不改寫文字 |
| 窗格之間經尋找剪貼簿互相覆蓋搜尋字 | 低（已處理） | `TerminalFindPasteboard` 記住 Splex 最後寫入的 changeCount，只套用外部 App 的改動 |
| libghostty 的導覽會循環（與原本設計假設相反） | 低 | 實作照引擎行為接受循環；若之後要不循環，在 controller 的 next()／previous() 依 canGoOlder／canGoNewer 擋下即可 |
| `session.view` 從 surface 改成容器 | 中 | 用到 `session.view` 的版面、隱藏、變暗覆蓋層、`WorkspaceManager.swift:924` 的 `superview.bounds` 位置不變；只有給焦點的地方要改用 `focusView`，以及整合測試把 `view` 轉型成 surface 的地方。漏改的焦點呼叫會讓 `makeFirstResponder` 落在容器（不接受焦點）而失敗，由第 7 節的焦點測試與整合測試抓到 |

### 9.1 2026-10-22 實機驗收結果

在 Debug 版的任務 Review Lab 3 驗收，左窗格是持續輸出的 claude，右窗格是 shell。

| 第 7 節項目 | 結果 | 實測內容 |
|---|---|---|
| claude 輸出中搜尋 | 通過 | 打字期間焦點一直在搜尋框，計數即時更新 |
| 注音 | 通過 | 以注音鍵碼輸入「錯誤」：組字的 3 秒內計數從 `-/30` 增加到 `-/35`，輸入框始終保留組字中的「錯」；↩ 只確認組字；尋找剪貼簿只有「錯誤」 |
| 分割窗格 | 通過 | 左右各搜「錯誤」與「warning」；點非作用中窗格的搜尋框，該窗格變成作用中 |
| 分割窗格與尋找剪貼簿 | 通過 | ⌘Tab 到 Finder 再回來，兩邊的字都不變；在 Finder 期間把尋找剪貼簿改成「lab3」，回來後兩邊都換成「lab3」，再切一次不重複套用 |
| Esc | 通過 | 3.5 表格四種情況；claude 忙碌時，搜尋列開著的兩次 Esc 都沒有中斷 claude，搜尋列關閉後的 Esc 才中斷 |
| 快捷鍵 | 通過 | ⌘⌥G 開關 Git 歷史；⌘⇧G 是往下找、不開 Git 歷史；焦點在 Workspace 清單時 ⌘F 不動作；↩／⇧↩／⌘G 導覽正常，到頭會循環（`1/26` 往下 → `26/26`） |
| 外觀 | 通過 | 使用者目視確認淺色、深色與卡片模式 |
| 審閱畫面 | 通過 | 審閱中與 Git 歷史開著時搜尋列隱藏；回到終端機後搜尋列與搜尋字還在 |

驗收中發現並修正：搜尋列建立時寬度為 0，第一次排版前和內容的最小寬度衝突，log 出現 `Unable to simultaneously satisfy constraints`；改成建立時就給 preferred width 與 fitting height（`b2438a6`），重建後兩個窗格開搜尋都沒有衝突訊息。窗格窄到約 150pt 以下時仍可能衝突，沒有處理。

其他觀察：
- ⌘E 寫進尋找剪貼簿的是原始選取文字（保留換行），輸入框顯示的是換行改成空白後的版本；不影響搜尋。
- claude 窗格的計數會變少（例如 35 → 26），看起來是 Claude Code 在輸出或窗格變寬窄時重繪、清掉了舊內容，libghostty 照畫面內容計數。

## 10. 2026-10-23 修訂：搜尋列移到標題列

使用者要求把搜尋列放到標題列，並嫌原本的太小。拍板的決定：

| 項目 | 決定 |
|------|------|
| 位置 | 標題列 Tab 列的右端，搜尋時剛好排在 Git 按鈕左邊；和 Tab 列同一個工具列項目，顯示或收起不必插入、移除工具列項目 |
| 顯示時機 | 和以前一樣只在搜尋時出現（⌘F 出現，Esc 或 ✕ 收起） |
| 分割窗格 | 整個視窗只有一條搜尋列，跟著作用中窗格換綁定；各窗格仍保留自己的搜尋字與結果，切到沒在搜尋的窗格就收起，切回來照原樣顯示 |
| 尺寸 | 高度 28pt（與 Tab 列同高）、輸入框 13pt（與系統工具列搜尋框相同，比外框的 12pt 大一級）、計數 12pt 等寬字、按鈕圖示 12pt／寬 24pt；寬度 320pt，視窗變窄時 Tab 先捲動，搜尋列最後才縮，最窄 200pt |

實作重點：

- `TerminalSearchBar` 由 `WorkspaceContentViewController` 持有，用 `bind(to: TerminalSearchTarget?)` 換綁定；controller 的 `presenter` 只指向作用中窗格，背景窗格的結果更新只留在 controller 的 `state`。
- `TerminalSession.searchTarget` 提供綁定所需的接線（controller、還焦點的 surface、轉送選單指令的容器、輸入框焦點通知）；容器不再放搜尋列。
- 搜尋列不在終端機的 responder chain 上，所以搜尋列自己實作 `startSearch`／`findNext`／`findPrevious`／`searchSelection` 與 `validateUserInterfaceItem`，轉給綁定窗格的容器。`supplementalTarget(forAction:sender:)` 不會被 `tryToPerform` 查詢，所以不採用。
- 焦點在搜尋框時換了作用中窗格（切 Tab、切 Workspace、切換窗格）：搜尋列先把焦點交還給視窗，再由 `focusActiveTerminal(force: false)` 交給新的作用中終端機，字不會打進別的窗格的搜尋。
- Git 歷史或審閱蓋住終端機時搜尋列收起（綁定 nil），搜尋狀態留在窗格裡，露出來時照原樣顯示。

