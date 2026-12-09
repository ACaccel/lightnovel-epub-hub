# lightnovel-epub-hub

[English](README.md) | 繁體中文 | [简体中文](README.zh-CN.md)

> 本文是 [README.md](README.md) 的翻譯，內容以英文版為準。

自架網頁服務：在嗶哩輕小說（bilinovel）和輕小說文庫（wenku8）搜尋輕小說，並下載成 EPUB。下載交給未經修改的開源工具，包裝成**引擎**（[docs/zh-TW/engines.md](docs/zh-TW/engines.md)）：[bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) 和 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)（[選用原因](docs/zh-TW/sources.md)）。

## 功能

- **兩站一起搜尋**：使用本機索引（兩站內建搜尋需要驗證碼或登入），也可以只搜單一來源。同一部作品只有一筆結果和一個書籍頁。
- **比較來源**：書籍頁把各來源的分卷逐卷對齊，每個網站一欄，並替每卷預選建議的來源（依版本、插圖、壞圖；不分高下時選嗶哩，因為它把插圖放在內文，輕庫則全部集中在插圖章）。分頁可看各網站原本的分卷清單。
- **下載前探查**：打開書籍時抽查每一卷（轉載署名、插圖數、抽查一張圖），先查第一卷和最新一卷，其餘先推測再確認。結果快取 30 天。
- **每個瀏覽器自選繁體或简体**（預設繁體）：介面、新下載和書庫畫面都跟著它。檔案放在 `library/繁體/` 或 `library/简体/`，也能把一本書轉成另一種字體，不必重新下載。
- **多版本並存**：同一卷來自其他來源或其他版本（台版、網譯、web 版）時，另存成獨立檔案。書庫可依繁簡、來源和版本篩選。
- **品質標示**：依轉載署名標出版本和轉載群組，並顯示插圖數與缺圖。
- **排版**：段落縮排、章節標題、完整尺寸封面、插圖獨立成頁、署名移到書末；上游漏掉的卷補上 `calibre:series`。
- **追蹤作品**：每天檢查所有來源的新卷或內容變動，可自動下載。
- **佇列與書庫**：可調整順序的佇列、每個來源同時只下載一個、重試、多選刪除或打包 ZIP、清單或封面檢視。點封面會開啟書籍頁，最上方列出這部作品已下載的檔案。
- **相關資源**：頂端的「資源」連結（手機版在設定裡）列出閱讀器（Readest，內建朗讀）、Android 朗讀引擎（Edge TTS Engine）、Calibre，以及本站使用的開源工具。

## 執行

```bash
docker compose up -d --build
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

介面網址是 `https://<host>.<tailnet>.ts.net:8445`。沒有登入機制：服務只綁定本機回環位址，存取控制交給 tailnet。LCM 以 `lightnovel-epub-hub` 監控（`/api/status`）。

資料在 `./data`：`app.db`（SQLite）、`library/繁體/<書名>/` 和 `library/简体/<书名>/`（EPUB，名稱用各自的字體；舊版配置會在啟動時搬過來）、`jobs/<id>/`（紀錄，保留 7 天）、`cache/`、`logs/`。

## 設定

| 變數 | 預設值 | 用途 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | 監聽位址（映像檔：`0.0.0.0`） |
| `DATA_DIR` / `WEB_DIR` / `ENGINES_DIR` | `data` / `web` / `engines` | 路徑 |
| `JOB_BIN` | `dart run bin/job.dart` | 下載工作執行檔 |
| `WENKU8_COOKIE` | 未設定 | 選用；下載不需要 |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | 由映像檔提供 | 介面顯示的上游鎖定版本 |
| `UPSTREAM_CHECK` | 開啟 | 設為 `0` 停用每日上游版本檢查 |
| `OPENCC_BIN` | `opencc` | OpenCC 指令 |

## 升級引擎

```bash
scripts/update.sh bilinovel v0.2.53   # 或：scripts/update.sh wenku8 <commit>
git push
scripts/rollback.sh                   # 必要時回到前一版映像檔
```

`update.sh` 會先建置並跑 smoke test（每個引擎的離線 selftest、每個來源實際查一本書、OpenCC、SQLite），通過後才切換執行中的服務並 commit。上游改了介面時，只改該引擎的轉接程式。

## 設計

- 每個引擎是獨立程序，透過同一套命令列協定溝通，各有自己的執行環境和鎖定版本。只有 `lib/upstream/adapter.dart` 和 `engines/wenku8/adapter.py` 接觸上游程式碼。
- 下載工作執行 `bin/job.dart`：驅動引擎，再用 `lib/epub/` 後處理每個 EPUB，不論來源。接著由伺服器決定檔案位置：來源、版本和分卷都相同的重新下載會取代原檔；其他情況會在檔名加上「［版本・來源］」。
- 服務重啟而中斷的下載工作，只會重下還沒存好的卷；合併成單一檔案的工作則整本重下。
- 探查使用引擎的 `inspect` 指令：每個來源同時一個程序，來源之間並行。書籍頁停止輪詢 30 秒後，該書的探查就暫停。遇到網站限制請求頻率時，該來源暫停（2 分鐘，連續發生時加倍，最多 32 分鐘），排隊的卷保留。網站依 IP 限制請求頻率，所以書籍頁查詢某個來源時，該來源不會開始新的探查批次；3 秒後仍未讀到的來源會顯示「讀取中」，讀到後自動補上。
- 書目：兩個來源都每天檢查、每週完整重讀一次。嗶哩爬列表頁（每頁 6 秒；每天從最新頁讀到沒有新變動的頁為止，中途失敗會從斷點續讀，另外重讀「Web轻小说」分類列表來標記 web 版）。輕庫只對登入使用者提供書單，所以逐一探測書籍頁（每天只查比已知最大書號更新的書號，已知書籍的變動要等每週重掃；書不見時，要隔一天以上的下一輪再次確認不見才刪除）。
- 作品比對依正規化書名（日文漢字與繁體都轉成簡體；書名結尾的括號視為別名，但標示續集、外傳或短篇集的括號保留）；對不上時，作者相同且其中一個書名包含另一個也算同一部。兩本書必須互相是對方的最佳候選，所以來源把 web 版和文庫版分成兩本書時（書名標「(Web)」，或嗶哩歸在「Web轻小说」分類），只有文庫版會配對。手動連結存在 `work_links`。
- 分卷先依副標題對齊（書名與卷號之後的文字，容許少量譯名差異），再依卷號。若有數組副標題配對和卷號矛盾，代表兩站編號方式不同（一站把短篇集和正篇一起編號，另一站分開），其餘分卷就不再依卷號配對，留給手動卷連結。

## 開發

主機不需要 Dart；工具鏈映像檔和檢查指令見 [AGENTS.md](AGENTS.md)。不啟動後端測試介面：以靜態方式提供 `web/`，開啟 `index.html?mock`。

## 移除

```bash
sudo tailscale serve --https=8445 off
lcm resource retire lightnovel-epub-hub --reason uninstall --confirm lightnovel-epub-hub  # 接著 unmanage，並刪掉 seed-inventory 的那一行
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous 2>/dev/null
rm -rf ~/lightnovel-epub-hub   # 包含已下載的 EPUB
```

## 授權

MIT（[LICENSE](LICENSE)）。引擎的上游工具（都是 MIT）在建置時下載。下載的內容屬於各自的權利人；本專案僅供個人使用。
