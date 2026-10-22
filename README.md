# Splex

Splex 是 macOS 原生終端機應用程式，以 Swift + AppKit 撰寫，終端機引擎使用 [Ghostty](https://github.com/ghostty-org/ghostty) 的 libghostty（GhosttyKit）。

長期目標是管理完整的開發工作情境，並整合 Claude Code、Codex、Git Worktree 與 AI Agent 管理。目前已完成 Terminal MVP 與 **Workspace Management System**。

## 目前功能

**Workspace**（詳見 [Docs/WORKSPACE_ARCHITECTURE.md](Docs/WORKSPACE_ARCHITECTURE.md)）

- 多個 Workspace（獨立的工作環境），左側 Sidebar 切換；切換時其他 Workspace 的程序持續執行
- 每個 Workspace 可有多個 Tab，Tab 內可水平 / 垂直分割，分隔線可拖曳
- Workspace 可關聯 Project（同一目錄共用），標頭顯示目錄、Git branch、執行中數量
- 重新命名、關閉（結束終端機但保留版面）、刪除（有執行中的終端機時警告）
- Workspace 設定自動保存；重新開啟 App 時還原版面，經使用者同意才重新啟動終端機
- 畫面以終端機為主角：標題列（Sidebar 上方的 App 圖示與名稱、Tab 列、Sidebar／Git 歷史／通知／Inspector 切換）、左側 Workspace Sidebar（含 Quick Access）、終端機區域、底部狀態列（作用中終端機狀態、branch、目錄）、右側 Inspector（預設收起）
- Focus Mode（⌥⌘F）：收起 Sidebar、Inspector 與狀態列，只留終端機；再按一次還原
- Quick Access：從已建立的 Project，或目前 repository 的 Git worktree 開啟 Workspace（已有同目錄的 Workspace 就切換過去）
- 任務（⇧⌘N）：填名稱與描述，自動建立 `task/` branch 與 worktree，開一個 Workspace 並以描述啟動 claude；完成後在 Splex 內審閱 diff（含未 commit 的修改），squash 合併回基底 branch 或丟棄，worktree、branch 與 Workspace 一併清除；審閱時可以在 diff 上雙擊或右鍵留意見，按「貼到 claude」把所有意見整理成一段貼進任務的 claude 輸入框（不會自動送出，確認後自己按 Return）
- Workspace 設定（⌘I 或 Sidebar 右鍵）：名稱、工作目錄、預設指令（例如 `claude`）、環境變數（`KEY=VALUE` 多行文字），以及關聯 Project 的名稱與共用環境變數；只套用到之後啟動的終端機
- 「需要注意」提示：背景終端機響鈴（BEL）或送出桌面通知（OSC 9 / 777，例如 Claude Code 等待回覆）時，Sidebar 與 Tab 標示 ●、Sidebar 顯示通知內容、Dock 顯示數量；⌘⇧U 依新到舊跳到需要注意的終端機

**終端機**

- 原生 AppKit 視窗，內嵌 libghostty 終端機（Metal 繪製）
- 啟動使用者預設的登入 Shell，沿用使用者的 Shell 設定與 PATH
- 鍵盤輸入，包含輸入法組字（注音、日文等）與 Ctrl 組合鍵
- 滑鼠選取、捲動；複製（⌘C）、貼上（⌘V）、全選（⌘A）
- ⌘F 在窗格右上角搜尋 scrollback（英文不分大小寫），↩／⌘G 往上、⇧↩／⌘⇧G 往下（到頭會循環），⌘E 用選取文字搜尋，Esc 回到終端機、再按一次關閉；搜尋字與系統的尋找剪貼簿同步
- 不安全貼上確認（例如內容含換行時）
- 拖放：把檔案拖進終端機會輸入跳脫後的路徑（多個檔案以空白分隔，例如把圖片拖給 Claude Code），網址與文字直接輸入；不會自動執行
- 視窗縮放時同步調整終端機欄列數
- Shell 結束時自動關閉該窗格；結束 App 時釋放所有終端機資源
- 讀取使用者的 Ghostty 設定檔（`~/.config/ghostty/config`），字型、配色等設定與 Ghostty 共用
- 終端機配色跟著 Splex 的淺色／深色外觀切換：設定檔寫 `theme = light:X,dark:Y` 時換成對應主題；沒有自訂背景時，終端機背景與視窗背景一致

後續規劃見 [Docs/ROADMAP.md](Docs/ROADMAP.md) 與 [Docs/WORKSPACE_ROADMAP.md](Docs/WORKSPACE_ROADMAP.md)。

## 常用快捷鍵

| 功能 | 快捷鍵 |
|---|---|
| 新增 Workspace / 切換到第 N 個 | ⌘N / ⌘1~⌘9 |
| 上一個 / 下一個 Workspace | ⌃⌘[ / ⌃⌘] |
| 重新命名 / 關閉 Workspace | ⌘⇧R / ⌘⇧W |
| Workspace 設定 | ⌘I |
| 新增 / 關閉 Tab、切換 Tab | ⌘T / ⌥⌘W、⌘⇧[ / ⌘⇧] |
| 切換到第 N 個 Tab | ⌃1~⌃9 |
| 向右 / 向下分割、切換窗格 | ⌘D / ⌘⇧D、⌘[ / ⌘] |
| 選擇上 / 下 / 左 / 右方窗格 | ⌘⌥ + 方向鍵 |
| 調整窗格大小（移動分隔線） | ⌘⌃ + 方向鍵 |
| 平均分配窗格大小 | ⌘⌃= |
| 放大窗格 / 還原 | ⌘⇧↩ |
| 關閉窗格 | ⌘W |
| 顯示或隱藏 Sidebar / Inspector | ⌘B / ⌃⌘I |
| Focus Mode（只顯示終端機） | ⌥⌘F |
| 搜尋 / 往上找 / 往下找 / 用選取文字搜尋 | ⌘F / ⌘G / ⌘⇧G / ⌘E |
| Git 歷史 | ⌥⌘G |
| 從 Project / Worktree 開啟 Workspace | ⇧⌘O / ⌥⌘O |
| 新任務 | ⇧⌘N |
| 把鍵盤焦點移到 Workspace 清單 | ⇧⌘L（方向鍵切換，Return 回到終端機） |
| 跳到需要注意的終端機 | ⌘⇧U |

完整說明與 Ghostty 預設快捷鍵的差異見 [Docs/WORKSPACE_ARCHITECTURE.md](Docs/WORKSPACE_ARCHITECTURE.md) 第 7 節。

## 系統需求

| 項目 | 版本 | 說明 |
|---|---|---|
| macOS | 13.0 以上（執行）；開發機已在 macOS 27.0.1 驗證 | libghostty 最低支援 macOS 13 |
| Xcode | 27.0 以上（已驗證 27.0） | 需要 macOS SDK 與 Metal Toolchain |
| Metal Toolchain | 與 Xcode 版本相同 | 編譯 Ghostty 的 Metal shader |
| Zig | 0.16.0 | 由 `Scripts/bootstrap-zig.sh` 自動下載到專案內 `.tools/`，不需全域安裝 |
| Git | 任意近期版本 | 需要 submodule 支援 |

`xcode-select` 若指向 Command Line Tools，腳本會自動改用 `/Applications/Xcode.app`（透過 `DEVELOPER_DIR` 環境變數，不修改全域設定）。

## 快速開始

```bash
# 1. 取得原始碼（含 Ghostty submodule）
git clone --recurse-submodules https://github.com/StalicJi/Splex.git
cd Splex

# 2. 若尚未安裝 Metal Toolchain（只需一次，會安裝到 Xcode）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -downloadComponent MetalToolchain

# 3. 下載 Zig 並建置 GhosttyKit（第一次約需數分鐘，之後會使用快取）
./Scripts/dev.sh setup

# 4. 建置並啟動 Splex
./Scripts/dev.sh run
```

## 開發指令

```bash
./Scripts/dev.sh setup             # 初始化 submodule、下載 Zig、建置 GhosttyKit
./Scripts/dev.sh build             # 建置 Debug
./Scripts/dev.sh build Release     # 建置 Release
./Scripts/dev.sh test              # 執行單元測試與 Ghostty 整合測試
./Scripts/dev.sh run               # 建置並啟動 Debug 版 App
./Scripts/dev.sh install           # 建置 Release 並安裝到 ~/Applications/Splex.app（日常使用的穩定版，可與 Debug 版同時執行）
./Scripts/dev.sh clean             # 刪除 build/
FORCE=1 ./Scripts/build-ghosttykit.sh   # 強制重新建置 GhosttyKit
```

建置產物位置：`build/DerivedData.noindex/Build/Products/<Debug|Release>/Splex.app`

App 圖示：原檔是 `Design/AppIcon/` 的兩個 SVG，正式版（Release）用 `Splex-icon.svg`、開發版（Debug）用右下角有 DEV 標籤的 `Splex-icon-dev.svg`。改了 SVG 之後執行 `./Scripts/generate-app-icons.sh`（需要 `brew install librsvg`）重新產生 `App/AppIcon.xcassets`，再把 PNG 一起 commit。

也可以直接使用 xcodebuild：

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project Splex.xcodeproj -scheme Splex -configuration Debug \
  -derivedDataPath build/DerivedData.noindex -destination 'platform=macOS' test
```

或在 Xcode 中開啟 `Splex.xcodeproj`，選擇 `Splex` scheme 執行（需先完成 `./Scripts/dev.sh setup`）。

## 測試

`./Scripts/dev.sh test` 包含以下測試：

- **單元測試**（`GhosttyInputTests`）：鍵盤修飾鍵、滑鼠按鍵等 NSEvent → libghostty 的轉換規則。
- **整合測試**（`GhosttyTerminalIntegrationTests`）：以 Splex.app 為 Test Host，實際啟動 Shell 並驗證
  `echo`、`pwd`、`ls`、`git --version`、`claude --version`（未安裝時略過）、視窗縮放後的欄列數與 `stty size`、
  剪貼簿複製貼上、拖放檔案（含空白與特殊字元的路徑）與文字、Shell `exit` 後的關閉通知、BEL 與 OSC 9 通知轉成「需要注意」事件。

- **Workspace 單元測試**（`SplitTreeTests`、`WorkspaceRepositoryTests`、`WorkspaceManagerTests`、`WorkspaceAttentionTests`、`PaneLayoutTests`、`WorkspaceSettingsTests`、`EnvironmentTextTests`、`QuickAccessTests`）：分割樹操作（含依方向尋找、調整大小、平均分配）、放大窗格、JSON 存讀與損毀處理、Workspace 建立／切換／改名／刪除／還原／目錄消失等規則、「需要注意」的標示／清除／⌘⇧U 跳轉順序、設定編輯與 Project 關聯規則、環境變數文字格式、git worktree 清單解析與從 Project / Worktree 開啟 Workspace（使用假引擎，不啟動 Shell）。
- **Workspace 整合測試**（`WorkspaceIntegrationTests`）：以真實 Shell 驗證切換 Workspace 不中斷程序、只顯示選取的 Workspace、分割與關閉窗格、非作用中窗格變暗與放大窗格、存檔後還原並在原目錄重新啟動。
- **主視窗版面測試**（`MainWindowLayoutTests`）：標題與工具列、狀態列內容、單一 Tab 時仍顯示 Tab 列、Inspector 預設收起與切換、Focus Mode 進出與還原、Quick Access 選單、Tab 列的 VoiceOver 標籤與關閉按鈕顯示規則。
- **設定畫面測試**（`WorkspaceSettingsSheetTests`）：實際開啟設定 sheet，驗證格式錯誤時在 sheet 內顯示行號且不套用、在環境變數區按 Return 是換行、儲存後關閉並套用。

整合測試會短暫使用系統剪貼簿，測試結束後會還原原本的文字內容。

## 專案結構

```
Splex/
├── App/                     App 進入點與 AppDelegate
├── Terminal/                終端機抽象層（TerminalEngine / TerminalSession）
│   └── Ghostty/             libghostty 實作（Runtime、Session、SurfaceView、輸入、剪貼簿）
├── Workspace/               Workspace 模型、SplitTree、WorkspaceManager、Session 管理、JSON 持久化
├── UI/                      主視窗與工具列、Sidebar（含 Quick Access）、內容區、Inspector、Tab 列、分割版面、主選單、間距與字級（DesignTokens）
├── Tests/SplexTests/       單元測試與整合測試
├── Scripts/                 建置腳本
├── Docs/                    架構、路線圖、已知問題
├── Vendor/ghostty/          Ghostty 原始碼（git submodule，固定 commit）
└── Splex.xcodeproj
```

詳見 [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md)。

## 授權

Splex 以 [MIT License](LICENSE) 授權。Ghostty 及其相依套件的授權請見 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
