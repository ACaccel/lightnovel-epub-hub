# lightnovel-epub-hub

[English](README.md) | 繁體中文 | [简体中文](README.zh-CN.md)

自架網頁服務：在嗶哩輕小說（bilinovel）和輕小說文庫（wenku8）搜尋輕小說，並下載成 EPUB。下載交給未經修改的開源工具，包裝成**引擎**（[docs/zh-TW/engines.md](docs/zh-TW/engines.md)）：[bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) 和 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)（[選用原因](docs/zh-TW/sources.md)）。

## 功能

- **兩站一起搜尋**：使用本機索引（兩站內建搜尋需要驗證碼或登入），也可以只搜單一來源。同一部作品只有一筆結果和一個書籍頁。
- **比較來源**：書籍頁把各來源的分卷逐卷對齊，每個網站一欄，並替每卷預選建議的來源（依版本、插圖、壞圖；不分高下時選嗶哩，因為它把插圖放在內文，輕庫則全部集中在插圖章）。分頁可看各網站原本的分卷清單。
- **下載前探查**：打開書籍時抽查每一卷（轉載署名、插圖數、抽查一張圖），先查第一卷和最新一卷，其餘先推測再確認。
- **每個瀏覽器自選繁體或简体**（預設繁體）：介面、新下載和書庫畫面都跟著它。檔案放在 `library/繁體/` 或 `library/简体/`，也能把一本書轉成另一種字形，不必重新下載。
- **多版本並存**：同一卷來自其他來源或其他版本（台版、網譯、web 版）時，另存成獨立檔案。書庫可依繁簡、來源和版本篩選。
- **品質標示**：依轉載署名標出版本和轉載群組，並顯示插圖數與缺圖。署名沒寫版本、但有網友譯者或轉載來源（「翻譯：…」「轉自 百度貼吧」）的檔案標為網譯；網站把這本書歸在網路小說時標為 web 版。這類標籤會註明是推定。下載前的探查也用同一套規則判讀。
- **排版**：段落縮排、章節標題、完整尺寸封面、插圖獨立成頁、署名移到書末；上游漏掉的卷補上 `calibre:series`。
- **追蹤作品**：每天檢查所有來源的新卷或內容變動，可自動下載。任一來源已下載的卷不算新卷，新卷只從一個來源下載。
- **來源故障提示**：網站無法使用時（每天讀一本已知的書失敗，或下載、探查、書目更新連續失敗多次）顯示橫幅，恢復後自動消失。
- **佇列與書庫**：可調整順序的佇列、每個來源同時只下載一個、暫停與繼續（單一工作或全部）、重試、多選刪除或打包 ZIP、清單或封面檢視。點封面會開啟書籍頁，最上方列出這部作品已下載的檔案。
- **閱讀器書目（OPDS）**：在 Readest、KOReader 等閱讀器加入一次 `/opds/tw`（简体用 `/opds/cn`），就能依作品、最近下載、來源或搜尋瀏覽書庫並直接下載。會自動下載訂閱書目的閱讀器（Readest）只抓「最近下載」，新的一卷會自動送到手機，不會重抓整個書庫。網址列在設定裡。
- **匯出與匯入**：在設定把資料庫匯出成一個 ZIP（可選擇包含書庫檔案），到另一台電腦匯入。匯入前會先列出內容；套用時先保存目前的資料再取代，書庫只補上沒有的檔案，之後也能還原。
- **Windows 版**：免安裝的應用程式，不需要 Docker 就能在一台電腦上使用；解壓縮後執行 `lightnovel-epub-hub.exe`。它有自己的視窗，也能縮到通知區域繼續下載，或在登入 Windows 時自動在背景啟動，並能一鍵更新到最新版本（v0.2.0 起）。書庫的檔案直接用電腦上的閱讀器開啟或在檔案總管中顯示，不用下載；書庫位置可以在設定裡改到任何資料夾（例如另一顆磁碟或雲端同步資料夾）；閱讀器書目只能在這台電腦使用，所以不提供。
- **相關資源**：頂端的「資源」連結（手機版在設定裡）列出閱讀器（Readest，手機和電腦都有，內建朗讀）、Android 朗讀引擎（Edge TTS Engine），以及本站使用的開源工具。

## 執行

Docker Compose 加 `tailscale serve`：指令、位址和更新步驟都在[維運](docs/zh-TW/operations.md#部署)。沒有登入機制：服務只綁定本機回環位址，存取控制交給 tailnet。

Windows 上從[最新版本](https://github.com/ACaccel/lightnovel-epub-hub/releases/latest)下載 `lightnovel-epub-hub-<version>-windows-x64.zip`（也可以用 `scripts/build-windows.ps1` 自行建置，見 [維運](docs/zh-TW/operations.md#windows-版建置)），解壓縮後執行 `lightnovel-epub-hub.exe`。它只對這台電腦提供 `http://127.0.0.1:8445`，資料存在資料夾內；書庫可以在設定裡搬到其他資料夾。

## 文件

- [docs/zh-TW/architecture.md](docs/zh-TW/architecture.md)：元件、資料流、關鍵決策。
- [docs/zh-TW/operations.md](docs/zh-TW/operations.md)：部署、設定、監控、升級引擎、復原、移除。
- [docs/zh-TW/engines.md](docs/zh-TW/engines.md)：引擎協定與設定檔。
- [docs/zh-TW/sources.md](docs/zh-TW/sources.md)：選用這些來源和工具的原因。

## 開發

主機不需要 Dart；工具鏈映像檔和檢查指令見 [AGENTS.md](AGENTS.md)。不啟動後端測試介面：以靜態方式提供 `web/`，開啟 `index.html?mock`。

## 授權

MIT（[LICENSE](LICENSE)）。映像檔與 Windows zip 另含第三方軟體，包括引擎的上游工具（bili_novel_packer 已編譯進執行檔），授權見 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)。

## 免責聲明

本專案是非官方工具，與 bilinovel、wenku8 及其他讀取的網站沒有任何關係，也未經其授權或背書。下載的作品屬於作者、出版社與譯者。請只用於個人閱讀與備份，不要散布下載的檔案，並遵守所在地的法律與各網站的使用條款；使用方式由使用者自行負責。本軟體依現狀提供，不附任何保證（[LICENSE](LICENSE)）。
