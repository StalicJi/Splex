# Splex 架構

本文件分兩部分：第一部分是 Ghostty / cmux 整合方式的技術調查結果，第二部分是 Splex 的架構與模組職責。

調查日期：2026-10-14。Ghostty 固定在 `291fd050b9e9c293c8adb6a140742649b7e42d3a`（main 分支，版本字串 `1.3.2-HEAD`）。

---

## 第一部分：技術調查

### 1. libghostty 的公開狀態

Ghostty 提供兩套 C API：

| API | 內容 | 官方定位 |
|---|---|---|
| `include/ghostty.h`（libghostty-internal，即 GhosttyKit） | 完整終端機：PTY 與 Shell 管理、Metal 繪製、字型、輸入編碼、剪貼簿、設定檔 | header 開頭明確說明：**唯一的使用者是 Ghostty 自家 macOS App，不是為外部使用設計**，多數函式沒有文件 |
| `include/ghostty/vt.h`（libghostty-vt） | 只有終端機狀態與跳脫序列解析、輸入編碼、render state | 官方建議外部嵌入者使用，但標註 **work-in-progress、API 不穩定** |

**Splex 的選擇：使用 libghostty-internal（GhosttyKit）。** cmux 也採用同樣做法。

| 考量 | libghostty-internal | libghostty-vt |
|---|---|---|
| 第一階段要自己實作的範圍 | 只有 AppKit 事件轉接 | 需自行實作 PTY / Shell 啟動、Metal 或 CoreText 繪製、字型 fallback、游標、選取、捲動 |
| API 穩定性 | 不保證，隨 Ghostty macOS App 需求變動 | 明確標註不穩定 |
| 與 Ghostty 行為一致 | 完全一致（同一套核心） | 只有核心解析一致，繪製與互動需自行對齊 |

主要風險是官方不支援外部使用：升級 Ghostty 時可能遇到 API 破壞性變更。Splex 的對策是固定 commit，並把所有 `ghostty_*` 呼叫限制在 `Terminal/Ghostty/` 目錄內（見第二部分）。若未來要改用 libghostty-vt，只需新增一個 `TerminalEngine` 實作，UI 不必修改。

其他事實：

| 項目 | 結論 |
|---|---|
| Swift Package / 預編譯套件 | **沒有**官方 SPM 套件或官方預編譯 xcframework |
| 嵌入方式 | 以 `zig build -Demit-xcframework=true` 建出 `GhosttyKit.xcframework`（靜態函式庫 + `ghostty.h` + `module.modulemap`），與 Ghostty 自家 macOS App 相同 |
| API 變動實例 | v1.3.1 與 main 之間，剪貼簿回呼從「單一字串」改為「MIME 陣列」，`ghostty_runtime_read_clipboard_cb` 的簽章完全不同。升級 Ghostty 時必須重新對照 header |

### 2. GhosttyKit 建置方式

```
zig build -Demit-macos-app=false -Demit-xcframework=true \
          -Dxcframework-target=native -Dsentry=false -Di18n=false -Doptimize=ReleaseFast
```

| 參數 | 用途 |
|---|---|
| `-Demit-macos-app=false` | 不建 Ghostty.app，只建函式庫 |
| `-Demit-xcframework=true` | 輸出 `macos/GhosttyKit.xcframework` |
| `-Dxcframework-target=native` | 只建本機架構（arm64）；`universal` 會包含 macOS universal + iOS，建置時間長很多 |
| `-Dsentry=false` | 不連結 Ghostty 內建的 crash reporter |
| `-Di18n=false` | 不需要 gettext |

建置期依賴：

| 依賴 | 原因 | Splex 的取得方式 |
|---|---|---|
| Zig（major.minor 必須完全相符） | `build.zig` 的 `requireZig` 檢查 | `Scripts/bootstrap-zig.sh` 下載官方 tarball 到 `.tools/`，驗證 SHA256 |
| Xcode macOS SDK | 連結系統框架 | Xcode 27.0 |
| Metal Toolchain（`xcrun metal`） | 建置時編譯 Metal shader（`src/build/MetallibStep.zig`） | `xcodebuild -downloadComponent MetalToolchain` |

建置結果另外產出 `zig-out/share/terminfo` 與 `zig-out/share/ghostty`，執行期需要（見第 5 節）。

### 3. Zig 版本與 macOS 27 的相容性問題（影響版本選擇）

原本計畫固定在最新正式版 v1.3.1（需要 Zig 0.15.x），實測失敗：

- 現象：Zig 0.15.2 在 macOS 27.0.1 上連 build runner 都無法連結，出現大量 `undefined symbol: _free`、`_getenv` 等 libSystem 符號錯誤。
- 驗證：用最小 Zig 程式測試，原生目標（`aarch64-macos.27.0.1`）失敗；指定 `-target aarch64-macos.15.0` 成功（此時 Zig 使用內建 libSystem stub，而非 SDK）。改用 SDK 26.5 仍然失敗，因此不是 SDK tbd 格式問題，而是 Zig 0.15.2 的 Mach-O 連結器不支援 macOS 27 原生目標。
- 結論：Zig 0.16.0 在相同環境可正常連結。由於 v1.3.1 綁定 Zig 0.15.x，改用 **Ghostty main 固定 commit + Zig 0.16.0**（使用者已同意此方案）。

### 4. cmux 的整合方式（僅參考，未複製程式碼）

cmux 授權為 **GPL-3.0-or-later**（部分伺服器元件為 BUSL-1.1），Splex 為 MIT，因此只閱讀其流程概念，沒有複製任何程式碼。

| cmux 的做法 | Splex 的選擇 |
|---|---|
| submodule 引用自家 fork `manaflow-ai/ghostty` | 直接引用官方 `ghostty-org/ghostty`，避免依賴第三方 patch |
| 優先下載自家 GitHub Release 的預編譯 xcframework，失敗再本機建置 | 一律本機從原始碼建置，可完全重現；以「Ghostty commit + target + optimize + Zig 版本」作為快取鍵 |
| 以 `~/.cache/cmux/ghosttykit` 做跨專案快取 | 產物放在專案內 `Vendor/`（gitignore），不寫入家目錄 |
| 建置參數 `-Dsentry=false -Di18n=false -Demit-macos-app=false` | 採用相同參數（這些是 Ghostty 的公開建置選項） |

### 5. Swift 橋接與執行期整合

| 項目 | 做法 |
|---|---|
| Swift 匯入 | xcframework 內含 `module GhosttyKit { umbrella header "ghostty.h" }`，Swift 直接 `import GhosttyKit` |
| 連結 | Xcode 連結 `GhosttyKit.xcframework`，另加 `-lc++ -framework Carbon`（與 Ghostty 官方 Xcode 專案一致），其餘系統框架由 Swift autolink 處理 |
| 繪製 | 把 `NSView` 指標放進 `ghostty_surface_config_s.platform.macos.nsview`；libghostty 的 Metal renderer 會自行設定該 View 的 `layer` 與 `wantsLayer` |
| Resources | libghostty 從執行檔往上尋找 `Contents/Resources/terminfo/78/xterm-ghostty` 定位 resources。Splex 的 Run Script（`Scripts/copy-ghostty-resources.sh`）把 `terminfo/` 與 `ghostty/` 複製進 App bundle。少了它，`TERM` 會退回 `xterm-256color`，shell integration 也無法載入 |
| 部署版本 | libghostty 最低 macOS 13.0，Splex 的 `MACOSX_DEPLOYMENT_TARGET` 也設為 13.0 |

### 6. Shell 啟動、環境變數與 PATH

經原始碼（`src/termio/Exec.zig`）查證並實測：

- libghostty 在 macOS 上以 `/usr/bin/login -flp <user> ...` 包裝 Shell，所以 Shell 是**登入 Shell**，會讀取 `/etc/zprofile`（`path_helper`）、`~/.zprofile`、`~/.zshrc`。
  即使 Splex 從 Finder 啟動（行程環境只有極少的 PATH），使用者的 PATH 也能正確建立。實測 `claude --version` 可以找到使用者安裝的 `claude`。
- 子程序會繼承 Splex 行程的環境，再由 libghostty 加上 `TERM=xterm-ghostty`、`COLORTERM=truecolor`、`TERMINFO`、`GHOSTTY_RESOURCES_DIR`、`TERM_PROGRAM=ghostty`、`TERM_PROGRAM_VERSION`。
- `TerminalSessionConfiguration.environment` 透過 `env_vars` 傳入，libghostty 會**最後套用**並覆蓋同名變數。
- 工作目錄：從 Finder 啟動時行程 cwd 是 `/`，Splex 預設明確傳入家目錄。
- 指定 `command` 時，libghostty 會強制開啟 `wait-after-command`：指令結束後保留畫面，按任意鍵才關閉。
- 執行不到 `abnormal-command-exit-runtime`（預設 250ms）就結束的程序，會被視為異常結束：只顯示錯誤訊息，不會關閉。

### 7. 授權

| 元件 | 授權 | 對 Splex 的影響 |
|---|---|---|
| Ghostty | MIT | 可使用、修改、靜態連結；需保留版權與授權聲明（見 `THIRD_PARTY_NOTICES.md`） |
| libghostty 靜態連結的 `pkg/` 相依套件 | 各自不同（FreeType、HarfBuzz、Oniguruma、zlib 等） | **對外發佈前需逐一審查**，目前尚未完成 |
| cmux | GPL-3.0-or-later | 未複製任何程式碼 |

---

## 第二部分：Splex 架構

### 分層

```
App（AppDelegate、main.swift）
  │ 組裝相依性：建立 GhosttyTerminalEngine，交給 UI
  ▼
UI（MainWindowController、Sidebar、內容區、MainMenu）
  │ 只依賴 WorkspaceManager 與 TerminalSession 協定
  ▼
Workspace（WorkspaceManager、TerminalSessionManager、模型、持久化）— 詳見 WORKSPACE_ARCHITECTURE.md
  │ 只依賴 TerminalEngine / TerminalSession 協定
  ▼
Terminal（抽象層）── TerminalEngine、TerminalSession、TerminalSessionDelegate、TerminalSessionConfiguration
  ▲ 實作
Terminal/Ghostty（libghostty 實作）
  GhosttyTerminalEngine → GhosttyRuntime（ghostty_app_t）→ GhosttyTerminalSession（ghostty_surface_t）
                                                          └→ GhosttySurfaceView（NSView）
```

UI 與 App 層看不到任何 `ghostty_*` 型別，未來替換終端機引擎時只需新增 `TerminalEngine` 實作。

### 模組職責

| 檔案 | 職責 |
|---|---|
| `Terminal/TerminalEngine.swift` | 引擎協定：建立 Session、結束前是否需要確認、釋放全域資源 |
| `Terminal/TerminalSession.swift` | Session 協定與設定值。提供 View、標題、終端機指令與右鍵選單接線，並透過 delegate 回報標題變更與關閉要求。 |
| `Terminal/Ghostty/GhosttyTerminalEngine.swift` | 第一次建立 Session 時才初始化 libghostty（延遲初始化） |
| `Terminal/Ghostty/GhosttyRuntime.swift` | 每個行程一個：`ghostty_init`、讀取使用者 Ghostty 設定、`ghostty_app_t`、所有 C 回呼的轉送、App 焦點同步 |
| `Terminal/Ghostty/GhosttyTerminalSession.swift` | 一個 surface（Shell + PTY）的生命週期；處理標題、游標、開啟 URL、剪貼簿讀寫與確認、關閉要求 |
| `Terminal/Ghostty/GhosttySurfaceView.swift` | AppKit 整合：鍵盤（含 IME / `NSTextInputClient`）、滑鼠、捲動、尺寸與縮放、焦點、編輯選單、拖放 |
| `Terminal/TerminalDropContent.swift` | 拖放與「貼上」共用檔案和網址物件轉換。檔案轉成跳脫後的路徑，網址原樣輸入 |
| `Terminal/Ghostty/GhosttyInput.swift` | NSEvent → libghostty 輸入結構的純函式轉換（可單元測試） |
| `Terminal/Ghostty/GhosttyClipboard.swift` | NSPasteboard 與 libghostty 剪貼簿 C 結構的轉換；目前只支援 `text/plain` |
| `Terminal/PaneNavigation.swift` | 引擎中立的版面型別（`SplitPlacement`、`PaneFocusTarget`） |
| `UI/MainWindowController.swift` 等 | 主視窗、Sidebar、內容區、終端機區域；詳見 `WORKSPACE_ARCHITECTURE.md` |
| `UI/MainMenu.swift` | 以程式碼建立主選單（不使用 Storyboard） |

### Bot 對話核心

`Workspace/BotCenter.swift` 在主執行緒管理 Bot、對話及記憶。個別 Bot 的聊天可使用 `Bot.directConversationID`；其他入口可自訂對話 ID，並在每則訊息指定接收的 Bot。畫面透過 `onChange` 更新 Bot 清單、訊息、回合狀態與 `persistenceError`。編輯、改寫記憶或刪除前，呼叫端可用 `editRestriction`、`deleteRestriction` 回報拒絕原因。

每段對話有一個執行中的回合，最多再接受一則等待的訊息。停止、逾時與完成依抵達順序決定訊息結果；回合程序退出並讀完輸出才啟動下一則。重試會用原寄件者和內容建立新訊息。單獨對話預設逾時 10 分鐘，回合進行時阻止系統閒置睡眠。`prepareForTermination()` 對所有回合送出強制停止，共用 2 秒收尾期限後存檔，逾期的程序由背景繼續回收。

`BotTurnRunner` 每輪在獨立 session 啟動 CLI，以 stdin 傳入提示，並用私有暫存目錄保存 schema 和提供 `TMPDIR`。`AgentCommandEnvironment` 組裝 CLI 搜尋路徑與環境，也供單據擬稿使用。Runner 驗證事件與工具，對程序群組送出停止訊號，並在回收主程序前清理群組。生命線的寫端由 App 持有，App 意外退出時監看程序因讀到 EOF 結束整個群組。

Bot 文件以 `VersionedJSONFile` 的格式原子寫入 `bots.json`。重新讀取時，工作中與等待的訊息會改為中斷，損毀整份文件時備份原檔；個別 Bot 欄位無法讀取時以預設值復原，無法還原的紀錄會通報並在首次覆寫前備份原檔。預設提示由 `BotPrompt` 依最近對話組成。透過 `BotTurnOptions` 指定 schema 時，訊息的回覆保留 schema 所產生的 JSON 文字。

`BotConfiguration.avatar` 是版本 1 的選填字串欄位，未知值會回到由 Bot UUID 位元組決定的固定機器人。建立 Bot 時，`BotCenter` 依當下清單配給使用人數最少的機器人。建立或讀取小組遇到重複頭像時會更新開發者的設定，載入時的調整隨下次存檔一起寫入。編輯時透過 `onChange` 更新 Sidebar、對話及 Inspector。

`BotDocument.collapsedGroupIDs` 是版本 1 的選填陣列。讀取時只保留現存小組的有效 ID，欄位缺漏或型別不符時預設展開。刪除小組時一併移除收合紀錄。Sidebar 透過 `onChange` 依識別碼更新原有列，並從實際進行中的訊息判斷工作成員。

`BotDocument.sidebarOrder` 是版本 1 的選填 UUID 字串陣列，保存小組和單獨 Bot 的順序。載入時逐項略過無效或重複的 ID，缺漏項目依小組在前、單獨 Bot 在後的預設順序補在末尾。刪除小組時，該組成員依角色順序接替小組的位置。拖曳期間，Sidebar 保留當下的列結構，透過原有的 `onChange` 更新文字與狀態，落下或取消後再套用最新的列結構。

`BotWorkCoordinator` 管理雙人小組的派工、開發、檢查與審查。小組對話沿用 `BotCenter` 的回合與等待佇列，工作、每輪檢查輸出尾段、退回與差異摘要保存在 `bots.json`。輸出尾段在寫入前遮蔽憑證。MainWindowController 接上任務移除與檢查異動，放開 worktree 前先等 Bot 停止，再停止檢查。只有 `tasks.json` 與 `bots.json` 都正常讀取才會對帳，將對應任務已不在的工作標為已結束，並清理無對應工作的 `botName`。啟動後，剩下的進行中工作會移到「需要你」。

`BotDiscussionCoordinator` 管理 2～6 人的唯讀討論。成員建立後固定，可用同一種或不同種 AI，專案可各自獨立或沒有 Git。工作小組使用同一個 Git 主工作樹並支援派工。討論提示只帶回答者的記憶，依使用的 AI 送給 Anthropic 或 OpenAI，成員也能讀到前面的對話。本機任何 Codex 都可能讀到存檔。

討論回合共用 `BotTurnRunner` 與 `BotMessage`。回覆需包含 `next`，值為 `null` 或包含完整成員名稱與交接文字的 `{to, message}`。協調器用啟動當時的有效成員名單把名稱辨認成 ID，接續前再確認成員仍有效。正文的 `@名字` 不觸發交接。交接訊息以 Bot 為寄件者，提示把內容及寄件者當作資料。

每則使用者訊息有 6 次額度，失敗、停止與重試都計入，也會使用所選 AI 的訂閱額度。回覆與接續回合或待交接一起原子寫入，再依存好的歷史啟動下一位。用完時「繼續討論」在同一次寫入加 6 次、記下新一輪並清除待交接。存不下回覆時留在記憶體，等待「再存一次」重新檢查接手者並寫入。專案、AI 或解析符號連結後的根目錄與建立時不同就暫停成員，恢復原狀後即可回答。使用者可在訊息開頭加 `@名字` 或按「回覆」指定成員。插話要先停止並等程序收尾，送出新訊息會清除待交接並開新的回合組。

`BotDiscussionStore` 將討論資料寫到同目錄的 `bot-discussions.json`。較新版本的檔案保留原樣，損毀時備份原檔，磁碟上的回答中回合重開視為中斷。已有討論小組的舊版也能保留回覆次數和待交接。`bots.json` 儲存 Bot 設定、記憶、單獨對話及工作小組。

`BotChatTimeline` 依訊息順序、工作及成員資料建立聊天列。段首以該段第一則訊息識別，回合則以訊息 ID 識別；延伸工作線時，原有的文字 View 與選取可沿用。決定卡片固定在對話底部，由工作目前的狀態與 `BotWorkCoordinator.actions(for:)` 決定內容和動作。派工原文保留於存檔及段首提示，`BotPrompt` 維持讀取已存的訊息。

`BotWorkTimeline` 將工作與各輪紀錄整理成 Inspector 的時間軸。版本 1 的 `BotWorkRound.developedAt` 在開發完成時一併寫入，讀取時略過缺漏或無效的值。檢查時間來自該輪實際執行的檢查。進行中的秒數取自同一件工作的開發或審查回合，只有右欄可見時更新時間標籤。輸出展開狀態依工作、輪次及步驟保存，動作按鈕依種類恢復焦點。

工作明細的審閱動作進入既有任務審閱。合併確認顯示用實際收進 squash 的 commit 所核對的結果，警告不阻擋合併。合併衝突由使用者在任務終端機處理。

### 終端機右鍵選單

`TerminalAreaView` 透過各窗格的 `TerminalSession` 接線。右鍵將點到的窗格設為作用中，由引擎帶著按下前的選取狀態及點到的連結向 UI 取得選單。UI 透過該窗格的 session 判斷並執行終端機指令，分割與關閉則送出同一窗格的 `PaneHeaderAction`。程式啟用滑鼠回報時，右鍵交給 libghostty，Shift＋右鍵開啟選單。

選單依序為「拷貝、貼上、全選」｜「尋找…、使用所選範圍尋找」｜「開啟連結」（點在 HTTP 或 HTTPS 網址上時）｜「向右分割、向下分割」｜「清除畫面」｜「關閉窗格」。快捷鍵以文字顯示，按鍵由主選單或 libghostty 處理。連結取自所點列的畫面文字，由 `TerminalLinkOpener` 依既有規則處理。清除畫面使用 `clear_screen` binding。

⌘ 點檔名時，`GhosttySurfaceView` 先判斷前景 Shell 或 AI CLI 的本機檔案。命中後在放開時經由 session delegate 開啟同一個 Tab 的檔案窗格。SSH、tmux 等其他前景程式、帶 scheme 的連結，以及找不到檔案或查詢逾時的點擊，都交給 Ghostty。

「貼上」優先用剪貼簿的文字。只有檔案或網址物件時，`GhosttySurfaceView` 會共用 `TerminalDropContent` 的轉換，透過 `ghostty_surface_paste_text` 套用不安全貼上確認。OSC 52 與 Kitty 剪貼簿協定由 `GhosttyClipboard` 讀取文字，程式讀不到由檔案或網址物件轉成的路徑或網址。

### Control 層與 `splex` 指令

讓 Splex 終端機裡的 claude 呼叫 `splex` 開任務（`splex task`）或開 Tab agent（`splex tab`），並查詢、等待與關閉它們（只有 Tab agent 能由 CLI 關）。設計與決定見 `Docs/specs/2026-10-23-agent-cli-design.md`（任務）與 `Docs/specs/2026-11-17-tab-agent-cli-design.md`（Tab agent）。

```
splex（Tools/SplexCLI，target splex-cli）─ Shared/ ─► Unix socket ─► Control/（只屬於 Splex）
 argv → 一行 JSON 請求 → 一行 JSON 回應 → 輸出與結束碼            ControlServer → ControlCommandHandler
                                                                  → TaskManager／TabAgentLauncher／TabAgentCloser／AgentWaitCoordinator
```

| 檔案 | 職責 |
|---|---|
| `Shared/ControlProtocol.swift`、`ControlCommandLine.swift`、`ControlClient.swift` | App 與 CLI 共用（兩個 target 編譯同一份檔案）：請求與回應型別、錯誤碼、協定版本；argv 與輸出的純函式；socket 用戶端 |
| `Tools/SplexCLI/main.swift` | `splex` 主程式：讀環境變數與描述，串起上面三者；只依賴 Foundation，不連結 GhosttyKit 與 AppKit |
| `Control/ControlEndpoint.swift` | 啟動時準備 `~/Library/Application Support/<bundle id>/control/control.sock`（0700 目錄、flock、殘留 socket、bind／listen）；服務不了時回 `.unavailable`，終端機就不注入憑證 |
| `Control/ControlServer.swift` | accept、uid 檢查、同時連線與讀取逾時、解碼請求交給 handler；`task.wait` 與 `tab.wait` 都走登記＋斷線偵測，等待期間監看連線，斷線就取消 |
| `Control/ControlCommandHandler.swift` | `@MainActor` 轉換層：token → 請求者的 Workspace 與窗格 → 呼叫 `TaskManager`、`TabAgentLauncher`、`TabAgentCloser` 或 `AgentWaitCoordinator` → 回應；稽核記錄 |
| `Control/SessionTokenRegistry.swift` | 每個終端機 session 一把 token（只在記憶體）；終端機結束後立即失效 |
| `Control/ControlEnvironment.swift`、`ControlServiceAssembly.swift` | 注入終端機的 `SPLEX_SESSION_TOKEN`、`SPLEX_SOCKET`、`SPLEX_CLI` 與 `PATH`；組裝端點、registry、handler 與 server，並提供 `stop()`／`closeSocket()` 給結束流程 |
| `Control/TabAgentLauncher.swift` | `tab.new` 的規則：Tab agent 名額上限、codex 同目錄檢查、背景開 Tab（不搶焦點）、建立 Tab agent 紀錄 |
| `Control/TabAgentCloser.swift` | `tab.close` 的規則：只能關同一個窗格開的、agent 要確定停下來、只關 agent 那一格 |
| `Control/AgentSummaries.swift` | 組任務與 Tab agent 的摘要（含 `reason` 提示）；handler 與兩個 `AgentWaitCoordinator` 共用 |
| `Control/AgentStopState.swift` | 依窗格狀態（與 Sidebar 同一個來源）算出任務與 Tab agent 的 agent 狀態與是否停下來（含 `starting`／`unknown`／`exited` 的時間規則） |
| `Control/AgentWaitCoordinator.swift` | 泛型的等待登記（任務與 Tab agent 各一個實例）；登記 `wait` 的等待；每輪 Agent 狀態刷新後判斷、處理逾時與取消，保證只回應一次 |

`splex task new` 和 `splex tab new` 開啟的 claude 由窗格的登入 shell 執行 `claude --bg` 與 `claude attach`。`AgentMonitor` 將 attach 工作 ID 交給 `ClaudeActivityReader`，依背景 worker 的登記檔讀取狀態與對話。`WorkspaceManager` 保存工作 ID，區分使用者關閉窗格時的 `claude stop` 與 App 結束後的接回流程。這項整合依賴 Claude Code 2.1.358 的行為。詳見 [Workspace 與 Session 生命週期](WORKSPACE_LIFECYCLE.md)。

建置：`splex-cli` 是 command-line tool target（產物 `splex`），Splex target 依賴它，以 Copy Files 放進 `Splex.app/Contents/Helpers/splex`；`Shared/` 同時屬於兩個 target。

### 物件生命週期與記憶體管理

| 物件 | 建立 | 釋放 | 說明 |
|---|---|---|---|
| `ghostty_init` 全域狀態 | 第一次建立 `GhosttyRuntime` | 行程結束 | 以靜態旗標確保只呼叫一次 |
| `ghostty_config_t`、`ghostty_app_t` | `GhosttyRuntime.init` | `GhosttyRuntime.shutdown()`（`applicationWillTerminate`） | 必須在所有 surface 釋放後才釋放 |
| `ghostty_surface_t` | `GhosttyTerminalSession.init` | `GhosttyTerminalSession.close()`（由 `TerminalSessionManager.terminate` 呼叫） | `close()` 可重複呼叫；`deinit` 只作為漏關時的保險 |

指標與參照：

- surface 的 userdata 是 Session 的**未保留**指標。surface 一定在 Session 釋放前被釋放，所以回呼不會拿到懸空指標。
- wakeup 回呼可能來自任何執行緒，透過 `GhosttyRuntime.current`（weak）在主執行緒找回 runtime，runtime 釋放後的 wakeup 會被安全忽略。
- `TerminalSessionManager` 強參照執行中的 Session；Session 只以 weak 參照 delegate（`WorkspaceManager`），沒有循環參照。
- libghostty 的 close 回呼延到下一輪 run loop 才通知上層，避免在回呼期間釋放 surface（use-after-free）。

結束 App 的順序：`applicationWillTerminate` → `WorkspaceManager.prepareForTermination()`（標記狀態、同步存檔）→ 所有 `session.close()`（釋放 surface、結束 Shell）→ `engine.shutdown()`（釋放 app 與 config）。

### 執行緒模型

- 所有 UI 與 libghostty API 呼叫都在主執行緒（型別標註 `@MainActor`，Swift 6 嚴格並行檢查）。
- libghostty 內部的 IO 執行緒（PTY 讀寫）與繪製執行緒由 libghostty 自行管理。
- `wakeup_cb` 從任意執行緒觸發，Splex 以 `DispatchQueue.main.async` 排程 `ghostty_app_tick`。
- 其餘回呼（action、剪貼簿、關閉）由 libghostty 在主執行緒同步呼叫（與 Ghostty 官方 App 的假設相同），以 `MainActor.assumeIsolated` 進入主執行緒隔離區。

### 鍵盤輸入流程

1. `performKeyEquivalent`：Command 組合鍵先交給主選單（⌘C、⌘V、⌘Q 等）；只有 Ctrl+Return、Ctrl+/ 直接送進終端機（避免被 AppKit 攔截）。
2. 選單沒有處理的組合鍵，由 AppKit 送到 `keyDown`。
3. `keyDown` 依 libghostty 設定（例如 `macos-option-as-alt`）調整轉換用的修飾鍵，再呼叫 `interpretKeyEvents` 交給 macOS 輸入法。
4. 輸入法完成的文字透過 `insertText` 累積，與按鍵事件一起以 `ghostty_surface_key` 送出；組字中的文字以 `ghostty_surface_preedit` 顯示。
5. 控制字元（例如 Ctrl+C）不附文字，由 libghostty 自行編碼。

### 擴充點（後續階段，目前未實作）

| 階段 | 功能 | 預計擴充位置 |
|---|---|---|
| Phase 2 | Tabs、Split | `GhosttyTerminalSession.handle(action:)` 目前把 `NEW_TAB`、`NEW_SPLIT` 等 action 交回 libghostty；屆時在 UI 層新增 Workspace / Pane 模型，由 delegate 接收這些要求 |
| Phase 2 | Sidebar、快捷鍵 | `MainMenu` 與新的 Workspace 視窗控制器 |
| Phase 3 | Claude Code 偵測、Agent 狀態 | `GhosttyTerminalSession.visibleText()`、`ghostty_surface_foreground_pid`、`PWD` / `SET_TITLE` / `COMMAND_FINISHED` action |
| Phase 3 | CLI / Unix Socket API：送出指令、讀取輸出 | 開任務、列出、查狀態、等待已完成（見上方 Control 層）；送出指令可建在 `GhosttyTerminalSession.sendText(_:)`、`sendReturnKey()`（目前供整合測試使用），讀取輸出可建在 `visibleText()` |
| 後續 | 一般終端機重接 | 評估由 tmux 或獨立 Session Host 保留原本的 PTY |
