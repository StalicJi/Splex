# DevMux

DevMux 是 macOS 原生終端機應用程式，以 Swift + AppKit 撰寫，終端機引擎使用 [Ghostty](https://github.com/ghostty-org/ghostty) 的 libghostty（GhosttyKit）。

長期目標是成為整合 Claude Code、Codex、Git Worktree 與 AI Agent 管理的開發工作環境。目前處於**第一階段：Terminal MVP**，只提供單一視窗、單一終端機。

## 目前功能（第一階段）

- 原生 AppKit 視窗，內嵌 libghostty 終端機（Metal 繪製）
- 啟動使用者預設的登入 Shell，沿用使用者的 Shell 設定與 PATH
- 鍵盤輸入，包含輸入法組字（注音、日文等）與 Ctrl 組合鍵
- 滑鼠選取、捲動；複製（⌘C）、貼上（⌘V）、全選（⌘A）
- 不安全貼上確認（例如內容含換行時）
- 視窗縮放時同步調整終端機欄列數
- Shell 結束時自動關閉視窗；結束 App 時釋放所有終端機資源
- 讀取使用者的 Ghostty 設定檔（`~/.config/ghostty/config`），字型、配色等設定與 Ghostty 共用

尚未提供分頁、分割視窗、側邊欄等功能，請見 [Docs/ROADMAP.md](Docs/ROADMAP.md)。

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
git clone --recurse-submodules https://github.com/StalicJi/DevMux.git
cd DevMux

# 2. 若尚未安裝 Metal Toolchain（只需一次，會安裝到 Xcode）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -downloadComponent MetalToolchain

# 3. 下載 Zig 並建置 GhosttyKit（第一次約需數分鐘，之後會使用快取）
./Scripts/dev.sh setup

# 4. 建置並啟動 DevMux
./Scripts/dev.sh run
```

## 開發指令

```bash
./Scripts/dev.sh setup             # 初始化 submodule、下載 Zig、建置 GhosttyKit
./Scripts/dev.sh build             # 建置 Debug
./Scripts/dev.sh build Release     # 建置 Release
./Scripts/dev.sh test              # 執行單元測試與 Ghostty 整合測試
./Scripts/dev.sh run               # 建置並啟動 Debug 版 App
./Scripts/dev.sh clean             # 刪除 build/
FORCE=1 ./Scripts/build-ghosttykit.sh   # 強制重新建置 GhosttyKit
```

建置產物位置：`build/DerivedData/Build/Products/<Debug|Release>/DevMux.app`

也可以直接使用 xcodebuild：

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project DevMux.xcodeproj -scheme DevMux -configuration Debug \
  -derivedDataPath build/DerivedData -destination 'platform=macOS' test
```

或在 Xcode 中開啟 `DevMux.xcodeproj`，選擇 `DevMux` scheme 執行（需先完成 `./Scripts/dev.sh setup`）。

## 測試

`./Scripts/dev.sh test` 包含兩類測試：

- **單元測試**（`GhosttyInputTests`）：鍵盤修飾鍵、滑鼠按鍵等 NSEvent → libghostty 的轉換規則。
- **整合測試**（`GhosttyTerminalIntegrationTests`）：以 DevMux.app 為 Test Host，實際啟動 Shell 並驗證
  `echo`、`pwd`、`ls`、`git --version`、`claude --version`（未安裝時略過）、視窗縮放後的欄列數與 `stty size`、
  剪貼簿複製貼上、Shell `exit` 後的關閉通知。

整合測試會短暫使用系統剪貼簿，測試結束後會還原原本的文字內容。

## 專案結構

```
DevMux/
├── App/                     App 進入點與 AppDelegate
├── Terminal/                終端機抽象層（TerminalEngine / TerminalSession）
│   └── Ghostty/             libghostty 實作（Runtime、Session、SurfaceView、輸入、剪貼簿）
├── UI/                      視窗與主選單
├── Tests/DevMuxTests/       單元測試與整合測試
├── Scripts/                 建置腳本
├── Docs/                    架構、路線圖、已知問題
├── Vendor/ghostty/          Ghostty 原始碼（git submodule，固定 commit）
└── DevMux.xcodeproj
```

詳見 [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md)。

## 授權

DevMux 以 [MIT License](LICENSE) 授權。Ghostty 及其相依套件的授權請見 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
