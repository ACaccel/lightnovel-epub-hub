# lightnovel-epub-hub

繁體中文 | [简体中文](docs/zh-CN/README.md)

自架網頁服務：在嗶哩輕小說（bilinovel）和輕小說文庫（wenku8）搜尋輕小說，並下載成 EPUB。下載交給未經修改的開源工具，包裝成**引擎**（[docs/engines.md](docs/engines.md)）：[bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) 和 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)（[選用原因](docs/sources.md)）。

## 功能

- **兩站一起搜尋**：使用本機索引，同一部作品只有一筆結果和一個書籍頁。
- **比較來源**：書籍頁把各來源的分卷逐卷對齊，並替每卷預選建議的來源。
- **下載前探查**：打開書籍時抽查每一卷的轉載署名、插圖數和圖片是否損壞。
- **繁體或简体**：每個瀏覽器自選，也能把已下載的書轉成另一種字形，不必重新下載。
- **多版本並存**：同一卷的其他來源或版本（台版、網譯、web 版）另存成獨立檔案，書庫可依此篩選。
- **品質標示**：標出版本、轉載群組、插圖數與缺圖；推定的標籤會註明。
- **排版**：段落縮排、章節標題、完整尺寸封面、插圖獨立成頁、署名移到書末。
- **追蹤作品**：每天檢查新卷或內容變動，可自動下載。
- **來源故障提示**：網站無法使用時顯示橫幅，恢復後自動消失。
- **佇列與書庫**：可調整順序、暫停、重試；書庫可多選刪除或打包 ZIP，有清單和封面兩種檢視。
- **閱讀器書目（OPDS）**：在 Readest、KOReader 等閱讀器加入一次網址，就能瀏覽書庫並直接下載；新的一卷會自動送到會訂閱書目的閱讀器。網址列在設定裡。Windows 版只服務本機，所以不提供。
- **匯出與匯入**：把資料庫（可含書庫檔案）匯出成一個 ZIP，到另一台電腦匯入，之後也能還原。
- **相關資源**：頂端的「資源」連結列出閱讀器、朗讀引擎和本站使用的開源工具。

各項功能的規則和設計理由見[架構](docs/architecture.md)。

## 快速開始

有兩種用法，功能相同：Windows 版在一台電腦上使用；Docker 版適合放在長時間開機的主機上，手機和閱讀器也能連。

### Windows

需要 Windows 10 或 11（64 位元）。

1. 從[最新版本](https://github.com/ACaccel/lightnovel-epub-hub/releases/latest)下載 `lightnovel-epub-hub-<version>-windows-x64.zip`。
2. 解壓縮到任何資料夾，執行 `lightnovel-epub-hub.exe`。

- 程式沒有數位簽章。Windows 顯示「Windows 已保護您的電腦」時，按「其他資訊」再按「仍要執行」。
- 資料和下載的書都在這個資料夾的 `data\` 裡；書庫可以在設定裡搬到其他資料夾。
- 之後的新版本可以在程式裡一鍵更新。
- 電腦缺少 Microsoft Edge WebView2 時，介面會改在瀏覽器開啟，並提示安裝方式。

### Docker

需要 Docker（含 Compose）、git、bash、curl 和 python3。

```bash
git clone https://github.com/ACaccel/lightnovel-epub-hub.git
cd lightnovel-epub-hub
scripts/deploy.sh
```

第一次建置需要幾分鐘。完成後在這台主機的瀏覽器開啟 `http://127.0.0.1:8445`。

- **資料**：腳本會建立 `data/`，資料庫和下載的書都在裡面，檔案屬於執行腳本的使用者。
- **測試連不上網站時**：腳本啟動前會連到兩個網站各查一本書；網站暫時故障時改用 `scripts/deploy.sh --offline`。
- **從手機或其他裝置使用**：服務沒有登入機制，所以只對本機開放。要從其他裝置連線，用 [Tailscale](docs/operations.md#從其他裝置使用)（完整介面，在外面也能用）；沒有 Tailscale 時，區域網路上的閱讀器可以透過[唯讀連接埠](docs/operations.md#沒有-tailscale-時)抓書。
- **更新**：`git pull && scripts/deploy.sh`。它會先測試新版本再切換，並保留舊版供復原（[維運](docs/operations.md#更新)）。

### 第一次使用

- 啟動後會在背景建立兩個網站的書目索引，需要數小時，頂端會顯示進度。期間搜尋結果不完整，但可以直接在搜尋欄貼上書籍網址。
- 右上角切換繁體或简体，介面和新下載的檔案都跟著它。
- 搜尋一本書，在書籍頁勾選要的卷並下載；完成的檔案在「書庫」分頁。

## 文件

- [docs/operations.md](docs/operations.md)：部署、從其他裝置使用、設定、更新、升級引擎、復原、移除。
- [docs/architecture.md](docs/architecture.md)：元件、資料流、關鍵決策。
- [docs/engines.md](docs/engines.md)：引擎協定與設定檔。
- [docs/sources.md](docs/sources.md)：選用這些來源和工具的原因。

## 開發

主機不需要安裝 Dart，所有檢查都在 Docker 裡執行：

```bash
docker build -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker
D='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v '"$PWD"':/app -w /app lightnovel-epub-hub-dev dart'
$D pub get --enforce-lockfile && $D format . && $D analyze && $D test
scripts/test-web.sh   # 介面的瀏覽器測試
```

只改介面時不用啟動後端：執行 `python3 -m http.server 8765 -d web`，開啟 `http://127.0.0.1:8765/index.html?mock`，介面會使用示範資料。

完整的檢查指令、目錄說明和專案規則在 [AGENTS.md](AGENTS.md)（英文，同時供 coding agent 使用）。

## 授權

MIT（[LICENSE](LICENSE)）。映像檔與 Windows zip 另含第三方軟體，包括引擎的上游工具（bili_novel_packer 已編譯進執行檔），授權見 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)。

## 免責聲明

本專案是非官方工具，與 bilinovel、wenku8 及其他讀取的網站沒有任何關係，也未經其授權或背書。下載的作品屬於作者、出版社與譯者。請只用於個人閱讀與備份，不要散布下載的檔案，並遵守所在地的法律與各網站的使用條款；使用方式由使用者自行負責。本軟體依現狀提供，不附任何保證（[LICENSE](LICENSE)）。
