# lightnovel-epub-hub

[English](README.md) | 繁體中文 | [简体中文](README.zh-CN.md)

> 本文是 [README.md](README.md) 的翻譯，內容以英文版為準。

自架網頁服務：在嗶哩輕小說（bilinovel / linovelib）和輕小說文庫（wenku8）搜尋輕小說，並下載成 EPUB。實際下載交給未經修改的開源工具，包裝成**引擎**（[docs/zh-TW/engines.md](docs/zh-TW/engines.md)）：嗶哩用 [bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer)，文庫用 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)。為什麼選這兩個工具，見 [docs/zh-TW/sources.md](docs/zh-TW/sources.md)。本服務在這之上提供：

- **跨來源本機搜尋**：自建各站書目索引（嗶哩約 5,500 本、文庫約 4,000 本）。同一部作品合併成一筆結果，並標出哪些來源有。兩站內建的搜尋都需要驗證碼或登入。
- **兩站共用的書籍頁**：自動比對兩站的同一部作品（依書名、作者、別名；比對錯誤可手動修正），並依卷號對齊分卷。每一卷都能選擇從哪一站下載。預設在文庫有該卷且有插圖章節時選文庫，因為它的掃圖解析度較高（設定 `sourcePreference`）。被文庫因版權下架的書會另外標示，且不會被預設選中。
- **預設繁體**：使用 OpenCC `s2tw`（台灣字形，不改寫用語）；原本就是繁體的書不轉換。下載時取消勾選即可保留簡體。
- **繁體介面**：書名、標籤、簡介與卷名都經 `s2tw` 顯示（僅顯示用，向站方請求時仍用原名）。
- **下載狀態**：略過已下載的卷，並標出章節清單有變動的卷。
- **品質標示**（`lib/epub/quality.dart`）：選卷清單會標出目錄中沒有插圖章節的卷。已下載的檔案會顯示轉載署名所標明的版本（台版、網譯、web 版；沒有署名時標「版本不明」）、轉載來源群組與插圖數。站方已失效的圖片會計為缺圖，下載工作會顯示警告。此功能上線前的舊檔案，會在服務啟動時分析一次。
- **追蹤更新**：每天檢查是否有新卷或內容變動，可選擇自動下載。
- **EPUB 修正**：校正 `dc:language` 與圖片的 media type，替換已淘汰的 `<center>`。
- **排版**（`lib/epub/layout.dart`）：
  - 段落縮排，章名改成真正的標題。
  - 封面頁：前頁裡有像素吻合站方縮圖的完整掃圖時，改用那張大圖。
  - 插圖獨立成頁，彩頁排在該卷最前面。
  - 轉載署名移到書末的獨立頁面。
  - 統一手繪分隔線與半形標點。
  - 譯註保留在原位。
  - 只套用到新下載的檔案。
- **系列資訊**：上游沒放進系列的卷（上冊、短篇集、後日談等名稱）會補上 `calibre:series`（書名），但不設序號。合併檔不設系列。
- **管理**：重試失敗的工作（只重下未完成的卷）、批次清除工作紀錄、在書庫多選檔案刪除或打包成一個 ZIP 下載。
- **佇列與書庫檢視**：
  - 拖曳排隊中的工作（或在把手上用方向鍵）調整下載順序。
  - 書庫可依下載時間、書名、作者、檔案數或容量排序，並在清單與封面格狀檢視間切換。
  - 書庫的排序與檢視方式會記在各瀏覽器。
- **來源並行**：每個來源同時只跑一個下載，因此文庫的工作不必排在嗶哩的後面。
- 介面會顯示**上游新版通知**（bili_novel_packer）。
- 一律加上**章節標題**：站方的章節內文本身沒有標題。

## 執行

```bash
docker compose build            # 升級引擎則用 scripts/update.sh
docker compose up -d
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

介面網址是 `https://<host>.<tailnet>.ts.net:8445`。服務只綁定本機回環位址且沒有登入機制，存取控制交給 tailnet。

LCM 以「僅監控」資源 `lightnovel-epub-hub` 監控本服務（對 `/api/status` 做 HTTP 檢查，設定在 `~/.config/lcm/seed-inventory`）；部署與回復仍使用本專案的腳本。

資料存放在 `./data`：

| 路徑 | 內容 |
|---|---|
| `app.db` | SQLite：各來源索引、跨來源連結、工作、下載紀錄、追蹤、設定 |
| `library/<book>/` | EPUB。同一部作品不論來源都放在同一個資料夾；資料夾名稱一律繁體，檔名隨內容字形（簡體檔撞名時加上「（簡）」） |
| `jobs/<id>/` | 各工作的紀錄，保留 7 天 |
| `cache/covers/` | 封面快取 |
| `logs/` | 上游紀錄 |

## 設定（環境變數）

| 變數 | 預設值 | 用途 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | 監聽位址（映像檔設為 `HOST=0.0.0.0`） |
| `DATA_DIR` | `data` | 資料根目錄 |
| `WEB_DIR` | `web` | 靜態介面 |
| `JOB_BIN` | `dart run bin/job.dart` | 下載工作執行檔 |
| `ENGINES_DIR` | `engines`（映像檔：`/app/engines`） | 引擎設定檔與執行環境 |
| `WENKU8_COOKIE` | 未設定 | 選用的文庫 cookie；書籍頁與下載都不需要 |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | 由映像檔提供 | 介面顯示的上游鎖定版本 |
| `UPSTREAM_CHECK` | 開啟 | 設為 `0` 停用每日查詢 GitHub 新版 |
| `OPENCC_BIN` | `opencc` | OpenCC 指令 |

## 升級引擎

每個引擎各自鎖定上游版本：嗶哩在 `pubspec.yaml`（實際 commit 記在 `pubspec.lock`），文庫在 `engines/wenku8/engine.json`。

```bash
scripts/update.sh bilinovel v0.2.53   # 更新版本、建置、smoke test、切換、commit
scripts/update.sh wenku8 <commit>
git push
scripts/rollback.sh                   # 必要時回到前一版映像檔
```

只要下列任一項失敗，`update.sh` 就會在動到執行中的服務前停止：

- 嗶哩的轉接程式無法對新版上游編譯；
- smoke test 失敗。它會執行每個引擎的離線 `selftest`、每個來源查一本已知的書，並檢查 OpenCC 與 SQLite。

上游若改了介面，只需修改該引擎的轉接程式（`lib/upstream/adapter.dart` 或 `engines/<id>/adapter.py`）。

## 設計

- **引擎**（[docs/zh-TW/engines.md](docs/zh-TW/engines.md)）：每個下載工具都在獨立的程序中執行，透過同一套命令列協定溝通（`info`、`download`，以及選用的 `probe`）。每個引擎有自己的執行環境與鎖定版本，新增或升級時只會動到它自己的目錄。`lib/upstream/adapter.dart` 是唯一 import bili_novel_packer 的檔案；`engines/wenku8/adapter.py` 是唯一接觸 mojimoon/wenku8 的程式。
- **下載工作**：每個下載都在自己的工作目錄執行 `bin/job.dart`。它驅動引擎，再用 `lib/epub/` 後處理每個 EPUB（繁體轉換、排版、品質標示），不論來源都一樣。進度以加上前綴的 JSON 行從 stdout 回報給伺服器。
- **並行**：每個來源最多同時一個工作。bili_novel_packer 自行限速為每分鐘 15 次文字請求、10 次圖片請求；mojimoon/wenku8 會控制請求間隔，遇到 HTTP 429 時退避重試。
- **書目**：嗶哩的列表頁以每 6 秒一頁爬取，之後每天增量更新。文庫的書目列表只給登入使用者看，因此改由引擎逐一探測書籍頁（每頁約 2 秒）。第一次建立需要幾小時；之後每天檢查新書號，每週全部重掃一次。
- **比對**：書籍共用一個作品鍵（正規化後、去掉結尾別名的書名）。對不上時，作者相同且其中一個書名包含另一個，也算同一部。手動連結與取消連結存在 `work_links`。

## 開發

主機不需要安裝 Dart，使用工具鏈映像檔：

```bash
docker build -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker
alias d='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v "$PWD":/app -w /app lightnovel-epub-hub-dev dart'
d pub get && d format . && d analyze && d test
```

不啟動後端測試介面：以靜態方式提供 `web/`，開啟 `index.html?mock`。

## 移除

```bash
sudo tailscale serve --https=8445 off
lcm resource retire lightnovel-epub-hub --reason uninstall --confirm lightnovel-epub-hub  # 接著：lcm resource unmanage ...；刪掉 seed-inventory 的那一行
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous 2>/dev/null
rm -rf ~/lightnovel-epub-hub   # 也會刪除 data/ 中已下載的 EPUB
```

## 授權

MIT，見 [LICENSE](LICENSE)。引擎使用的上游工具在建置時才下載，各自依其授權（兩者都是 MIT）。從網站下載的內容屬於各自的權利人；本專案僅供個人自架使用。
