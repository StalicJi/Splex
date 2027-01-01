---
name: Splex
description: 以終端機狀態列語法組織多 Agent 工作情境的原生 macOS 終端機外框
colors:
  wait-yellow: "#FFCC00"
  run-green: "#18773A"
  fail-red: "#FF3B30"
  exit-gray: "#00000080"
  label: "#000000D9"
  secondary-label: "#00000080"
  quaternary-label: "#0000001A"
  window-background: "#ECECEC"
  unemphasized-selected-content-background: "#DCDCDC"
  tech-accent-dark: "#46D2F0"
  tech-accent-light: "#0E93B8"
  tech-accent-text-light: "#0B6E8A"
  chrome-titlebar-dark: "#0A0A0A"
  chrome-panel-dark: "#141414"
  chrome-statusbar-dark: "#0A0A0A"
  chrome-hairline-dark: "#2B2B2B"
  chrome-titlebar-light: "#F3F5F8"
  chrome-panel-light: "#EEF1F5"
  chrome-statusbar-light: "#F3F5F8"
  chrome-hairline-light: "#DADFE6"
  chrome-selected-dark: "#2B2B2B"
  chrome-selected-light: "#FFFFFF"
  chrome-hover-dark: "#1F1F1F"
  chrome-hover-light: "#F9FAFC"
  terminal-background-dark: "#141414"
  git-history-background-dark: "#0A0A0A"
  git-pane-background-dark: "#141414"
  issues-background-dark: "#141414"
typography:
  text:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 400
  text-emphasized:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 600
  section-header:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 600
    letterSpacing: "0.4px"
  section-header-mono:
    fontFamily: "SF Mono, ui-monospace, Menlo, monospace"
    fontSize: "11px"
    fontWeight: 400
    letterSpacing: "1.5px"
  subsection-title:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 400
  data:
    fontFamily: "SF Mono, ui-monospace, Menlo, monospace"
    fontSize: "11px"
    fontWeight: 400
  token:
    fontFamily: "SF Mono, ui-monospace, Menlo, monospace"
    fontSize: "11px"
    fontWeight: 600
rounded:
  plate: "3px"
  tab: "6px"
  pane-card: "8px"
  inspector-group: "8px"
spacing:
  hairline: "2px"
  tight: "4px"
  small: "8px"
  gutter: "12px"
  section: "16px"
components:
  status-wait-plate:
    backgroundColor: "{colors.wait-yellow}"
    textColor: "#000000"
    typography: "{typography.token}"
    rounded: "{rounded.plate}"
    padding: "0 4px"
    height: "16px"
    width: "52px"
  status-text:
    textColor: "{colors.run-green}"
    typography: "{typography.token}"
    padding: "0 4px"
    height: "16px"
    width: "52px"
  tab:
    textColor: "{colors.label}"
    typography: "{typography.text}"
    rounded: "{rounded.tab}"
    padding: "0 4px 0 8px"
    height: "22px"
  tab-hover:
    backgroundColor: "{colors.chrome-hover-light}"
  tab-selected:
    backgroundColor: "{colors.chrome-selected-light}"
    textColor: "{colors.label}"
    typography: "{typography.text-emphasized}"
  section-header:
    textColor: "{colors.secondary-label}"
    typography: "{typography.section-header}"
  sidebar-row:
    textColor: "{colors.label}"
    typography: "{typography.text}"
    height: "60px"
  sidebar-card:
    backgroundColor: "{colors.chrome-selected-light}"
    rounded: "10px"
  status-bar:
    typography: "{typography.text}"
    padding: "0 12px 0 8px"
    height: "24px"
  tab-strip:
    padding: "0 8px"
    height: "28px"
  pane-header:
    typography: "{typography.text}"
    height: "24px"
  pane-card:
    rounded: "{rounded.pane-card}"
  inspector-group:
    backgroundColor: "quaternaryLabelColor × 0.5 alpha"
    rounded: "{rounded.inspector-group}"
    padding: "8px"
  inspector-group-compact:
    padding: "4px"
  subsection-title:
    textColor: "{colors.secondary-label}"
    typography: "{typography.subsection-title}"
  terminal-area:
    padding: "8px"
---

# Design System: Splex

## Overview

**Creative North Star: "The Status Line"**

Splex 的外框用終端機自己的語言說話：tmux window list、statusline、固定寬度的等寬狀態欄位。狀態欄位是一欄可以由上而下一眼掃完的狀態圓點：綠色實心＝RUN、空心＝IDLE、黃色實心＝WAIT（使用者 2026-11-22 決定拿掉 WAIT／RUN／IDLE 狀態字），讓「哪個 agent 在等我」一眼看得出來。

主視窗深色外觀採用 BridgeMind 的中性黑灰色盤（使用者 2026-12-27 決定），淺色外觀沿用淺灰色盤，搭配單一青色強調色 Tech Accent（使用者 2026-12-26 決定）。視窗結構、SF Pro 與 SF Mono 字體、SF Symbols 沿用 macOS 原生樣式，自動跟隨外觀與輔助功能設定。狀態色沿用 Ghostty 主題的 ANSI 色盤與系統色退回規則，RUN 固定用亮綠。外框以 12pt 為主，層次來自字重、大寫、反白、底色明暗與細分隔線。

密度高而安靜：開著（RUN、IDLE）是預設狀態，不需要被強調；顏色只出現在狀態與可操作元素上；狀態不畫色塊。

**Key Characteristics:**
- 單一字級（12pt SF Pro），等寬字（11pt SF Mono）用於代號、資料與 WORKSPACES 區段標題。
- 全 App 共用同一個狀態欄位元件：一顆 SF Symbol，固定寬度上下對齊。
- 狀態色取自終端機主題 ANSI 色盤（黃＝WAIT、紅＝FAIL、亮黑＝IDLE／EXIT）；RUN 例外，固定用亮綠。
- 狀態不畫色塊。選取中的 Tab 與 Sidebar 選取卡片共用 Chrome 色表的「選取」底色。
- 固定色盤搭配單一 Tech Accent。光暈只用在 Accent Glow Rule 列的位置，外框不加漸層、持續動畫或模糊材質。

## Colors

外框底色與細線用 Chrome，強調色用 Tech Accent，文字以 macOS 系統語意色為主。狀態色照原有的終端機主題規則解析，終端機卡片與間隙繼續跟隨終端機主題。frontmatter 中的系統色是淺色外觀下的退回值。

### Primary
- **Prompt Yellow**（WAIT，主題 ANSI yellow，退回 `systemYellow`）：淺色外觀的 WAIT 實心圓用主題原色（使用者 2026-11-22 要「黃全滿」）。深色外觀的實心圓與兩種外觀的計數數字依 Legible Text Rule 調整。

### Secondary
- **Running Green**（RUN，固定色：深色外觀 `#4CD964`、淺色外觀 `#18773A`，不取主題 ANSI green）：Sidebar、Tab 列、窗格標題列、狀態列、Inspector 的 RUN 符號，以及子代理計數與「檢查通過」符號。理由：常見主題（例如 Ghostty 預設）的綠偏橄欖色，小符號看起來接近灰白，認不出在跑。兩個值本身都對各自外觀的對比基準達到 4.5:1。
- **Failure Red**（FAIL，主題 ANSI red，退回 `systemRed`）：啟動失敗與長指令失敗的符號，以及我的單檢視「更新失敗」的符號。
- **Exited Gray**（IDLE／EXIT，主題 ANSI bright black，退回 `secondaryLabelColor`）：閒置與已結束的符號。

### Neutral
- **Label**（`labelColor`）：名稱與主要文字，含選取中 Tab 的名稱。
- **Secondary Label**（`secondaryLabelColor`）：區段標題、branch、路徑、數量、快捷鍵、Tab 編號、工具按鈕圖示。
- **Quaternary Label**（`quaternaryLabelColor`）：Inspector 分組卡片的底色以此色的一半濃度繪製。
- **Window Background**（`windowBackgroundColor`）：淺色外觀的狀態文字對比基準。
### Tech Accent
- **Tech Accent**（使用者 2026-12-26 決定）取代 App 裡的 `controlAccentColor`，系統控制項仍使用自己的焦點環。深色用 `#46D2F0`，淺色框線與圖形用 `#0E93B8`，淺色文字用 `#0B6E8A`（對白底 ≥4.5:1）。狀態列的文字按鈕「重新啟動已結束的終端機」用 Tech Accent，只有目前 Workspace 有已結束的終端機時才出現。

### Chrome
外框色盤使用動態色，依所在 view 的外觀解析。選取中的 Tab 與 Sidebar 選取卡片共用「選取」底色。「滑過」用於滑過的 Tab，色值介於標題列與「選取」底色之間，底色變化小於選取時。

| 外觀 | 標題列 | Sidebar 與 Inspector（panel） | 狀態列 | 細線（hairline） | 選取 | 滑過 |
| --- | --- | --- | --- | --- | --- | --- |
| 深色 | `#0A0A0A` | `#141414` | `#0A0A0A` | `#2B2B2B` | `#2B2B2B` | `#1F1F1F` |
| 淺色 | `#F3F5F8` | `#EEF1F5` | `#F3F5F8` | `#DADFE6` | `#FFFFFF` | `#F9FAFC` |

### Named Rules
**The Borrowed Palette Rule.** 狀態色一律從 `ANSIPalette` 解析（`StatusColors.resolve`），沒有主題時退回對應的系統色。不要為狀態寫死自訂色值。

**The Legible Text Rule.** 狀態符號與計數（WAIT／RUN／IDLE／EXIT／FAIL）的對比至少 4.5:1。深色是以主視窗最亮的選取底色 `#2B2B2B` 為基準，淺色以 `windowBackgroundColor` 為基準（WAIT 實心圓沿用主題原色）。不足時以 5% 為一步往白（深背景）或黑（淺背景）混色直到達標。

**The One Plate Rule.** 狀態一律只用彩色符號，不畫有色色塊（WAIT 原本是唯一的黃色色塊，使用者 2026-11-22 決定拿掉，改成黃色實心圓）。選取中的 Tab 與 Sidebar 選取卡片共用 Chrome 色表的「選取」底色。新增狀態或元件不得引入有色色塊（標題列用量膠囊的淡青色底，以及我的單的藍點與 Closed 膠囊是下文寫明的例外）。

**The Color Means State Rule.** 顏色只用在狀態與可操作元素上；名稱、標題、資料一律使用系統語意灰階。作用中或選取中的元素可以用 Tech Accent 細框。

## Typography

**Body Font:** SF Pro（`NSFont.systemFont`）
**Label/Mono Font:** SF Mono（`NSFont.monospacedSystemFont`）

**Character:** 一個 12pt 字級撐起整個外框，像終端機狀態列一樣只靠字重、大寫與反白分層；11pt SF Mono 與 12pt SF Pro 在視覺上等高，所以資料與名稱能同列並排而不跳動。

### Hierarchy
- **Text**（400，12pt）：Workspace／Tab／終端機名稱、Inspector 卡片的標題與最後回答、狀態列標題、WAIT 通知摘要。
- **Text Emphasized**（600，12pt）：選取中或需要注意的名稱（選取列、WAIT 列、選取中 Tab；作用中終端機的名稱是等寬字的粗體，見 Pane Card）、Inspector 作用中窗格卡片的標題、Sidebar 群組列的 Project 名稱。
- **Section Header**（SF Pro 600，12pt，字距 0.4pt，`secondaryLabelColor`）沿用共用的 `Typography.sectionHeader`，用於 BOTS、WORKSPACES 以外的所有區段標題，包含「AI 窗格」等中文標題，以及 `GITLAB`、`TASK`、`ISSUE` 等全大寫英文標題。
- **Section Header Mono**（SF Mono 400，11pt，字距約 1.5pt，`secondaryLabelColor`）另設 `Typography.sectionHeaderMono`，用於 Sidebar 全大寫的 BOTS 與 WORKSPACES。
- **Subsection Title**（400，12pt，`secondaryLabelColor`，不全大寫，`Typography.subsectionTitle`）：卡片內的 L2 小標（Inspector 的「子代理」）。比 Section Header 低一階，靠字重與大小寫區分，不換字級；右側可放數量。
- **Data**（SF Mono 400，11pt，中段截斷）：branch、路徑、數量、快捷鍵、Tab 編號、SSH 列的連線目標（`user@host` 或 Host 別名）、標題列的用量百分比與時段。
- **Token**（SF Mono 600，11pt）：短代號（`SSH`、子代理數、Git 變更狀態）。

### Named Rules
**The One Size Rule.** 外框只有 12pt（等寬 11pt 為光學對齊）。不要用字級製造層次，改用字重、大寫、反白或分隔線。唯一例外是閱讀區（`ReadingType`）：我的單詳細內容的單標題 18pt semibold、描述、留言內文與檔案窗格的 Markdown 預覽 13pt（等寬 12pt，行距 1.35 倍）、Markdown 標題依層級 `#` 20pt、`##` 17pt、`###` 15pt（`ReadingType.headingSize`，比照 GitLab，使用者 2026-11-21 決定），因為那裡是讀長文的地方，不是外框；同一區的單號、byline、小標、按鈕仍是 12pt。

**The Mono Is Data Rule.** 等寬字只用在代號與資料（branch、路徑、數量、編號、SSH 連線目標）。標題、名稱、說明文字用 SF Pro，BOTS 與 WORKSPACES 區段標題例外，使用 SF Mono。SSH 列的名稱是連線目標，算資料，所以用等寬字。

## Layout

三欄 `NSSplitViewController`：Sidebar（預設 240pt、最小 220pt）、內容區、Inspector（最小 200pt）；預設視窗 1180×720，最小 640×360，`fullSizeContentView` 讓 Sidebar 延伸到標題列下方。

間距以 4pt 為基準：`hairline` 2、`tight` 4、`small` 8、`gutter` 12、`section` 16。

- **標題列：** 精簡標題列（`unifiedCompact`），高度留給終端機。紅綠燈之後是 Sidebar 切換；內容欄起點（系統標題原本的位置）是「Splex」文字（系統標題列字型；使用者 2026-11-22 決定拿掉 App 圖示），不加邊框、沒有膠囊背景；右側由左至右是四顆按鈕（包成一個 `NSToolbarItemGroup`，每顆是 20pt 寬的 `CompactToolbarItem`，相鄰中心相距 28pt；系統單獨的工具列項目一顆至少 36pt，使用者 2026-11-22 決定收緊）：我的單（`list.bullet.rectangle`，tooltip「我的單（⌃⌘G）」，有未讀時接著分 repo 寫「：l1-ems 2、go-device-simulator 1」；按下一律彈出分 repo 的未讀選單（見「我的單檢視」的「分 repo 未讀選單」，使用者 2026-11-16 決定），⌃⌘G 仍直接開關清單；選單「顯示方式 › 我的單 › 全部標為已讀」（無快捷鍵，未讀總數大於 0 才可按）可清掉兩個來源全部未讀，包含沒有對應 Workspace 的專案；設定了 GitLab 網址或勾選了 GitHub 才出現在工具列上，兩個都沒有時不顯示，開著時呈開啟狀態；右上角紅圈顯示全部專案的未讀總數（新單＋未讀留言），0 時不顯示；背景每 5 分鐘更新；這是使用者 2026-11-13 改變的決定，取代 GitLab spec 的「標題列按鈕不帶數字」）、Git 歷史、需要注意（見「需要注意選單」，⌥⌘U 也能叫出）、Inspector 切換。系統標題文字隱藏；視窗標題仍是目前 Workspace 名稱，只用於「視窗」選單與 Mission Control。分割指令只放在選單列與窗格標題列，工具列不重複。標題列內的用量圓環膠囊放在 Tab 列與右側四顆按鈕之間（使用者 2026-12-26 決定）。Inspector 左側的細線從標題列下緣開始。
- **用量圓環膠囊**高 24pt、Tech Accent 12% 底、30% 細框、12pt 圓角。圓環距離左、上、下邊緣各 3pt，圓環到文字間隔 4pt，文字右側留 6pt。Claude 與 Codex 各自一個膠囊，Claude 在左、Codex 在右，相距 `Spacing.small`（8pt），間隔露出標題列底色。只有一家有內容時只佔一個膠囊的寬度。兩個膠囊共用一個工具列項目。使用者 2026-12-26 決定依標題列可用寬度選用放得下的最寬形式，Tab 數量不影響選擇。完整形式顯示全部時段，至少留 240pt 給 Tab 列。「只列最高用量」形式顯示最高百分比，例如 `42%`，至少留 160pt 給 Tab 列。再窄時只剩圓環，膠囊為 24pt 正圓。連圓環都放不下時，溢位選單仍可重新讀取用量。Focus Mode 移出該項目，離開時依當下的用量狀態恢復。使用者 2026-12-27 決定用 18pt 圓環與 2pt 線寬，正中央放 10pt 官方標誌。Claude 沿用品牌橘色，OpenAI 跟隨外觀的 `labelColor`。完整形式用 Data 字型（11pt）從短到長列出有資料的時段，各組先時段再百分比，組與組之間多留一格，例如 `5h 42%  7d 18%`、`7d 60%`。百分比用 `labelColor`，時段用 `secondaryLabelColor`。Codex 依紀錄的 `window_minutes` 命名，不足一天用小時，一天以上用天數，例如 `1d`、`7d`、`30d`。缺少分鐘數時依序當成 5 小時與每週。已重設的時段顯示 0%，圓環取套用重設規則後用量最高的時段。圓環未滿 50% 用 Tech Accent，50% 起用橘色、80% 起用紅色。資料過期時該膠囊整顆變淡，包含標誌、圓環、文字、底色與外框。Tooltip 與語音標籤只列有資料的時段，300 分鐘念「5 小時」，10080 分鐘念「每週」，其餘以小時或天數表示。內容包含供應商名稱、百分比、已重設、重設倒數、更新時間，以及「超過 10 分鐘沒有更新」的過期註記。Claude 的 statusline 被改掉時，接著提示「statusline 已被改掉，到設定頁重新接上」。尚未接上與等待資料時，Claude 圓環顯示軌道與標誌，語音標籤仍念出 Claude。完整與「只列最高用量」形式依狀態顯示 `啟用用量` 或 `—`，只剩圓環時保留原本的點擊動作。按任一用量膠囊重新讀取兩家資料，更新後保留鍵盤焦點。「顯示方式」選單的「重新讀取用量」在膠囊收起時仍可使用，兩家用量來源都關閉時停用。選單的「啟用 Claude 用量…」在設定有勾選 Claude，且尚未接上或目前由自己的 statusline 提供時可用，膠囊收起或曾按過「不要」時仍可使用相同的確認流程。沒有任何膠囊時移出工具列項目，有內容時插回 Tab 列與右側按鈕之間。每 30 秒讀取一次用量，膠囊收起或收進溢位選單時仍更新，主視窗關閉後停止。
- **Sidebar：** 內容左起點 20pt（列內容比 source list 的 16pt 再內縮 4pt，標題跟著對齊）；Workspace 清單的捲軸只在超出版面時顯示；每個 Workspace 一列 60pt（通知一行放不下、要換兩行時 74pt；一行放得下維持 60pt，Sidebar 拖寬拖窄時重新判斷）、兩行；選取列是自繪的卡片（`SidebarTableRowView`，選取的 Workspace 有 SSH 列時連 SSH 列一起包住，見下一段）：底色、細框與光暈見 Sidebar Row，10pt 圓角，離 Sidebar 左右邊緣 4pt、上下內縮 4pt（卡片高 52pt，相鄰兩列留 8pt），卡片內左右留白約 16pt、兩行文字上下置中；第一行為狀態欄位＋名稱＋狀態計數（見 Sidebar Row）＋⌘N，第二行為 branch／路徑（或 WAIT 時的通知摘要，可換行加高）＋右側數量欄。狀態欄位以 -4pt 外推，讓狀態字（而非色塊邊緣）與標題文字對齊。列上狀態取彙總，第二行是最新一筆提示，兩者可能不同級（例如 WAIT 色塊配上指令失敗的說明）。
- **快速跳轉面板：** Workspace 選單的「快速跳轉…」（⌘P）和 ⇧⌘O 一樣從視窗中央彈出，Sidebar 收起或開啟 Focus Mode 時也能使用。面板使用 macOS 選單材質、10pt 圓角、系統視窗陰影與系統反白色。上方搜尋框開啟即聚焦，下方依 Workspace、Tab、窗格、SSH 分組，名稱用 Text 字型，所屬 Workspace 用 Secondary Label，狀態沿用 Sidebar 的符號。輸入名稱時，開頭符合的結果先列出，再列出其他符合的結果；同一類別可分別出現在兩批結果中。空白時列出全部，目前 Workspace 排第一。↑↓ 移動選取，Return 或點一下跳轉，Esc 或點面板外回到原本的窗格。
- **Sidebar 群組列與 SSH 列：** Sidebar 依 Workspace 連結的 Project 分組，工作目錄可以在任何位置。一個成員也顯示群組列，拖曳該成員等於拖曳整組。多個成員時，成員只在組內重新排序。未連結的 Workspace 單獨顯示。任務 Workspace（工作目錄在 `<repo>.worktrees/` 裡）也收進它的專案群組、算在成員數裡，新任務排在群組最後；任務不佔 `⌘` 編號（列上不寫 `⌘N`，編號只給一般 Workspace，開任務、結束任務都不會推動其他 Workspace 的編號），上一個／下一個 Workspace 照文件順序仍會走到任務（使用者 2026-11-16 決定，取代 spec D3「任務不併入群組」）。群組、成員、SSH 三層要一眼分得出來，群組列的樣式參考 Orca 的專案列。群組列高 32pt、一行：`folder.fill` 資料夾圖示（11pt、`secondaryLabelColor`）從狀態欄左緣開始（和 Workspace 列狀態符號的左緣、`WORKSPACES` 標題同一條線），粗體（Text Emphasized）的 Project 名稱緊接在圖示後面，所以群組名稱在成員名稱的左邊（父層在左、子層在右）；右側由左到右是收合時的整組狀態、收合時的狀態計數、Data 字型的成員數（`5 個`）、列尾 chevron。狀態計數和 Workspace 列同一套規則（`StatusTally`，見 Sidebar Row），算的是全部成員的終端機，和成員數之間留 `Spacing.small`；展開時成員各自有計數，群組列不顯示；語音標籤寫「終端機 2 個輪到你、3 個執行中」，加上「終端機」和數 Workspace 的「N 個在等你」區分（使用者 2026-11-16 決定）。整組狀態是全部成員的彙總（`SessionStatus.summary`，WAIT 優先）：顯示最優先的一顆狀態符號，右側接全部成員終端機的計數（規則同 Workspace 列的狀態計數）；展開時成員各自有狀態，這裡不顯示也不留寬。名稱放不下時才截斷名稱尾端，圖示、狀態、成員數、chevron 不壓縮。群組列點一下只展開或收合，不切換 Workspace，不是選取列。收合時整組收起：成員和它們的 SSH 列都不顯示，選取中、WAIT、FAIL 的成員也一樣。群組之間不畫線，靠留白分開：群組列上方、群組最後一列（展開時是最後一個成員或它的最後一條 SSH 列，收合時是群組列本身）下方各留 10pt；兩組相鄰時只留一次（不疊成 20pt），清單第一列是群組列時上方不留。留白算在列高裡，由列框（`SidebarTableRowView`）把 cell 放在留白以外，cell 裡的內容和沒有留白的列相同，選取卡片也不包到留白。成員列沿用 60／74pt，名稱內縮 8pt、中段截斷。Workspace 底下的 SSH 列高 24pt、一行：狀態欄（照留 52pt 的寬，不放狀態符號）、連線圖示、Token 字型的 `SSH` 文字（一律 `secondaryLabelColor`，無框無底色）、名稱（Data 字型、頭部截斷）；`SSH` 與名稱比成員名稱再內縮 12pt（比未分組的名稱多 20pt）。連線圖示是 12pt 的 SF Symbol，在 `SSH` 前 4pt、和 `SSH` 垂直置中：連線中（含未保存的手打 ssh）是 `network`、`labelColor`；未連線是 `network.slash`、`secondaryLabelColor`，名稱也轉灰；遠端響鈴（連線中且狀態是 WAIT，讀 `status(of:)`）時圖示轉成 WAIT 的顏色，和 `StatusBadge` 同一個來源（終端機主題的黃色）。選取卡片包住選取的 Workspace 和它的 SSH 列：各列的列框各畫一段（上、中、下段），接起來是一張卡片，圓角只在整張卡片的上下兩端，段與段之間不畫橫線，焦點外框也照分段畫；沒有 SSH 列時是完整的一張；有 SSH 列時，卡片的下段貼齊最後一條 SSH 列的底。選取的 Workspace 在收合的群組裡時（`⌘` 數字、上一個／下一個 Workspace、`⇧⌘U`、通知、Inspector 卡片都不展開群組），卡片畫在群組列上（上下內縮 2pt），這只是畫面標示：表格沒有選取列，群組列仍然不是選取列，語音標籤加上「含目前的 Workspace」；這時 `↑`／`↓` 從群組列的位置移到上方或下方最近的 Workspace，`→` 展開群組、卡片回到該成員，`←` 不做事。換選取只更新受影響的列框，不重載表格。展開與收合不做動畫。
- **Tab 列：** 高 28pt，左右內距 8pt，Tab 之間 2pt。放得下時「＋」緊跟最後一個 Tab。空間不足時，名稱共用寬度上限，長名稱先從中間截斷，完整名稱留在 tooltip。名稱按鈕最窄 48pt，原本短於 48pt 的維持原寬。到下限仍放不下時水平捲動，選取中的 Tab 保持完整可見。
- **終端機區域：** 每個窗格是一張卡片：上方 32pt 窗格標題列（使用者 2026-11-22 比照 BridgeMind 從 24pt 加高；右側按鈕 24×24、圖示 12pt regular、中心相距 28pt，AI icon 14pt）＋下方終端機。卡片之間、卡片與終端機區域四邊都留 `PaneCard.gap` 8pt 間隙，間隙就是可拖曳的分隔，拖曳範圍再往兩側各多 3pt。Focus Mode 沒有標題列，不畫卡片：終端機滿版貼齊邊緣，窗格之間只留 1pt `separatorColor` 分隔線。
- **狀態列：** 高 24pt，左內距 8pt（加上狀態欄位自身 4pt 內距＝12pt 文字起點），右內距 12pt；左側狀態欄位＋終端機標題，右側 branch｜路徑｜「重新啟動已結束的終端機」（顯示條件見 Status Bar），區段之間以 12pt 高的細分隔線隔開。
- **Inspector：** 視窗窄到終端機區剩不到 480pt（扣掉 Sidebar 與 Inspector 最小寬度）時自動收起，不動使用者的開關，變寬後再打開；使用者自己按開關時照開，Focus Mode 期間不管（使用者 2026-11-21 決定）。四周 12pt 內距，目前 Workspace 的「待你處理」「待確認草稿」依序排在「AI 窗格」上方，前兩區各自有項目才顯示；沒有選取 Workspace 時三區都隱藏；卡片內距 8pt（精簡版面 4pt）。寬度窄於 260pt 時改用精簡版面（見 Inspector 分組卡片）。

**The Fixed Column Rule.** 狀態欄位固定寬 16pt；沒有終端機時保留寬度但隱藏，同一欄的名稱永遠上下對齊。例外：SSH 列的狀態欄照留 16pt 的寬但不放符號，連線狀態改用 `SSH` 前的圖示（`network`／`network.slash`）；群組列是標題，不佔狀態欄，資料夾圖示從狀態欄左緣開始，收合時的整組狀態放在右側。

## Elevation & Depth

外框的深度來自固定色盤的明暗層次與 1pt 細線。Sidebar 與 Inspector 都用 Chrome 的實色底，快速跳轉面板保留 macOS 選單材質，內容區使用終端機背景。

終端機區域的間隙底色比卡片背景暗一階（淺色外觀疊 6% 黑、深色外觀疊 50% 黑，預設底色會得到 `#0A0A0A`，自訂主題也採用相同比例），卡片再加 1pt 外框，靠底色差分出卡片。

**The Accent Glow Rule.** 使用者 2026-12-26 決定將卡片光暈限於多窗格時的作用中窗格卡片、Sidebar 選取卡片與 Inspector 作用中 AI 卡片。光暈使用 Tech Accent，無位移，並指定固定形狀（`shadowPath`），避免依卡片內容做離屏繪製。`shadowRadius` 約為設計稿 CSS blur 的一半。作用中窗格的半徑為 8pt、不透明度 20%，Sidebar 選取卡片為 8pt、12%，Inspector 作用中 AI 卡片為 6pt、14%。RUN、WAIT 狀態圓點以各自的狀態色畫光暈，半徑為 6～8pt。淺色外觀的卡片改畫 3pt、Tech Accent 12% 的實心外圈，狀態圓點改畫 2pt 淡色外圈。

這三類卡片的外框以候選色與實際背景混色後的結果計算對比，取第一個達到 3:1 的顏色，窗格以終端機主題背景為準。深色外觀依序試 55% 不透明度的 Tech Accent、不透明的 Tech Accent、白或黑。淺色外觀依序試不透明的 `#0E93B8`、不透明的 `#0B6E8A`、白或黑。最後一步取白與黑之中對背景反差較大的顏色，一定能達到 3:1，例如背景為 `#707070` 的中灰主題會用到這一步。白底窗格與 Sidebar 選取卡片可用 `#0E93B8`，Inspector 作用中 AI 卡片的灰底使用 `#0B6E8A`。

光暈與外圈畫在相鄰內容下方。窗格裝飾放在終端機區最底層。窗格光暈只出現在卡片外側。Sidebar 用一個完整形狀跨過選取卡片的各列接縫，畫在全部列框下方。Inspector 把裝飾放在工作台的欄位下層、捲動區之外。裝飾的畫布是卡片向外擴兩倍半徑後與可畫範圍的交集。光暈與外圈只能在視窗或不透明區塊邊界裁切，例如終端機區四邊、Sidebar 左右邊與 Inspector 面板邊緣，間隙或捲動區中間不能切出直邊。

Sidebar 選取卡片離捲動區上下緣的最短距離不到 16pt 時，半徑縮為該距離的一半。外圈寬度以該距離為上限，收合群組列的外圈再受列內上下留白限制。半徑或外圈寬度小於 2pt 時只畫外框。Inspector 卡片只有完整露出時才畫光暈或外圈。開啟「提高對比」時拿掉光暈與外圈，作用中窗格卡片與 Inspector 作用中 AI 卡片用依本規則選色的 2pt 外框，後者以它取代分組卡片的 `separatorColor` 外框。Sidebar 選取卡片沒有鍵盤焦點時維持 1pt、有鍵盤焦點時維持 2pt。Chrome 底色維持原色，細線改用系統的 `separatorColor`，由系統自動加強。

**The Native Depth Rule.** 不加漸層。自訂陰影只限 Accent Glow Rule 列的位置。

## Shapes

近乎直角的小圓角出現在有底色的元素上，例如 Tab 6pt（選取與滑過時才看得到）、Sidebar 選取卡片 10pt。標題列用量圓環膠囊用 12pt 圓角。其餘文字列無外框、無圓角容器。

圓角卡片分成三種：

- **終端機窗格卡片：** 8pt 圓角（`PaneCard.cornerRadius`），標題列負責上方兩角、終端機負責下方兩角，非作用中窗格的變暗覆蓋層也跟著圓角。Focus Mode 不做圓角。
- **Sidebar 選取卡片：** 10pt 圓角（`SidebarTableRowView.cornerRadius`），只有選取的 Workspace（連同它的 SSH 列，圓角只在整張卡片的上下兩端）或選取被收起來時的群組列有，其他列沒有底色與外框。
- **Inspector 分組卡片：** 8pt 圓角（`InspectorGroup.cornerRadius`），無彩淺灰底。作用中 AI 卡片沿用底色與 Text Emphasized 標題，細框與光暈依 The Neutral Container Rule。提高對比時，分組卡片加 1pt `separatorColor` 外框，作用中 AI 卡片則依 Accent Glow Rule 選色並畫 2pt 外框，不畫光暈或外圈。

**The Neutral Container Rule.** Inspector 的分組卡片底色是 `quaternaryLabelColor` 的一半濃度，屬於無彩的灰，跟選取中的 Tab、Sidebar 選取卡片同一類；它表示「這些資訊是一組」或「選取中」，不表示狀態，所以不違反 One Plate Rule。Inspector 作用中 AI 卡片可以加對背景至少 3:1 的細框與光暈（淺色外觀為外圈），細框依 Accent Glow Rule 選擇 Tech Accent 或備援色。Inspector 卡片都維持無彩底。Sidebar 除了選取卡片、內容區除了窗格卡片與我的單的留言卡片（比照 GitLab，使用者 2026-11-21 決定），都不用圓角容器。

## Components

### Status Column（招牌元件，`StatusBadge`）
終端機狀態列式的狀態欄位，Sidebar、Tab 列、狀態列、Inspector 共用同一個元件，狀態在全 App 長得一樣。
- **結構：** 只有一顆 SF Symbol（9pt semibold），16×16pt，符號左內距 4pt；不寫狀態字（使用者 2026-11-22 決定），狀態名稱在 tooltip 與所在列的語音。
- **符號：** WAIT `circle.fill`（黃）、RUN `circle.fill`（綠）、IDLE `circle`、EXIT `circle.slash`、FAIL `xmark.circle.fill`（紅）；子代理的 DONE `checkmark.circle`、STOP `stop.circle`。**例外：** RUN 和 WAIT 同一個符號，只靠顏色區分（使用者 2026-11-22 決定），色盲或暗螢幕可能不易分辨；tooltip 與語音仍說「執行中／輪到你」。
- **RUN 與 IDLE：** 終端機開著時，前景有指令在跑、或 AI CLI 主對話在忙是 RUN；Shell 停在提示字元（前景程序是 Shell 本身、不是 `-c` 執行指令）、或 AI CLI 主對話閒置是 IDLE。
- **Agent 狀態**（Inspector）：卡片的主對話狀態欄位與其他層一樣讀 `WorkspaceManager.status(of:)`，不另外推算（只有子代理在跑時可能是 IDLE，子代理樹裡仍看得到 RUN）；子代理只列 RUN／FAIL（`StatusIndicator`），沿用上面的符號與顏色。
- **WAIT：** 主題黃色的實心圓，不畫色塊、不閃爍（原本的黃色色塊與變成 WAIT 時閃一次，使用者 2026-11-22 決定拿掉）。語音名稱與 tooltip 是「輪到你」。
- **檢查符號**（`TaskCheckSummary`，任務列、Sidebar、合併 sheet 共用，畫法沿用只有符號的樣式，9pt semibold，**不畫色塊**）：進行中 `hourglass` 灰、通過 `checkmark.circle` 綠、失敗 `xmark.circle.fill` 紅（與 FAIL 同色）、未完成 `minus.circle` 灰。通過與失敗在檢查之後內容又變了（過期）時，符號改灰、短句加後綴「（過期）」。顏色在顯示它的 view 的外觀下取，符號之外一定有短句或語音名稱，不只靠顏色。
- **說明面板：** 「說明 › 狀態與數字說明…」開啟非強制回應的面板（`StatusLegendWindowController`），列出各狀態符號（說明前寫狀態名稱，例如「輪到你：…」）與數量的意思（子代理的 RUN／FAIL 與終端機共用同一套說明），並有一段「檢查」列出四類符號，最後獨立一行說明「（過期）」：過期是通過與失敗的修飾（符號改灰、短句加後綴），不是第五類。
- **顏色：** 依 Legible Text Rule 調整到 4.5:1。
- **光暈**依 Accent Glow Rule 加在 RUN、WAIT 狀態圓點上，淺色外觀改為外圈。其他狀態維持原來的樣式。
- **前景色覆寫**可用 `foregroundOverride` 配合容器的前景色。
- **輔助功能：** 元件本身不是無障礙元素，狀態的語音名稱併入所在列的 accessibility label；tooltip 為語音名稱。

### Subagent Count（`SubagentCountView`）
窗格標題列 AI icon 旁的子代理計數，只有文字「子代理 N」（Token 字型，N 是執行中的子代理數），0 個時隱藏。它不畫色塊，WAIT 時照樣顯示；點一下打開 Inspector 並把這個窗格設為作用中。

### Tab（tmux window list）
- **內容：** Data 字型的編號＋名稱，不是 RUN、IDLE 時加只有符號的狀態旗標；關閉鈕僅在選取或滑過時顯示（以透明度切換，不影響排版與鍵盤操作）。
- **預設：** 無底色，名稱 `labelColor`，編號 `secondaryLabelColor`。
- **滑過：** 用 Chrome 色表的「滑過」底色。
- **選取：** 用 Chrome 色表的「選取」底色，6pt 圓角、2pt Tech Accent 底線，文字維持 `labelColor`，名稱改 600 字重。

### Sidebar Row（prompt 式列）
- **第一行：** 狀態欄位、名稱（選取或 WAIT 時 600）、狀態計數、⌘N 快捷鍵（Data）。
- **狀態計數：** 狀態欄位只顯示彙總後最優先的一個（例如 1 RUN＋2 WAIT 只看得到 WAIT），所以 ⌘N 前面另外列出 WAIT、FAIL、RUN 各有幾個（黃 `● 2`、綠 `● 1`）：符號與顏色和狀態欄位同一套（`StatusColors`），數字用 Data 字型，和 ⌘N 之間留 `Spacing.small`；數量是 0 的狀態不列，IDLE、EXIT 不算；三種加起來只有 1 個時狀態欄位已經說清楚，整組不顯示。規則只有一個定義（`StatusTally`），tooltip 與 accessibility label 寫「2 個輪到你、1 個執行中」。第二行的數量欄維持原樣（使用者 2026-11-16 決定）。名稱至少留 80pt（名稱本身更短時以名稱為準，`StatusTallyView.minimumNameWidth`），放不下時計數先收起來、不擠名稱（例如 Sidebar 最窄 220pt、名稱又長的列），語音照樣念出計數；判斷只看各欄位要的寬度，收起後重新排版不會來回切換。收合的群組列用同一套規則，見 Layout 的群組列。
- **第二行：** branch／路徑（Data，`secondaryLabelColor`）或 WAIT 通知摘要（Text，`labelColor`）；右側數量欄。Workspace 有兩個以上窗格（跨 Tab 合計）時，摘要前面加「窗格名稱 · 」（`WorkspaceManager.attentionLine(in:)`，名稱與 Inspector 卡片同一個來源 `paneName(of:)`，拿掉 AI CLI 的狀態符號），被放大窗格蓋住的窗格在等時也分得出是哪一個；只有一個窗格時不加。同一個 Workspace 有同名窗格（例如兩個都叫 zsh）時，依 Tab 與版面順序加編號（「zsh 2 · 」）。
- **數量欄：** `還開著/全部`（還開著＝程序活著，RUN 或 IDLE 都算）；全部開著時只顯示總數（`2`），否則顯示 `1/2`。格式只有一個定義（`RunningCount`），只顯示在 Sidebar，不在別處自己拼字串。有 tooltip「還開著／全部終端機」，並寫入該列的 accessibility label。
- **檢查狀態：** 任務 Workspace 的第二行在任務那一層時，依序是「前段文字（任務狀態＋與任務列相同的短句，例如 `任務 · 審閱中 · 測試失敗`，短句用類別顏色）→ 檢查符號 → 終端機數量」：前段文字太長時在前段裡結尾截斷，符號**不壓縮**、和數量之間留 `Spacing.small`。符號不像任務列那樣放在短句前面，是為了比照提示層、讓 220pt 的 Sidebar 也看得到結果；完整短句寫進 tooltip（文字與符號都有）與語音名稱。第二行在提示那一層（例如 WAIT 的「回答完成」）時，畫面上不寫短句，只放同一個不壓縮的檢查符號；提示層不顯示數量，所以符號在第二行的最尾端，短句只在 tooltip 與語音名稱，WAIT 期間也看得到結果。只顯示進行中、通過、失敗三類；未完成與過期不上 Sidebar。
- **選取：** 用 Chrome 色表的「選取」底色、1pt 細框及 Accent Glow Rule 的光暈（淺色外觀為外圈）。細框對所在背景至少 3:1，依 Accent Glow Rule 選擇 Tech Accent 或備援色。文字顏色不反白，Sidebar 取得鍵盤焦點時細框從 1pt 加粗為 2pt，深色與淺色外觀相同（使用者 2026-12-26 決定）。

### Pane Card（終端機窗格，`TerminalAreaView`）
- **結構：** 窗格標題列（`PaneHeaderView`，32pt）在上、終端機在下，拼成一張 8pt 圓角卡片；窗格標題列與已結束窗格的佔位畫面跟隨終端機背景。Ghostty 未自訂背景或主題時，深色外觀使用 `#141414`，淺色外觀使用淡灰底 `#ECEEF1`。
- **名稱：** Data 字型（11pt SF Mono）、`secondaryLabelColor`（使用者 2026-11-22 比照 BridgeMind 決定）；作用中窗格的名稱加粗（semibold，`Typography.dataEmphasized`），其他和後面的目錄同樣式。
- **外框：** 每張卡片都有 1pt `separatorColor` 外框，圓角與卡片一致，蓋在終端機與變暗覆蓋層上面。
- **作用中窗格：** 有兩個以上窗格時，作用中那張用 1pt 外框（提高對比時為 2pt），對終端機主題背景至少 3:1，依 Accent Glow Rule 選擇 Tech Accent 或備援色。由終端機主題背景的明暗決定採用深色或淺色外觀的候選順序。卡片加上 Accent Glow Rule 的光暈（淺色外觀為外圈），非作用中的終端機蓋上 Ghostty `unfocused-split-opacity` 的半透明顏色；只有一個窗格時不強調。
- **外觀：** 整個終端機區域的淺色／深色跟著卡片背景的亮度，不跟系統外觀；深色主題配淺色系統時，標題列文字才看得清楚。
- **Focus Mode：** 不畫卡片，沒有圓角與間隙，終端機滿版，窗格之間是 1pt 分隔線。多窗格時，作用中窗格保留 2pt 外框，依 Accent Glow Rule 按終端機主題背景的明暗選擇深色或淺色候選順序，外框對背景至少 3:1，不畫光暈或外圈。
- **標題列動作：** 右側由左至右是更多（…）、放大（tooltip「放大窗格｜還原窗格（⇧⌘↩）」）、分割（SF Symbol `rectangle.righthalf.inset.filled`，語音名稱「向右分割」；不用 `+`，因為 `+` 已經代表新增 Workspace 與 Tab）、關閉（tooltip「關閉窗格（⌘W）」）。
- **已結束的窗格：** 終端機區換成說明（`SessionPlaceholderView`），標題 12pt Text Emphasized，不另開字級；按鈕「重新啟動這個終端機」。

### 檔案窗格

- 檔案窗格在 Tab 的所有終端機右側，初始各佔一半寬。分隔線沿用窗格間隙與拖曳比例，作用中的細框與光暈沿用 Accent Glow Rule。
- 32pt 標題列由左至右放檔案圖示、名稱、縮寫目錄、Markdown 的「預覽／原始碼」切換、用預設 App 開啟、放大和關閉。名稱與目錄提供完整路徑提示，空間不足時先縮目錄，再縮名稱。
- 預覽採閱讀字級，圖片以文字連結呈現。原始碼採等寬字與行號，長行可換行。超過 4,096 個 UTF-16 字碼單元的單行保留原文和行號，省略該行的語法上色。讀取狀態顯示在標題列下方。
- ⇧⌘↩ 放大作用中窗格，再按一次還原。Focus Mode 收起圓角、光暈與間隙，檔案窗格保留標題列。

### Status Bar（分段狀態列）
左側是狀態欄位＋終端機標題（Text）＋縮放提示。右側依序是 branch 群組（符號＋Data）｜路徑（Data，中段截斷，tooltip 為完整路徑）｜「重新啟動已結束的終端機」（Tech Accent 文字，只在目前 Workspace 有已結束的終端機時出現）。區段以 `Rule.vertical` 分隔。Claude 與 Codex 用量顯示在標題列的用量圓環膠囊。

### Inspector 分組卡片（`InspectorGroupView`）
- **結構：** 只有圓角卡片與內距（一般 8pt），不帶標題；需要標題時由外層區段放在卡片外（例如「AI 窗格」）。本身不是 accessibility 元素，由裝它的 View 決定怎麼念（`AgentPaneCardView` 整張是一個按鈕）。
- **高度：** 卡片跟內容一樣高，本身不捲動；放不下時由外層區段（例如「AI 窗格」）整體捲動，不撐高視窗。
- **精簡版面（Inspector 窄於 260pt）：** 內距 4pt、狀態欄位只有符號、子代理經過時間移到 tooltip、樹狀縮排變小；回答摘要仍是最多 3 行。

### 需要注意選單

標題列鈴鐺與 ⌥⌘U 都會打開同一份清單，涵蓋所有 Workspace。各段有項目才顯示，段落標題附上筆數。

1. **新的**列出尚未看過的提示。
2. **看過、仍在等你**列出已看過提示且仍在等待的終端機。
3. **任務**每筆第一行顯示「Workspace · 任務名稱」，第二行顯示「檢查失敗：檢查名稱」或「等你審閱」。同一任務有兩種情況時優先顯示檢查失敗。點失敗的檢查會切換 Workspace，並開啟任務審閱的檢查區。點等你審閱的任務會切到該任務的終端機。
4. **讀不到狀態**每筆第一行顯示「Workspace · 終端機」，第二行顯示讀不到的原因。點一筆會切換到對應窗格並交出焦點。

任一段有項目時，鈴鐺轉為強調色。「新的」「任務」或「讀不到狀態」有項目時使用 `bell.badge`。鈴鐺上的標記只有圖示，筆數顯示在選單的段落標題。

### Inspector AI 工作台
「AI 窗格」區段（`AgentWorkbenchView`）：目前 Workspace 每個 Claude Code／Codex 窗格一張卡片（`AgentPaneCardView`）；一般 shell 窗格與其他 Workspace 的窗格不列。
- **待你處理：** 列出目前 Workspace 裡 claude 仍在等你（`agentWaiting`）的窗格、有失敗提示的窗格，以及工作中或審閱中任務尚未過期的失敗檢查。點窗格列就切到該窗格；點檢查列進入任務審閱，捲到任務簡報的檢查區，審閱區太窄時改用 popover 顯示檢查結果。
- **待確認草稿：** 只列目前 Workspace 對應專案中已有草稿可套用的單；點一列會打開「我的單」並選取該單。
- **區段：** 卡片外的 Section Header「AI 窗格」，右側是各狀態的窗格數：狀態符號（`StatusBadge`）加數字（Data），依 WAIT、FAIL、RUN、IDLE 排列，數量為 0 的不顯示；整組一個 tooltip 與語音說明（「3 個 AI 窗格：1 個在等你、1 個執行中、1 個閒置」）；標題與卡片內文字從同一條線開始。卡片預設收合，間距 4pt；點區段標題右側的箭頭會一起展開，間距改為 12pt，才顯示最後回答與子代理。點窗格標題列的「子代理 N」也會一起展開；展開狀態不儲存。卡片沿用分組卡片的圓角、底色與內距。區段跟內容一樣高，下方留白；卡片多時整個區段在 Inspector 內捲動，不撐高視窗。
- **順序與更新：** 照 Tab 順序（同一 Tab 內照窗格版面順序）固定排列，狀態變化時不跳動。卡片依終端機保留，每秒更新、組成不變時只換內容不重建，畫面不閃爍；窗格關閉或 AI CLI 結束時，下一次更新就移除那張卡片。作用中窗格改變時（切 Tab、切窗格、點窗格標題列的「子代理 N」）把它的卡片捲到可見範圍；沒變時保留使用者自己捲到的位置。
- **第一行：** AI icon（12pt，tint 同窗格標題列）＋標題（拿掉 AI CLI 加在前面的狀態符號；作用中 Text Emphasized，其他 Text）＋右側狀態欄位（只有符號）。
- **第二行：** `Tab N · 說明`，一行、結尾截斷，tooltip 為完整文字。說明依序取第一個成立的：有提示時寫提示摘要（「回答完成」只寫這四個字，展開時回答在下一行）；claude 仍在等你時寫「在等你：…」，兩者都是 `labelColor`；讀得到狀態時寫「N 前有動作／閒置 N／剛剛有動作」（`secondaryLabelColor`）；都沒有時只寫 `Tab N`。
- **最後回答：** Text、`labelColor`，最多 3 行、結尾截斷，tooltip 為完整預覽；沒有回答時整段隱藏。第二行與回答都跟標題文字對齊，icon 像懸掛標點。
- **子代理：** 以分隔線隔開，L2 小標「子代理」＋右側「N 執行中/M」（M 含已完成、停止）。只列 RUN 與 FAIL，執行中在前、失敗的由新到舊；每列一個 1pt `separatorColor` 樹狀分支（最後一列 └），狀態欄位＋名稱＋右側經過時間，執行中的第二行是目前動作、失敗的是原因。沒有 RUN 也沒有 FAIL 時整段不顯示。每列的 tooltip 與語音名稱是「名稱，狀態，經過時間」，已結束的再加「HH:mm 結束」。
- **特殊狀態：** 讀不到狀態時，收合卡片在第二行寫「讀不到狀態」（有其他提示時優先顯示提示）；展開後在下方用一行灰字「讀不到 Claude Code 的狀態。」（依 CLI 換名稱）；Workspace 沒有 AI 窗格時區段標題右側不顯示數量，只有一行灰字「沒有 Claude Code 或 Codex 窗格。」；沒有選取 Workspace 時整個區段隱藏。
- **點選與 VoiceOver：** 整張卡片可點，tooltip「切換到這個終端機」，結果與 ⇧⌘U、需要注意清單、系統通知相同（共用 `reveal`）。每張卡片是一個按鈕，語音名稱依序是 AI CLI 名稱、標題、`Tab N`、狀態、第二行說明、展開時的最後回答；作用中那張念成已選取。子代理清單維持獨立的 list，可逐列念出。

### 說明面板與設定視窗的提示
- **說明面板**（說明 › 狀態與數字說明…，`StatusLegendWindowController`）：非強制回應的小面板，分「終端機」「檢查」「數字」三段（「檢查」列出四類符號，過期是修飾不是第五類，另起一行說明），用真的 `StatusBadge` 畫，內容由 `SessionStatus.allCases` 與 `StatusIndicator` 產生，新增狀態時不會漏。「說明」選單只放這一個項目。
- **設定視窗的說明文字：** 每組下面只放一兩句白話（外觀「外框和終端機一起換。」、用量「在標題列顯示 5 小時與每週用量。」、長指令「背景的指令跑很久，結束時提醒你。」、系統通知勾選框「顯示系統通知」下方寫「Splex 在背景時提醒終端機待辦和新留言。單據指派給你時，前景和背景都會提醒。」），技術細節（statusline、`~/.codex/sessions`、shell integration、Ghostty 設定）放在那句的 tooltip（使用者 2026-11-21 決定）。
- **我的單：** 「為新指派和相關留言自動擬稿」預設關閉，下方寫「將單據與近期留言交給 Claude Code 或 Codex 擬稿。確認後才送出。」
- **設定視窗的用量提示：** 「標題列用量」選項下固定一行說明，勾選 Claude 時再依狀態顯示一行與按鈕：沒有偵測到 Claude Code（`~/.claude` 不存在）、已接上（「中斷連接」；還沒資料時說明 claude 下一次回應後就會出現）、statusline 已被改掉（「重新接上」）、目前由你自己的 statusline 提供（可選「接上 Claude Code」）、還沒接上（「還沒接上 Claude Code。」＋「接上 Claude Code」，按鈕 tooltip 說明會設定 statusline）。Codex 沒有紀錄時另寫一行「還沒有 Codex 的用量紀錄。」，路徑放 tooltip。

### 任務列與審閱畫面（職責分工）
- **任務列**（內容區頂端）：任務走到哪、下一步做什麼、生命週期動作。進行中是「審閱變更」；審閱中是「繼續修改」＋「合併…」；清理未完成是「重試清理」；⋯ 選單放「丟棄任務…」「只移除紀錄…」。有未貼上的意見時顯示「意見 N」。Focus Mode 只收終端機外框，審閱中任務列保留。`branch ← 基底 · {agent}` 的最後一段是任務的 agent（claude 或 codex），中段截斷，`· {agent}` 保得住。
- **檢查短句**：直接接在任務狀態字後面，寫成「符號＋短句」（例如 `審閱中 ·` 後面接失敗符號 `xmark.circle.fill` 與「測試失敗」），不另加分隔線、不能點擊，細節看 tooltip。名稱在短句裡最多 12 字（中段截斷，完整名稱在 tooltip）。窄視窗時壓縮優先度是：下一步、錯誤訊息、`branch ← 基底 · {agent}`、檢查短句、任務名稱，狀態字、檢查符號與按鈕不壓縮。任務列不放執行或停止檢查。「意見 N」只算程式碼意見。
- **審閱畫面**：只負責內容——摘要、並排切換、意見 (N)、「貼到 {agent}」（⌘↩；選單的標題固定為中性的「貼上審閱意見」）、重新整理（⌘R）、檔案清單與 diff。不放任何生命週期動作；離開審閱不丟意見。
- 任務審閱沿用 Git 歷史的深色底色。摘要列、搜尋欄外圍與簡報面板是 `#0A0A0A`，逐檔清單、全部變更清單與 diff 是 `#141414`。
- **簡報面板**（`TaskBriefPanel`，審閱畫面右欄，寬 320pt，可收合）：沒有標題，三段用 Subsection Title——任務描述（原文）、驗收條件（沒有時整段隱藏；勾選框清單，右側 `k/N`）、檢查（右側摘要 `k/N 通過`／`檢查中`，過期加「（過期）」，加「執行檢查／停止檢查」）。Project 沒有檢查時只有標題與「編輯檢查…」。每個步驟一列：符號、名稱、右側耗時（`skipped` 寫「略過」，`pending` 留白、名稱轉灰但維持可讀對比）。失敗或逾時的步驟預設展開：指令與結束碼（被訊號結束寫訊號名稱）、輸出尾段（Data 字型、可捲動、最高 150pt）、勾選框「貼到 {agent} 時附上這段」、「完整輸出…」（用系統預設 App 開 log，沒有 log 時停用）；結束碼 127 加一行找不到指令的提示。檢查改了檔案時，步驟清單下方列出至多 5 個路徑（其餘寫「等 N 個」）與一行「合併時會一起帶入；不需要的話加進 .gitignore」。面板正常狀態不顯示說明行，也不放生命週期動作。
- **簡報面板的顯示與收起**：「顯示方式 › 顯示／隱藏簡報」（⌃⌘B）切換，同一次 App 執行期間記住；「任務 › 執行／停止檢查」是 ⌥⌘K。審閱畫面寬度小於 681pt 時面板自動收起（維持 640pt 最小視窗），不是被裁切；選單開關的狀態不變。

### Workspace 設定（`WorkspaceSettingsSheet`）

- 一般 Workspace 勾選「關聯 Project」時，若輸入的既有目錄超出原 Project 的根目錄與任務 worktree 範圍，在 Project 區塊顯示原 Project 名稱與根目錄、改關聯勾選框，以及終端機目錄與環境變數的說明。家目錄顯示為 `~`，長路徑在欄位寬度內換行，表單右側留 20pt，深色與淺色使用系統文字色。任務的 Workspace 沿用原有畫面。
- 首次勾選「關聯 Project」時，先按工作目錄的路徑找根目錄完全相同的 Project，再解開符號連結查找。找不到時，以目前輸入的路徑和資料夾名稱建議新 Project。
- 打字、貼上、選取目錄或重新勾選後立即更新對象與提醒。改關聯對象為涵蓋新目錄且根目錄最長的既有 Project，找不到時以新目錄與資料夾名稱建議新 Project。這次才改到範圍外時預設勾選，開啟時已在範圍外且目錄未改時預設不勾選，手動切換後沿用該選擇。名稱、環境變數與「也被誰使用」隨儲存對象切換，欄位輸入按對象個別保留到關閉設定為止。
- 按下儲存時重新核對對象。對象相同時只把 Project 欄位寫入畫面上顯示的 Project。對象不同時保留設定畫面，切換欄位並顯示「要關聯的 Project 已變動，欄位已更新，請確認後再儲存。」這次不寫入任何設定。

### Worktree 初始化（`WorktreeSetupSheet`）

- 從「任務 › Worktree 初始化…」或新任務表單的「編輯檢查…」旁開啟，編輯對應 repository 的專案設定。
- 沿用專案檢查 sheet 的 20pt 內距、10pt 垂直間距、520pt 輸入寬度、等寬資料字型與右下角的取消／儲存按鈕。連結清單、複製清單各用一行一個路徑的多行欄位。指令選填，逾時以秒為單位。
- 儲存驗證失敗時保留輸入，紅字提示指出有問題的清單與列，並選取該行。建立任務時的初始化錯誤由新任務表單顯示。

### Git 歷史（`GitHistoryViewController`）
唯讀的 commit 歷史，排成三張跟終端機窗格同樣子的卡片（`GitPaneCard`），不用 Fork 式的版型（使用者 2026-11-22 決定）。卡片之間的畫面底色在深色外觀是 `#0A0A0A`，淺色是 `windowBackgroundColor`。
- **卡片：** 32pt 標題列（`PaneHeaderView.height`），標題是 Data Emphasized 的灰色等寬字（`commit <短 SHA>`；日誌卡片沒有標題字，標題列就是輸入框）；8pt 圓角、1pt `separatorColor` 外框；卡片之間與邊緣留 `PaneCard.gap` 8pt。卡片、diff、檔案清單與分支面板的底色在深色外觀是 `#141414`，淺色是 `textBackgroundColor`。diff 的增刪底色與語法上色跟隨系統外觀。標題列按鈕是 24×24 的純圖示（12pt regular）或 11pt 文字按鈕。
- **排列：** 左邊 `git log`（偏好 440pt，優先權低於 Sidebar 的保持優先權，視窗窄時先縮；拖曳中間的 8pt 間隙調整，最小 240pt）；右上 `commit`，高度跟著內容；右下是「變更／檔案樹」。⌥⌘B 收合日誌卡片，收合按鈕放在 commit 卡片標題列的最左邊，收合後仍看得到。
- **git log 卡片：** 標題列只有輸入框（見「標題列輸入框」）與重新整理（⌘R）。每筆 commit 一行 26pt：分支圖、短 SHA（灰）、第一個 ref（Data 字型、連結色，本機分支 `⎇ name`、遠端 `origin/name`、tag `tag: name`，可以點；其餘寫灰色 `+N`，完整清單在 tooltip 與 commit 卡片，標題才有空間）、標題（conventional commit 前綴粗體）、作者（80pt 固定欄寬、每列上下對齊，整列放不下才縮；Data 字型灰字，太長截尾，tooltip 有完整名字與 email）、24 小時制時間（`23:12`）。日期分組是 24pt 列、11pt 粗體灰字。分支圖第一條線用強調色，支線輪流用 teal、purple、pink、orange、indigo、brown、cyan，避開黃綠紅（使用者 2026-11-22 決定支線要有顏色）。
- **commit 卡片：** 標題寫 `commit <短 SHA>`，標題列右側是「複製 hash」（複製後短暫改成「已複製」）、「翻譯」（連結色）、回到終端機（Esc）。內容是標題、一行狀態列式資訊（作者 │ 時間 │ parent │ refs │ N 個檔案，Data 字型、12pt 細分隔線；email 在作者的 tooltip），以及內文。不放作者頭像。
- **變更卡片：** 標題列左邊是「變更 N／檔案樹」分頁（同 Tab 樣式），右邊是「逐檔／全部」文字切換（選取中粗體加底線）與並排／單欄圖示按鈕（選取中 `labelColor`、另一個 `tertiaryLabelColor`），不用系統分段控制；審閱畫面共用同一組。檔案清單是狀態字母＋等寬檔名，資料夾寫灰色的「名稱/」，不放檔案類型圖示。
- **標題列輸入框**（`GitRefField`＋`GitBranchPicker`，使用者 2026-11-24 決定）：平時只寫目前檢視的分支（Data 字型、連結色，`⎇ main`，不畫框線；檢視單獨的 commit 時寫 `commit <短 SHA>`），repo 路徑在 tooltip。點一下、日誌有焦點時按 `b`、⌘F 變成輸入框（放大鏡＋「分支或 commit 編號」），清單展開在標題列下方、蓋住日誌上半部，不用浮出面板：輸入框一直保有焦點，也避開外接 1x 螢幕上浮出元件的問題；清單從不取得焦點。日誌欄收合時先展開。↑↓ 選擇、↵ 跳過去、Esc 取消並恢復顯示目前分支，失去焦點也關閉；點 commit 上的 ref 仍可直接切換（HEAD 所在分支等於回到 HEAD）。
- **搜尋清單：** 分「Commit」「目前」「最近檢視」「本機分支」「遠端分支」，不分大小寫、符合的字加粗，分支右側寫「正在檢視」或最後 commit 的相對時間，commit 寫短 SHA、標題與作者。打了 4 碼以上的十六進位才找 commit，撞號時全部列出；查詢中按 ↵ 會等結果回來再跳。打字後不列「最近檢視」；最近檢視每個 repo 記 5 個、HEAD 與單獨的 commit 不記，它只是捷徑，列在裡面的分支仍留在原本的區段與位置。都不符合時寫「找不到符合的分支或 commit」。回到 HEAD 選第一列「HEAD · main」。底部固定寫「只切換檢視，不會 checkout」與 `↑↓ 選擇 · ↵ 檢視 · esc`，放不下時先截按鍵提示。
- **跳到 commit：** 在目前檢視的歷史裡就留在原本的分支選取，並捲到日誌最上面（下面內容不夠時捲到底），還沒載入就往下讀到找到為止，標題列寫「正在找 <短 SHA>…（Esc 取消）」；不在就切到包含它的分支（HEAD、本機、遠端的順序）；沒有分支包含就從它自己往回檢視。

### 我的單檢視（`GitLabViewController`）
- **位置與層級：** 掛在內容區 column 層，連任務列一起蓋住，整個視窗共用一個開關（不是每個 Workspace 各自開），切換 Workspace 時保持開著，Sidebar 照常可用。開著時底下的終端機外框、Git 歷史、審閱一律隱藏，各自的狀態不動，關掉就依原狀態顯示。深色底色是 `#141414`，淺色是 `windowBackgroundColor`，不用卡片包住（內容區不用圓角卡片）。
- **工具列**（36pt）：左邊用 16pt 的官方標誌表示來源（GitLab 是官方三色狐狸 `#E24329`／`#FC6D26`／`#FCA326`，圖檔本身帶色；GitHub 的官方標誌是單色 template 圖、用 `secondaryLabelColor`；tooltip 與語音名稱是「GitHub」／「GitLab」），隔 8pt 接摘要（`secondaryLabelColor`，張數、時間、`#編號` 用 Data 字型，說明文字與專案名稱用 Text）：GitHub 專案是 GitHub 標誌加「Splex · Issue 2 · 00:41 更新」，GitLab 專案是 GitLab 標誌加「api-v2 · Task 7 · 00:41 更新」；範圍對不到時 Section Header 寫「我的單」（中文不大寫）、摘要留白；範圍判斷超過 300ms 才顯示「我的單」加「讀取中…」，專案資料讀取中寫「Splex · 讀取中…」。專案名稱取篩選後第一張單的 `projectPath` 最後一段，沒有單時取 origin 路徑的最後一段；張數只算篩選後的單，全部 0 張時只寫專案名稱與更新時間。右邊是和 Git 歷史共用的 `ContentHeaderButtons`：兩顆無框的 `secondaryLabelColor` 圖示，`arrow.clockwise`（tooltip「重新整理（⌘R）」，目前篩選需要的清單都在讀取時才停用）與 `xmark`（tooltip「關閉（Esc）」）；Git 歷史的 `xmark` tooltip 是「回到終端機（Esc）」。我的單寫「關閉」，因為關掉後回到的可能是審閱或 Git 歷史。清單只顯示目前 Workspace 的 git origin 對得上的單，來源是 GitHub 或設定的 GitLab。
- **左右分欄**（`NSSplitView`，`autosaveName` 為 `SplexGitLabSplit`）：左欄清單預設 340pt、範圍 260～480pt，右欄詳細內容最小 320pt。空間不足時先保住清單，詳細內容可以更窄。
- **清單篩選：** 搜尋框下方是三段控制項，無障礙名稱為「我的單篩選」。「全部」是預設，包含目前專案所有開著和最近 30 天關閉的單；「指派給我」只列相關清單內指派給登入帳號的單；「與我有關」維持相關清單的專案範圍，包含我開的、指派給我的單，GitHub 也含我訂閱的單。相同 ID 以相關清單的資料顯示。「顯示方式 › 我的單」的三項同步打勾，清單開著才可按。篩選寫入 UserDefaults `SplexIssueListFilter`，所有專案及來源共用。點通知或 Inspector 草稿時，如果目標被「指派給我」篩掉，會切到並記住「與我有關」。未讀選單切換專案時保留篩選。
- **清單列：** 兩層：類型段（Section Header 樣式，`TASK`、`ISSUE`，右側 Data 字型的張數；其他類型依名稱排在後面，0 張的段不顯示；GitHub 的單一律歸 `ISSUE`）→ 單，沒有專案列，單不縮排。段標題是 group row：28pt 的灰底橫條（`InspectorGroup.fill`，6pt 圓角，不用彩色），和選取列同寬，第二段起橫條上方留 12pt 段落間距；不吸在上緣（吸住時系統會加橫幅與底線，和其他段標題不一致）。段標題的張數和單的相對時間右緣對齊。段內先列開著的單、再列已關閉的單（最近 30 天內關閉），各自依更新時間新到舊；段標題的張數只算開著的單。單的每列先顯示標題（Text，最多 2 行、結尾截斷，tooltip 是完整標題），下面是 Data 字型的 `#編號` 與新動態標記，右側是相對時間；已關閉的單標題改 `secondaryLabelColor`；專案名稱在標題列，語音名稱仍念完整的 `專案#編號`。方向鍵跳過段標題與「已關閉」子標題。選取列沿用 Git 歷史清單的無彩灰底（`isEmphasized = false`），不畫卡片。選取只在目前專案的單裡：範圍換到另一個專案時選新清單的第一張（不算已讀）。
- **已關閉子標題：** 每段的已關閉單收在開著的單下面一條子標題「已關閉 N」（26pt，不可選取，不是 group row、沒有灰底橫條）：左側 chevron（收合 `chevron.right`、展開 `chevron.down`，`secondaryLabelColor`，固定 10pt 寬，切換時文字不跳），「已關閉」Text＋`secondaryLabelColor`，N 是該段已關閉張數（Data 字型）；左緣和單的 `#編號` 對齊。點子標題只展開／收合那一段，各類型段各自收合、預設收合（UserDefaults `SplexIssueClosedCollapsedByKind`，依類型名稱記錄，兩個來源的同名類型共用；沒有該段紀錄時沿用舊的全域值 `SplexIssueClosedCollapsed`）。選單「顯示方式 › 我的單 › 顯示已關閉的單」（無快捷鍵，清單開著才可按）一次切換所有有已關閉單的段：全部展開時打勾；有任何一段收合時按下全部展開，否則全部收合。收合時已關閉的單不在列表裡；收合當下若選的是該段的已關閉單，改選第一張開著的單（不算已讀）。收合時裡面有新動態，子標題右側（和單的相對時間同一條右緣）加提示：有未讀留言時是紅圈寫留言總數＋「則未讀留言」，否則是藍色新動態點＋「N 張有新動態」，文字 Text Emphasized、`labelColor`，語音名稱加同一句；紅圈與藍點只顯示一種。展開後不顯示（由每張單自己的點表示），也不自動展開。
- **搜尋框：** 清單欄最上方、段標題之上一個 `NSSearchField`（small，placeholder「搜尋標題、編號或標籤」，左右和段標題橫條對齊），即打即篩。比對標題、`#編號`（不帶 `#` 的數字也行）與標籤，不分大小寫、去前後空白，多個以空白分隔的關鍵字要全部符合；開著與已關閉的單都比對，不受收合狀態影響。有搜尋文字時「已關閉」子標題一律展開（不改存的狀態），這時點子標題不做事、選單「顯示已關閉的單」停用，清空後恢復。段標題張數與「已關閉 N」都是篩選後的數字；結果完整且一張都不符合時清單位置寫「沒有符合「關鍵字」的單。」（Text，`secondaryLabelColor`），詳細內容留白。原選取被篩掉時改選篩選後第一張開著的單（沒有就第一張已關閉，不算已讀）。換範圍（切 Workspace 或專案）時清空。清單開著時 ⌘F 把焦點移到搜尋框（終端機的「尋找…」在清單開著時改由清單接，清單關著時不變）；搜尋框裡 Esc 有文字先清空、沒文字才關閉清單，↓ 把焦點移到清單。
- **分 repo 未讀選單**（`IssueUnreadMenu`，內容由 `IssueUnreadMenuPlan` 決定）：標題列「我的單」按鈕按下一律彈出（滑鼠點在游標處；鍵盤、VoiceOver 或選單列「有未讀的專案…」叫出時貼在內容區右上角）。由上到下：「打開我的單」／「關閉我的單」、分隔線、小標「有未讀的專案」（沒有時一行停用的「沒有未讀」）、每個有未讀的 repo 一項、分隔線、「全部標為已讀」（沒有未讀時停用）。repo 項目兩行：粗體 repo 名稱（路徑最後一段，和別的 repo 撞名時寫完整路徑）＋「新單 N · 未讀留言 M」（macOS 13 的選單項目沒有系統徽章，數字用文字寫），第二行 `secondaryLabelColor` 寫「GitLab · 對到的 Workspace 名稱（多個用「、」分隔）」、「判斷中…」或「沒有對應的本機 Workspace，在瀏覽器開啟」；tooltip 是完整路徑。數字和紅圈同一個算法（新單＋未讀留言，不含「只是有更新」），各 repo 加總等於紅圈；依最近動態新到舊。repo 依來源＋路徑（不分大小寫）分組。**對應 Workspace**：每個 Workspace 用和清單相同的位置（選取 Tab 的作用中窗格目錄，`issueLocation(for:)`）判斷 origin；作用中窗格是 SSH 的不對應。選單只用範圍快取同步建好（不等 git、不會連按疊出兩個）；沒有快取的 Workspace 按下時在背景判斷，項目先寫「判斷中…」，點了才等判斷完（每個目錄 5 秒逾時）再決定。這取代舊 spec 5.5「清單關著時不執行任何程式」：按下標題列按鈕是使用者的動作，會判斷各 Workspace。**點 repo**：選取中的 Workspace 對得上就留在原地，否則 Sidebar 順序第一個非任務 Workspace（免得跳進審閱中的任務），都是任務才選任務；切過去後打開清單，不算已讀。沒有對應（或目標 Workspace 已關掉、判斷失敗）時在瀏覽器開啟那個 repo（`projectURL`），並把那個 repo 的單全部標已讀（使用者 2026-11-16 決定：Splex 不知道網頁上看了什麼，開了就算看過）。
- **未讀的資料範圍：** 未讀總數、未讀專案選單、全部標為已讀、新動態提示、通知與 AI 草稿都使用相關清單。只在專案清單出現的單可以查看和留言，選取不寫入已讀，也沒有單列或「已關閉」子標題的未讀提示。
- **新動態：** 有新動態的列標題改 Text Emphasized，單號前加 `systemBlue` 的 `circle.fill`（8pt 藍色圓點，`GitLabListView.freshDotColor`），語音名稱加「有新動態」。不使用 GitLab 標籤的顏色。藍點是「新動態標記」，不是狀態，所以不經 `StatusBadge`。**例外：** 原本是 6pt 灰點、規定不得上色，使用者 2026-11-16 因為看不清楚指定改成藍色 8pt（macOS 郵件的未讀慣例），是 The One Plate Rule 與 The Color Means State Rule 的例外，不得再擴大到別處。看過的單只是被關閉（含自己合併；`updatedAt` 與 `closedAt` 相差不到 60 秒、沒有未讀留言）不算新動態，不然「已關閉」的提示會一直亮著；沒看過的單照舊算新單。已關閉的單有新動態時標題改回 `labelColor`（沒有時是 `secondaryLabelColor`），才看得出是哪一張。有未讀留言（`unreadCommentCount > 0`）時，灰點換成單號後面的紅圈（高 16pt、最小寬 16pt、多位數變膠囊，`systemRed` 底、白字、等寬數字 10pt semibold，超過 99 寫「99+」），語音名稱加「N 則未讀留言」；只有其他更新、沒有未讀留言時維持灰點，兩者都有時只顯示紅圈，標題仍是粗體。使用者選取該張單後紅圈消失。**例外：** 未讀留言紅圈由使用者指定，是 The One Plate Rule 與 The Color Means State Rule 的例外；除了單號後面、收合的「已關閉」子標題提示與標題列按鈕之外，不得再擴大到別處。
- **Closed 膠囊：** 詳細內容的單號與類型後顯示「Closed」膠囊；清單由「已關閉」子標題表示，單列的語音名稱仍加「已關閉」。膠囊文字與同一列文字的基線對齊，開單資訊換行時對齊第一行。高 16pt、左右內距 6pt、全圓角，`Typography.text`；底色 sRGB(0.55, 0.71, 0.94)、字色 sRGB(0.07, 0.16, 0.33)，深淺色外觀相同。**例外：** 它表示單的狀態（不是終端機狀態），使用者指定用藍色，是 The One Plate Rule 與 The Color Means State Rule 的例外，同樣不經 `StatusBadge`。
- **詳細內容**（右欄內捲動，換選取時捲回頂端；內容寬度上限 760pt，超過時置中，窄視窗保留左右邊距；捲軸固定顯示時，右側一律保留捲軸的寬度）：由上到下是標題（閱讀區 18pt semibold，可換行、可選取），以及單號、類型與開單人／指派／更新時間（「5 分鐘前更新」）的摘要列；標籤、里程碑、期限用 1pt `separatorColor` 細框小標（比照 `GitBadgeView`），里程碑寫成「里程碑 v2.3」、期限寫成「期限 11/20」，才和標籤分得出來；接著是動作列與交辦紀錄，再來是「描述」與「最近留言」兩段，用 Subsection Title，兩段上方 1pt `separatorColor` 分隔線（上方 16pt、下方 8pt）。GitHub 一則留言一張卡片（`InspectorGroupView`，無彩底色、8pt 圓角，內文離卡片邊緣 12pt），第一行作者 Text Emphasized、「 · 7 小時前」`secondaryLabelColor`，卡片之間 8pt；GitLab 一個討論串一張卡片（見「留言與回覆」）。描述與留言內文用閱讀字級（13pt，行距 1.35 倍，等寬 12pt），Markdown 比照 GitLab 的排法：標題依層級放大（見 The One Size Rule），`#`、`##` 下方 1pt `separatorColor` 底線；`---` 畫成 1pt 橫線；引用左邊 3pt `tertiaryLabelColor` 直線、文字離直線 10pt；清單縮排 20pt，巢狀的無序清單用「◦」；段落、清單、表格、分隔線之間留 10pt（`GitLabMarkdown.blockSpacing`），標題上方 16pt，同一份清單的項目之間 2pt，表格的格子不加。留言的時間寫完整「7 小時前」（`timeAgo`）；清單右側空間小，仍用「7 時」這種縮寫。Markdown 表格排成真的表格（`NSTextTable`）：表格撐滿閱讀區寬度（比照 GitLab），各欄依該欄最寬的內容按比例分寬度，放不下就在格內換行；0.5pt `separatorColor` 框線，格內留白上下 8pt、左右 12pt；標題列粗體加 `quaternaryLabelColor` 底色；`:--`／`:-:`／`--:` 決定靠左／置中／靠右；格內的連結、行內程式碼、粗斜體照常顯示。解析不出儲存格位置時才照原文以等寬字顯示。 GitHub 的單版面相同，差異：第一行是 `Splex#12 · Issue`；沒有期限小標；作者或留言者帳號已刪除時寫「已刪除的使用者」；最近留言取最新 5 則，機器人（`Bot`）的留言濾掉；描述的網頁根網址是 `https://github.com`。
- **留言與回覆**（2026-11-21，Docs/specs/2026-11-21-issue-reply-design.md）：「最近留言」標題右側數字是顯示中的討論串數。**GitLab：一個討論串一張卡片**，第一則是開頭的留言，回覆依時間由舊到新排在下面，每則回覆左邊內縮 12pt、之間用 1pt `separatorColor` 細線隔開；回覆太多時只顯示最後 5 則，開頭與回覆之間一行灰字「還有 N 則較早的回覆」（點了在瀏覽器開啟）；顯示最近有動態的 5 個討論串（新的在上），超過時底部是「在瀏覽器看全部留言」；系統留言不顯示、整串都是系統留言的討論串不算。卡片底部右側一顆文字按鈕「回覆」（`GitLabTextButton`），按下後按鈕換成回覆框、焦點進輸入框；同一時間只展開一個討論串，展開另一個時前一個收起、草稿保留。**GitHub：一則一張卡片**，沒有「回覆」。**輸入框**（`IssueComposerView`，新增留言與回覆共用）：多行純文字（13pt 閱讀字級）、3～10 行、超過在框內捲動；placeholder 新增留言是「寫留言…（可用 Markdown，⌘↩ 送出）」、回覆是「回覆這個討論串…（⌘↩ 送出）」；新增留言框下方右側「留言」，回覆框是「取消」與「回覆」，內容去掉前後空白後是空的時送出鈕停用。**新增留言框固定在留言區最下面**（所有卡片與「在瀏覽器看全部留言」之後），兩個來源都有；留言讀取中或讀取失敗時照常顯示、可打字，但送出鈕停用。**鍵盤：** 輸入框有焦點時 ⌘↩ 送出（輸入框先於選單接走，不觸發「在瀏覽器開啟」；注音組字中按 ⌘↩ 不送出也不開瀏覽器，字確定後再按）、Return 換行；回覆框裡 Esc 或「取消」收起回覆框、焦點回到清單，新增留言框裡 Esc 先讓焦點回到清單、再按一次才關閉我的單。語音名稱：新增留言框「新增留言」、回覆框「回覆 小明 開頭的討論串」。**送出：** 送出中輸入框與按鈕停用、送出鈕寫「送出中…」；成功清空草稿、回覆框收起並重新讀取這張單的留言；失敗保留文字，輸入框下方一行 `secondaryLabelColor` 寫原因與「重試」；結果不確定（逾時、連線在送出後中斷）時先重新讀取留言，再寫「不確定有沒有送出，請先確認上面的留言再決定要不要重試。」。**草稿與展開中的討論串存在 `GitLabBoard`（記憶體）**，依「來源＋單的 id＋目標（新增留言或討論串 id）」分開，所以換單、換 Workspace、關掉再打開我的單、留言重新讀取都不會丟，兩個 Workspace 對到同一個 repo 時共用同一份；關掉 App 就沒了，送出成功才清掉那一筆（這是 spec 5.5 的意圖，實作時由「`GitLabViewController` 擁有」改放 board，控制器 2026-11-21 裁決）。留言框的「新增留言…」選單項目見 The Every Action Has a Menu Item Rule。
- **AI 草稿：** 單據描述與「最近留言」之間顯示擬稿狀態：「AI 草稿排隊中」「AI 草稿等待可用的 token 配額」或「AI 草稿暫時無法產生」。沒有草稿或無須回覆時整區隱藏。草稿就緒時標題為「AI 草稿 · Claude」或「AI 草稿 · Codex」，下方是草稿內文，有確認事項時另起一行「待你確認：…」。小按鈕「套用 AI 草稿」與同名選單項目只將文字帶入對應的留言或回覆框，由使用者確認後送出。留言尚未載入、留言讀取失敗、Workspace 對應的專案尚未確定、目標討論串已不在最近留言中、輸入框已有草稿、正在送出或上次送出結果不明時，按鈕停用，tooltip 分別說明原因：「留言載入後才能套用」、「留言讀取失敗，按「重試」後才能套用」、「正在確認這個 Workspace 對應的專案」、「這個討論串已不在最近留言中，請在瀏覽器回覆」、「輸入框已有草稿，送出或清空後才能套用」、「正在送出，完成後才能套用」、「先確認上一則有沒有送出，再套用」。送出套用的草稿前，會從伺服器重新讀取登入帳號與近期留言，並用上次重新整理的清單核對單據標題與描述。新指派的草稿也會依這份清單確認單據仍指派給你且尚未關閉。草稿過期就停止送出並顯示「草稿產生後，討論、指派或登入帳號已有變動。請看過單據的最新內容，再將要送出的文字寫成新留言。」
- **寫入範圍**（取代先前「只讀不寫」的說法，spec 第 4 節）：Splex 對 GitLab 與 GitHub 原本只送 GET；現在新增 POST，只有上面的送出動作會發、只打「新增留言」「回覆討論串」「GitHub 新增留言」三個端點，全部是使用者按下送出才發，不在背景發。沿用既有安全規則：token 只放在 header、只連設定的 GitLab 主機與 `api.github.com`、轉址到其他主機一律拒絕、錯誤訊息不含 token。權限：GitLab token 需要 `api` scope，GitHub 沿用 `gh` 的 token 需要 `repo` scope；權限不足時顯示說明，不重新申請。除此之外仍不寫入（不改狀態、標籤、指派，不刪除或編輯留言）。
- **範圍的說明：** 範圍不是專案時，清單與詳細內容的位置換成置中說明（Text，`secondaryLabelColor`；`host/路徑`、原文、stderr 用 Data 字型），依情況為：沒有 Workspace、SSH 窗格、不是 git repository、沒有 origin、找不到 git、origin 不是 GitHub 也不是設定的 GitLab（附「打開設定」）、GitHub 尚未開啟（附「打開設定」）、看不懂 origin、讀 git 失敗（附「重試」，等同 ⌘R）。
  - 資料夾不是 git repository 時，第一行顯示「檢查的資料夾 〈路徑〉 不是 git repository。」路徑用 Data 字型，家目錄縮寫成 `~`，超過可用寬度時換行。下一行顯示「切到專案資料夾後會自動更新；在原地建立 repository 後請按 ⌘R。」下方的「Workspace 設定…」與 ⌘I 相同，開啟目前選取的 Workspace 設定。
- **動作列**依序顯示「開任務…」、「交給 Bot」、「拷貝成 prompt」、「在瀏覽器開啟」、「拷貝連結」。「開任務…」用系統按鈕底色與粗體。「交給 Bot」用系統按鈕底色、一般字重，右側加向下箭頭。三個拷貝與瀏覽動作用無框文字。空間不足時換行，拷貝後暫時顯示「已拷貝」1.5 秒。單據網址無法使用時，兩個交辦按鈕停用並提示「這張單沒有可用的網址」。
- **交給 Bot 選單**按 BOTS 順序分列「小組（會開任務動手做）」和「單獨的 Bot（只能讀檔、回答）」，右側顯示專案名稱。只列 origin 對應的專案，另一份 clone 也可使用。按下選項後重新確認 origin。成功後開啟該段對話，將單據附在草稿後面。滑鼠在原點擊處彈出，鍵盤與 VoiceOver 貼在按鈕下方。
- **交辦紀錄**緊接在動作列下，列出和目前網址相同的任務與已送出的 Bot 對話，依最近交辦時間排序。任務列顯示名稱、狀態與「前往」，對話列顯示名稱、最近交辦時間與「開啟對話」。沒有紀錄時整區收起。待定期間停用導覽，更新紀錄保留描述、留言、捲動位置與草稿。
- **「顯示方式 › 我的單」選單**在「重新整理」之後列出「開任務…」、「交給 Bot…」與「前往最近的交辦」，皆無快捷鍵。前兩項沿用動作列的啟用條件。從選單列叫出「交給 Bot…」時選單貼在內容區右上方。「前往最近的交辦」開啟第一筆可前往的任務或對話。
- **從單據開任務**時，表單最上方顯示單號、作者與已關閉狀態，預填名稱、描述、Repository 與基底。描述高 200pt，游標在開頭，下方提醒先檢視單據文字。按「建立」後重新核對 origin，查詢與建立共用進度與取消動作。成功關閉表單後跳到新任務。
- **待定期間：** 範圍判斷中沿用舊畫面，超過 300ms 才換成「讀取中…」，避免切換時閃爍；待定期間單的動作（選單與詳細內容的動作按鈕）停用，清單仍可捲動。
- **空清單與截斷：** 有對應專案時，搜尋框與三段控制項一直可見。沒有單、首次讀取中或首次讀取失敗的說明，置中放在兩列下方並使用清單和詳細內容的完整寬度。沒有單時，「全部」寫「這個專案沒有開著或最近關閉的單。」，「指派給我」寫「這個專案沒有指派給你的單。」（無法確認帳號時提示按 ⌘R 重試），「與我有關」寫「這個專案沒有指派給你或你開的單。」。結果有截斷且沒有符合的單時寫「已載入的部分沒有符合的單，結果沒有全部列出。」；仍有單可列時在清單下方寫「只列出最近更新的單，其餘請到網頁查看。」「全部」以專案清單的截斷狀態為準，其餘以相關清單為準。
- **讀取與失敗：** 「全部」的相關清單與專案清單各自讀取，先列出已取得的單。開啟、切到「全部」、換專案或按 ⌘R 時更新專案清單。背景更新相關清單，確認帳號改變時也會重抓目前顯示的專案清單。任一份在讀取時摘要寫「讀取中…」，更新時間取兩份中較舊的。專案清單首次失敗時，摘要寫「全部的單讀取失敗：原因，目前只列出與你有關的單」。已有上次取得的資料時保留清單與選取，用 FAIL 符號（`xmark.circle.fill`，經 `StatusBadge` 取主題紅）與「更新失敗：…（顯示 10:42 的資料）」；tooltip 為完整錯誤。其他兩個篩選依相關清單顯示狀態。留言失敗只在「最近留言」顯示說明與「重試」。
- **設定視窗：** 「系統通知」下面一組「GitLab」：勾選框「使用 GitLab（沿用 Keychain 的 gitlab-token）」、下一列網址輸入框（寬約 300pt，沒勾選時不能編輯），再下面一行 `secondaryLabelColor` 狀態與文字動作「重新檢查」。狀態：沒勾選時說明勾選並填網址的用途；勾了沒網址時「填入網址後，標題列會出現「我的單」按鈕。」；有網址時寫 token 的狀態（還沒檢查、檢查中…、讀得到、讀不到），找不到這筆時接著寫「在終端機執行下面的指令，再貼上 token：」，建立指令 `security add-generic-password -a "$USER" -s gitlab-token -w` 自成一行；明文 http 另加一行警告。token 只在勾選或網址改變後與按「重新檢查」時才讀，打開視窗時不讀 Keychain，所以打開時寫「還沒檢查」而不是留白。再下面一組「GitHub」：勾選框「使用 GitHub（沿用 gh 的登入）」與一行 `secondaryLabelColor` 狀態（沒勾選、還沒檢查、檢查中、成功、gh 尚未登入、找不到 gh、無法執行 gh），旁邊文字動作「重新檢查」；只有勾選的當下與按「重新檢查」時才執行 gh。兩組的「重新檢查」不能按時直接隱藏（無框文字按鈕停用時看起來和可按的一樣）；狀態行可選取，方便拷貝裡面的指令。

### Bot

- Sidebar 在 WORKSPACES 上方用 Section Header Mono 顯示 BOTS。小組與單獨 Bot 的列高為 46pt，使用 32pt 頭像，列內顯示摘要，時間靠右。Bot 清單獨立捲動，高度上限為 236pt，保留 Workspace 清單前三列的空間。兩區選取卡片左右對齊。Bot 對話開啟時，Bot 卡片用 Tech Accent 細框，Workspace 卡片用無彩選取底色。
- 工作小組和單獨 Bot 以最外層列為單位排序，展開成員與小組一起移動。游標在整組上半時空隙出現在組前，下半時出現在組後，空隙和拖曳項目等高。靠近清單上下緣會自動捲動。右鍵、「Bot」選單及 VoiceOver 自訂動作提供「上移」與「下移」，移動後維持焦點並捲到該列。
- 小組下方依序列出成員。成員列內縮，列高為 34pt，使用 20pt 頭像。名稱可以截斷，右側完整顯示角色或 RUN 符號與「工作中」。小組列右下方是展開／收合按鈕，點擊範圍至少 20×20pt，語音會讀出動作與目前狀態。收合時若正開著成員的單獨對話，選取框會移到小組列。背景更新保留捲動位置與鍵盤焦點，收合有焦點的成員時將焦點移到小組列。
- 像素機器人的色塊圓角為邊長的 24%，8×8 白色圖樣置中並關閉反鋸齒。20、24、32、40pt 的頭像分別用 2、2、3、4pt 方格。職務圖示的白線等比縮放並保留反鋸齒。頭像的語音標籤由所在的列負責。
- 小組頭像外框是 32pt，依負責人、開發者的順序疊放 20pt 圖樣，後一張與前一張之間露出 2pt 的列底色。單一成員用 32pt。元件也支援三位成員的三角疊放，超過三位時以前兩張頭像搭配 `BotPalette.avatar` 底色與「+N」表示其餘人數。
- 新增與編輯表單高度隨內容調整，職責至少顯示四行。「頭像」的兩排依序為八個機器人及四個職務圖示，每格 40pt，選取格有 2pt Tech Accent 外框。頭像按鈕支援鍵盤與語音提示。同組成員使用的圖樣會停用，提示顯示成員名稱。新增時主按鈕為「新增」，編輯時為「儲存」。有訊息正在處理或等待時，表單保留原 AI 與專案並說明原因，頭像仍可更換。
- 對話沿用 Chrome 底色與分隔線。標題有 32pt 頭像，小組成員依角色順序以「、」分隔，超出時截斷並提供完整提示。歷史與輸入區置中，內容最寬 680pt。使用者訊息靠右，純文字保留原樣，有細框與底色，寬度最多為內容的 78%。開頭的成員提及加淡色底，時間放在提示與語音名稱。Bot 回覆靠左，標題列依序放 24pt 頭像、當時的名字、小組角色、狀態和時間。回覆沿用我的單的 Markdown 閱讀樣式，程式碼區塊加圓角細框，行內程式碼加淡底。文字可以選取與拷貝，只能開啟 HTTP 或 HTTPS 連結，圖片只顯示說明。最新訊息在底部時跟著捲動，向上閱讀時保留正在看的列與位置。
- 小組回覆標題右側有「回覆」按鈕，也可用「Bot › 回覆最近的 Bot 訊息」。動作會聚焦輸入框，在草稿開頭插入提及並指定先回覆的成員，可一起還原或重做。再次使用「回覆」只取代先前插入的提及。手動改動提及後回到按文字辨認成員。各對話的草稿與指定成員分開保留。
- Bot 輸入框平常高 56pt。附有單據的草稿使用 200pt，矮視窗先縮輸入框至最少 56pt，歷史區至少留 80pt。送出或清空會恢復一般高度，切換對話會套用該段草稿的高度。輸入框、收件人與說明同時更新，保留底部或目前閱讀的位置。單據先放入草稿，輸入框下方提醒送出前檢視。單據清單與專案會和草稿一起還原與重做。若 Bot 已換專案，須先清空草稿再交辦。
- 本輪或同一段近期對話附有單據時，暫停自動寫入記憶。Bot 有回傳記憶內容時在該輪顯示說明，仍可從右側「記憶」手動編輯。
- Bot 對話與我的單互斥。覆蓋期間維持終端機原本尺寸，Inspector 上方顯示 32pt 頭像、名字、AI、專案及職責，下方顯示記憶與權限，並依視窗寬度開合。修改記憶遇到較新的內容時保留草稿，顯示目前的記憶供確認。離開後還原 Inspector，焦點交給當下可見的內容。
- 點 Workspace 或 SSH、跳轉到終端機、開我的單或 Git 歷史、新增 Workspace 或新任務，會離開 Bot。也可以按 Esc 或從「Bot」選單切換。用方向鍵切換 Workspace 時，焦點留在清單，按 Return 才進入終端機。

- 小組列顯示名稱、摘要與需要你決定的件數。摘要會標出目前的開發者、退回次數或審查者，也會顯示建立任務或檢查中的狀態。收合時優先顯示目前的成員對話，其次是正在單獨工作的成員，小組摘要仍在滑鼠提示與語音名稱裡。其他時候沿用最後一則訊息摘要，該訊息所屬的工作已結束時則顯示其結束狀態。小組對話在輸入框下方顯示先回覆的成員。同一件工作的相鄰訊息沿左側細線排列，插話與回覆保留原位，工作重新成段時標示「接續」。點段首名稱開啟工作明細，派工段顯示基底，最後一段記下結束原因。開發和審查用成員的回覆列呈現，檢查、退回與狀態回報用靠左的小字。每件待決定的工作在對話底部顯示一張卡片，依工作最新訊息排序。「開啟審閱」使用 Tech Accent Text 底色，深色外觀配近黑字、淺色外觀配白字。
- 右側「工作清單」的順序是需要你、進行中、已規劃、已完成。空的區段省略，每列以狀態符號和第二行文字標示狀態。明細依序顯示返回清單、名稱、狀態、可用動作、交辦內容、經過與差異。按鈕在窄欄換行，「開啟審閱」沿用對話的強調樣式。「編輯檢查…」放在「經過」旁。時間軸用細線連起各節點的狀態符號。完成用綠勾，進行中用 RUN 圓點。今天顯示時分，其他日期顯示月日，完整時間可從滑鼠提示查看。語音會讀出狀態、標題、時間和說明。背景更新保留開著的工作、捲動位置、已展開的輸出和動作焦點。按 Esc 回到清單，再按一次離開小組對話。

- 「新增工作小組…」選同一個 Git 主工作樹的負責人與 Codex 開發者。「新增討論小組…」用可捲動的勾選清單，列出每位 Bot 的 AI、專案和不能加入的原因。討論小組可跨專案，沒有 Git 的資料夾也能加入。成員建立後固定，主持人選單只列已勾選的成員。表單依勾選的 AI 告知資料會送給 Anthropic 或 OpenAI，其他成員也看得到，同時提示本機的任何 Codex 都可能讀到存檔。
- 討論小組依建立順序固定在 BOTS 上方。展開後列出成員，暫停時顯示原因。專案或 AI 改回原設定、資料夾或連結放回原位置後恢復；資料夾搬家則可刪除小組重建，原對話會刪除。Inspector 顯示成員、角色、AI、專案和暫停原因。
- 討論輸入區顯示先回覆的成員、「最多 6 次回覆」及「討論狀態」。用 `@名字` 或「回覆」指定成員，想插話先停止並等回合收尾。送出新訊息會清除待交接並重新從第 1 次開始。失敗、停止與重試都計入回覆及各 AI 的訂閱額度。
- Bot 交接的文字靠左置於回覆列上方，顯示「甲 → 乙」，語音讀出交接雙方。無效的交接在原回覆附上原因。回覆列保留「回覆」及可用的重試動作，更新時保留文字選取及捲動位置。到達上限且有待交接或需要重試時，列上與「Bot」選單都提供「繼續討論」，加 6 次並從待交接或最後一則接續。接手者暫停時停用並顯示原因。回覆沒存好時提供「再存一次」。討論使用 `bot-discussions.json`，Bot、記憶、單獨對話與工作小組使用 `bots.json`。

### Section Header
`Typography.sectionHeader` 用於 BOTS、WORKSPACES 以外的所有區段標題，採 SF Pro 12pt semibold、字距 0.4pt、`secondaryLabelColor`。Sidebar 全大寫的 BOTS 與 WORKSPACES 使用 `Typography.sectionHeaderMono`。區段標題右側可放 `+` 工具按鈕或數量。

### 未驗證行為
淺色／深色驗證截圖未涵蓋 Sidebar 取得焦點時選取卡片的強調色細框，以及提高對比時的 Inspector 分組卡片外框（外框有單元測試）。光暈與外圈在離屏截圖中的呈現以實機為準。

## Behavior Rules

畫面以外的行為約定，新增功能時一併遵守。

**The Single Source of State Rule.** 一個終端機的狀態只有一個答案：`WorkspaceManager.status(of:)` 取「提示的狀態」與「claude 仍在等（`agentWaiting`）」較高者，兩者都沒有時再分 RUN／IDLE／EXIT／FAIL，Sidebar、Tab、窗格標題列、狀態列、Inspector 都讀它。前景指令開始沒有事件、結束時有 shell integration 才有事件，`AgentMonitor` 每一輪（2 秒）呼叫 `refreshStatuses()` 重算，有變才重繪。claude 還在等，所有層級就都是 WAIT，看過一眼不會讓它消失；不要在某一層自己再推一個「在等你」。

**The Single Source of Check State Rule.** 任務的檢查狀態只有一個答案：`TaskCheckCoordinator.status(of:)`，任務列、Sidebar、合併 sheet、簡報面板都經 `TaskCheckSummary` 轉成符號、短句與 tooltip，不在某一層自己再判斷「檢查過了沒」。檢查狀態只用 SF Symbols 與彩色文字，不加色塊（One Plate Rule）；檢查失敗不新增提示，WAIT 期間由 Sidebar 尾端符號呈現（The Answered Rule 不變）。

**The Cover Rule.** 終端機被 Git 歷史、審閱、我的單或 Bot 對話蓋住時（`isTerminalCovered`），終端機選單指令停用、不交出鍵盤焦點、不算「正在看」（提示照常進來）。跳轉（reveal）一律先離開審閱、Git 歷史、我的單與 Bot 對話再交焦點，意見保留。我的單檢視另有幾條：
- 關閉我的單時，焦點交給底下可見的審閱或 Git 歷史，沒有才交給作用中終端機。
- 先關我的單的動作：⌘N、Sidebar「+」與 ⇧⌘N 在動作一開始就關。從明細按「開任務…」時表單蓋在我的單上，成功才切到任務；所有跳轉（⇧⌘U、需要注意清單、系統通知、Inspector 卡片、開啟 SSH）在交焦點給終端機前先關。
- 任務狀態轉成審閱中（選取的 Workspace 的任務新進入審閱）才關我的單；切換到本來就在審閱中的 Workspace 不關。
- 我的單開著時不搶審閱與 Git 歷史的焦點，視窗層的 Esc 先關我的單再輪到 Git 歷史，⌥⌘G 等於關掉我的單並確保目前 Workspace 的 Git 歷史開著。

**The Answered Rule.** 回答完成（`.agent(.answered)`）代表「輪到你」，不是「有事發生、看一眼就好」：使用者正在看那個窗格也照樣顯示 WAIT（但不發系統通知），之後只有兩件事會清掉它——在那個窗格按下會送進終端機的鍵（含貼上，只按修飾鍵不算），或 AI CLI 開始新的一輪（狀態不再是閒置，例如審閱意見自動貼進去送出）。點進窗格、⇧⌘U 跳過去、回到 App、進入審閱都只算「看到」，不清掉。響鈴、通知、等你授權、子代理失敗、長指令結束或失敗仍照舊在使用者看到時清掉。

**The One Source for Claude Rule.** claude 窗格的「輪到你」只來自 `AgentMonitor` 讀登記檔（回答完成、在等你），Claude Code 自己送的桌面通知（OSC 9／777，例如「Claude is waiting for your input」、等授權）一律不標示：它和登記檔重複，而且不會隨新一輪撤掉，窗格被放大窗格蓋住時會讓 Workspace 一直停在 WAIT。claude 窗格的響鈴、其他程式（含 Codex）的通知照舊標示。

**The One Count Rule.** 終端機計數只有一個定義（`RunningCount`）：全部開著只寫總數（`2`），否則 `1/2`；語音念成「2 個終端機，1 個還開著」。只顯示在 Sidebar，Inspector 不顯示終端機數量；子代理計數是另一個格式（「1 執行中/3」）。

**The Task Actions Live in the Task Bar Rule.** 任務的生命週期動作（審閱、繼續修改、合併、重試清理、丟棄、只移除紀錄）只放在任務列與「任務」選單，審閱畫面不重複。

**The Every Action Has a Menu Item Rule.** 每個畫面上的動作都要有選單項目（含快捷鍵），選單列是動作的完整索引；只靠按鈕或手勢才能做的動作不得新增。我的單檢視的動作在「顯示方式 › 我的單」：顯示或隱藏（⌃⌘G）、重新整理（⌘R）、在瀏覽器開啟（⌘↩）、拷貝連結、拷貝成 prompt（⌥⌘C）、新增留言…（無快捷鍵，捲到留言區最下面並把焦點放進新增留言框；清單開著且有選取的單才可按；不給快捷鍵是因為 ⌘↩ 在輸入框裡是送出）、套用 AI 草稿（無快捷鍵）、全部標為已讀、顯示已關閉的單（一次切換所有段的「已關閉 N」）、全部、指派給我、與我有關、有未讀的專案…（無快捷鍵，和標題列按鈕同一份選單，從選單列叫出時貼在內容區右上角）；清單的搜尋框用「編輯 › 尋找 › 尋找…」（⌘F）。

### 終端機右鍵選單

使用原生 AppKit 選單，依序呈現「拷貝、貼上、全選」｜「尋找…、使用所選範圍尋找」｜「開啟連結」｜「向右分割、向下分割」｜「清除畫面」｜「關閉窗格」。「｜」代表分隔線。點在畫面上的 HTTP 或 HTTPS 網址時，才插入「開啟連結」及該組的分隔線。

點到的窗格成為作用中窗格，所有項目都作用在這個窗格。拷貝與使用所選範圍尋找依按下右鍵前的選取範圍啟用。選單右欄以文字呈現主選單的快捷鍵，以及清除畫面的 ⌘K。終端程式啟用滑鼠回報時，一般右鍵交給程式，Shift＋右鍵開啟選單。

## Do's and Don'ts

### Do:
- **Do** 所有狀態顯示都使用 `StatusBadge`，不要另做圓點或彩色標籤（例外：我的單的藍色新動態點、未讀留言紅圈與 Closed 膠囊，見「我的單檢視」）。
- **Do** 狀態色從 `StatusBadge.palette`（主題 ANSI 色盤）解析，退回系統色。
- **Do** 狀態符號與計數對深色選取底 `#2B2B2B` 或淺色 `windowBackgroundColor` 維持 ≥4.5:1，WAIT 的淺色實心圓沿用主題原色。
- **Do** 讓 RUN、IDLE 保持安靜：Tab 列不為它們顯示旗標。
- **Do** 層次只用字重、大寫、反白與細分隔線，字級固定 12pt（等寬 11pt）。
- **Do** 每個狀態都搭配 SF Symbol 與文字，並把語音名稱寫進所在列的 accessibility label。
- **Do** 在開啟「減少動態效果」時停用動畫。
- **Do** 開啟「提高對比」時依 Accent Glow Rule 拿掉光暈與外圈。作用中窗格卡片與 Inspector 作用中 AI 卡片用 2pt 外框，Sidebar 選取卡片的外框寬度依鍵盤焦點決定，Chrome 細線改用系統 `separatorColor`。

### Don't:
- **Don't** 為狀態引入有色色塊或有色選取底（Sidebar 選取卡片用 Chrome 的「選取」底色，取得鍵盤焦點時細框加粗至 2pt，深色與淺色外觀相同）。
- **Don't** 在標題上方加 kicker／eyebrow 小標；Inspector 最上層的標題就是區段標題「待你處理」「待確認草稿」「AI 窗格」。卡片內的 L2 小標（Subsection Title）是區段的標題，不是 eyebrow。
- **Don't** 把 Inspector 分組卡片的無彩底換成有色底，或在 Inspector 以外的地方套用分組卡片。
- **Don't** 把等寬字用在標題、名稱或說明文字上，WORKSPACES 與作為連線目標的 SSH 名稱依 The Mono Is Data Rule。
- **Don't** 用字級大小製造層次。
- **Don't** 覆寫終端機區的字型或配色；外框必須與任意主題相容。
- **Don't** 加漸層，或在 Accent Glow Rule 以外的地方加自訂陰影。
