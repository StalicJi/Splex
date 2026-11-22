# 第三方授權聲明

## Ghostty

Splex 以 git submodule（`Vendor/ghostty`）引用 Ghostty 原始碼，建置成靜態函式庫
`libghostty` 後連結進 Splex.app，並複製其 terminfo 與 shell integration resources 到 App bundle。

以下檔案的部分邏輯改寫自 Ghostty macOS App（`macos/Sources/Ghostty/`），檔頭已註明出處：

- `Terminal/Ghostty/GhosttyInput.swift`
- `Terminal/Ghostty/GhosttySurfaceView.swift`

Ghostty 授權條款全文：

```
MIT License

Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## libghostty 靜態連結的相依套件

libghostty 在建置時會一併靜態連結 Ghostty `pkg/` 目錄下的部分第三方套件
（例如 FreeType、HarfBuzz、Oniguruma、zlib、libpng、simdutf、Highway 等），
各套件授權條款位於 `Vendor/ghostty/pkg/<套件名稱>/` 及其上游來源。

**對外發佈 Splex.app 之前，必須逐一確認這些套件的授權義務並補齊聲明。**
目前專案僅供本機開發使用，尚未完成這項審查（見 `Docs/KNOWN_ISSUES.md`）。

## cmux（僅供參考，未使用其程式碼）

開發過程參考了 [cmux](https://github.com/manaflow-ai/cmux) 整合 GhosttyKit 的建置流程概念。
cmux 以 GPL-3.0-or-later 授權，**Splex 未複製任何 cmux 程式碼**，所有程式碼皆為獨立撰寫，
或改寫自 MIT 授權的 Ghostty。

## AI CLI 標誌

`UI/AgentIcons.xcassets` 中的 Claude、OpenAI（Codex）、GitHub Copilot 與 GitHub 標誌 SVG 取自
[Simple Icons](https://simpleicons.org) 13.21.0，以 CC0 1.0 釋出；GitLab 三色標誌取自
[SVG Logos](https://github.com/gilbarbara/logos)（Gil Barbara，經 `@iconify-json/logos` 1.2.20 的 `gitlab-icon`），以 CC0 1.0 釋出。標誌本身為各公司的商標：
Claude 屬於 Anthropic，OpenAI 屬於 OpenAI，GitHub Copilot 與 GitHub 屬於 GitHub，GitLab 屬於 GitLab。
Splex 只用它們在窗格標題列上標示正在執行的 CLI，以及在「我的單」標題列上標示單的來源，
不代表與這些公司有任何關聯或背書。
