# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

（原生 macOS App，Swift + AppKit；impeccable 的平台值沒有 macOS，這裡如實記錄，設計時參考 Apple 平台的原生慣例。）

## Users

主要使用者是作者本人：個人開發者，整天開著 Splex 做日常開發，同時在多個專案與 Git worktree 之間切換，並讓多個 Claude Code、Codex 等 AI agent 平行執行。核心工作是「知道每個 agent 在哪裡、在做什麼、哪一個在等我」，再快速切過去處理。

## Product Purpose

Splex 是 macOS 原生終端機，終端機引擎使用 Ghostty 的 libghostty。它的存在目的是管理完整的開發工作情境：Workspace、Project、Tab、分割窗格與 Git worktree，並逐步整合 AI agent 的狀態與監控。成功的標準是同時跑好幾個 agent 時，不會漏掉任何一個在等回覆的終端機，切換成本接近零。

## Positioning

和 Ghostty、iTerm2、Warp 等終端機的差別在於以「多 Agent 工作情境」為單位組織畫面：Workspace / Project / Worktree 是一級概念，背景終端機的響鈴與桌面通知（例如 Claude Code 等待回覆）會轉成「需要注意」狀態，並集中呈現與跳轉。終端機本身只是基礎。

## Operating Context

- 長時間常駐：一邊用穩定版（`~/Applications/Splex.app`）工作，一邊用 Debug 版開發 Splex 本身，兩者可同時執行。
- 同時開多個 Workspace，每個 Workspace 有多個 Tab 與分割窗格，常見內容是 `claude`、`codex`、git、建置與測試指令。
- 讀取使用者既有的 Ghostty 設定檔（`~/.config/ghostty/config`）。

## Capabilities and Constraints

- 已有：同一個 Project 的 Workspace 在 Sidebar 自動成群（可收合，收合時整組收起，群組列顯示整組狀態，有成員在等你就是 WAIT）、每個 Workspace 的 SSH 連線清單（保存的連線與手打的 `ssh` 一起列出，點一下連線或跳到該窗格，⌥⌘S 選單；不儲存密碼、App 重開不自動重連）、多 Workspace、Tab、水平／垂直分割、Sidebar、從 Project／Worktree 開啟（⇧⌘O／⌥⌘O）、工具列、底部狀態列、右側 Inspector（AI 工作台：每個 AI 窗格的狀態、最後回答與子代理）、Focus Mode、「需要注意」提示（Sidebar／Tab 標示、Dock 數量、⇧⌘U 跳轉）、我的單（蓋住內容區，依目前 Workspace 的 git origin 篩選，只列該專案指派給你或你開的單與最近留言，來源是 GitLab（網址在設定視窗、token 放 Keychain 的 `gitlab-token`）或 GitHub（設定視窗勾選，沿用 gh 的登入），可拷貝成 prompt 貼給 agent，只在重新整理時更新）、長指令完成提示（背景窗格的指令跑超過門檻結束時，成功 WAIT、失敗 FAIL）、Workspace／Project 設定、拖放檔案路徑。
- 規劃中：Mission Control、CLI / Unix Socket API。
- 終端機區的字型與配色由使用者的 Ghostty 設定決定，外框 UI 不可覆蓋，必須與任意終端機配色搭配。
- 單一主視窗；不支援多視窗。
- 我的單只支援一台 GitLab 與 github.com、只讀（不支援 Merge Request、不改單據、不支援 GitHub Enterprise）；token 不寫進設定檔，GitLab 只讀 Keychain，GitHub 向 gh 取得。
- 從我的單的明細開任務時，使用者可先檢視與修改預填內容。建立前核對 Repository，建立後可從同一張單的交辦紀錄回到對應 Workspace。

## Brand Commitments

- 名稱：Splex。
- 保持 macOS 原生感：使用 AppKit 原生元件與系統語意色，支援淺色／深色外觀與系統輔助功能設定（提高對比、減少動態效果）。
- 介面文字以繁體中文為主，技術名詞保留原文。

## Evidence on Hand

- 個人專案，沒有使用者見證、客戶或效能數據，不得捏造。
- 既有設計評論：主視窗做過兩輪啟發式評審，第二輪 28/40（評審報告未進版控）。

## Product Principles

1. 終端機是主角，外框 UI 只在需要時說話。
2. 「哪個 agent 在等我」永遠一眼可見，而且能用一個快捷鍵到達。
3. 鍵盤優先：所有操作都要能用快捷鍵完成，滑鼠是補充。
4. 原生勝過自創：能用系統行為與元件就不自己發明。

## Accessibility & Inclusion

- VoiceOver 必須可用：元件要有正確的角色與標籤（例如 Tab 列以分頁語意呈現）。
- 文字對比符合 WCAG AA；遵守系統「提高對比」「減少動態效果」設定。
- 鍵盤可到達所有區域（Sidebar、Tab、Inspector）。
