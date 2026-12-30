繁體中文 | [简体中文](zh-CN/engines.md)

# 下載引擎

伺服器本身不抓取網站。每個**引擎**把一個上游工具包裝在下列協定之後，以獨立行程執行。升級工具時只會動到它的版本鎖定，上游改了介面時再改它的轉接程式（[升級引擎](operations.md#升級引擎)）；新增工具要另外登記幾處（[新增引擎](#新增引擎)）。

## 目錄結構

```
engines/<id>/
  engine.json      設定檔（見下）
  adapter.*        把上游工具轉成本協定的轉接程式（Python 引擎）
  engine           Dart 引擎的啟動程式；轉接程式是 bin/engine_<id>.dart，隨伺服器一起建置
  fixtures/        selftest 使用的離線測試資料
  ...              其他執行所需檔案（例如 requirements.txt）
```

在映像檔中，每個引擎位於 `$ENGINES_DIR/<id>/`（預設 `/app/engines`）。Python 引擎各有獨立的 `venv/`，上游程式碼放在 `upstream/`，兩者都由 Dockerfile 依設定檔建置，因此引擎之間不會共用相依套件。

## 設定檔

```json
{
  "id": "wenku8",
  "name": "mojimoon/wenku8",
  "sources": ["wenku8"],
  "upstream": {"repo": "https://github.com/mojimoon/wenku8", "ref": "<commit>", "license": "MIT"},
  "runtime": "python",
  "command": ["{dir}/venv/bin/python", "{dir}/adapter.py"],
  "command_windows": ["{dir}/python/python.exe", "{dir}/adapter.py"],
  "capabilities": ["info", "download", "probe", "inspect", "selftest"]
}
```

| 欄位 | 意義 |
|---|---|
| `sources` | 引擎服務的來源 id。同一來源由第一個列出它的引擎負責（依引擎 id 排序）。 |
| `upstream.repo` | 上游的 GitHub 專案；伺服器每天檢查它有沒有新版本。 |
| `upstream.ref` | 鎖定的 tag 或 commit。`runtime: dart` 時僅供參考，實際鎖定在 `pubspec.yaml`。 |
| `runtime` | `python`（Dockerfile 建立 venv 並 checkout `upstream.ref`）或 `dart`（與伺服器一起建置）。 |
| `command` | 指令前段。`{dir}` 代表引擎目錄。 |
| `command_windows` | 選填，Windows 版使用的指令前段；Windows 上的啟動方式和直譯器路徑不同（編譯好的 `.exe`、`python/` 裡的嵌入式 Python）。沒有時沿用 `command`。 |
| `capabilities` | 支援下列哪些指令。 |

## 指令

書號在協定中以字串傳遞。分卷以 `info` 回傳的**卷名**原文識別。

### `info <bookId>`

輸出一個 JSON 物件後以 0 結束，最多 2 分鐘：

```json
{"id": "1", "title": "…", "author": "…", "status": "…", "tags": ["…"],
 "publisher": "…", "description": "…", "coverUrl": "…", "blocked": false,
 "volumes": [{"name": "…", "chapterCount": 10, "key": "<fingerprint>", "hasIllustrations": true}]}
```

- 章節清單一變，`key` 就會變。伺服器靠它標出有更新的卷。
- 來源撤下正文時（例如因為版權），`blocked` 為 true。

### `probe <fromId> <toId>`（選用）

給書目列表必須透過引擎連線方式取得的來源使用。依序為每個書號輸出一行 JSON，請求間隔由引擎自行控制：

```json
{"id": "5", "title": "…", "author": "…", "status": "…", "tags": [], "publisher": "…",
 "description": "…", "updated": "2026-11-25", "words": "123456", "blocked": false, "coverUrl": "…"}
{"id": "6", "missing": true}
{"id": "7", "error": "…"}
```

單一書號讀取失敗時輸出 `error` 行，伺服器會再探測一次；一個書號都沒有輸出就結束，視為整次呼叫失敗。

### `inspect <spec.json>`（選用）

下載前先抽樣分卷，讓伺服器比較各來源：

```json
{"bookId": "1", "volumes": ["…"], "checkImages": 1}
```

目錄只讀一次，接著每卷讀插圖章節的第一頁和第一個正文章節的開頭（若網站把轉載資訊放在插圖頁，引擎可以只讀插圖頁，此時 `sampleChars` 為 null），並用 HEAD 請求檢查最多 `checkImages` 張圖片。依序為每卷輸出一行 JSON，每卷完成就立即送出，請求間隔由引擎自行控制：

```json
{"volume": "…", "creditLines": ["台版 转自 轻之国度"], "illustrations": 14,
 "illustrationsPartial": false, "imagesChecked": 1, "imagesDead": 0,
 "sampleChars": 793, "blocked": false}
{"volume": "…", "error": "…"}
```

| 欄位 | 意義 |
|---|---|
| `creditLines` | 可能標明版本、轉載來源或譯者的原始文字行（含 `转自`、`转载`、`台版`、`网译` 或 `翻译`，簡繁皆可）；伺服器用判讀已下載檔案的同一套規則，從中讀出版本與組別。 |
| `illustrations` | 插圖章節第一頁的圖片數。沒有插圖章節時，改計抽樣正文頁的圖片數，沒有圖片則為 null。 |
| `illustrationsPartial` | `illustrations` 只是下限：插圖章節還有其他頁，或數字來自單一正文頁。 |
| `sampleChars` | 抽樣正文頁的字數；沒有讀正文頁時為 null。 |
| `blocked` | 正文頁顯示下架公告。 |

單一卷失敗時輸出 `error` 行；整次呼叫失敗（目錄、請求頻率限制）時依照下方的錯誤規則處理。

`probe` 和 `inspect` 在 stdout 或 stderr 超過 10 分鐘沒有任何輸出時，伺服器會結束行程並當成失敗。等待網站的請求頻率限制時，也要在這個時限內輸出一行紀錄。

### `download <spec.json>`

```json
{"bookId": "1", "volumes": ["…"], "merge": false, "outDir": "/abs/dir"}
```

把原始 EPUB 寫到 `outDir` 底下，並在 stdout 以 `@@ENGINE ` 開頭的行回報事件：

| 事件 | 欄位 |
|---|---|
| `total` | `chapters` |
| `label` | `label`（正在打包的卷） |
| `progress` | `done`（目前完成的章數） |
| `output` | `path`（絕對路徑）、`volumes`（檔案內的卷名） |
| `warning` | `message`，選用 `missingImages` |
| `error` | `message`，選用 `code`（見[錯誤](#錯誤)） |

其他 stdout 與 stderr 的內容都保留為工作紀錄。只有每個要求的卷都產生了 `output`，才能以 0 結束。超過 30 分鐘沒有任何輸出時，伺服器會結束下載並記為失敗，所以長時間的步驟（下載圖片、等待請求頻率限制）也要定時輸出一行紀錄。

暫停或重新啟動的工作再次執行時，`outDir` 不變，所以引擎可以把快取放在那裡（它也是引擎的工作目錄）。引擎啟動前會先刪除上一次留下的 EPUB；工作完成後，`outDir` 裡除了最上層的 `*.log` 檔案以外都會刪除。

### `selftest`（選用）

執行離線檢查（fixtures、匯入），成功時以 0 結束，最多 5 分鐘。每個候選映像檔都會在 smoke test 中執行它。

### 錯誤

失敗時引擎以非 0 結束，並把 `{"error": "<給使用者看的訊息>"}` 印在 stdout 最後一行。`download` 失敗時還要先送出同樣訊息的 `error` 事件；沒有收到事件時，下載工作行程會改用這一行。

網站限制請求頻率時，錯誤行和 `error` 事件都加上 `"code": "rate_limited"`，例如 `{"error": "…", "code": "rate_limited"}`。這是目前唯一定義的代碼；伺服器只依這個欄位判斷，不看訊息文字。有這個代碼的失敗不算來源故障，探查會暫停該來源一段時間。沒有 `code` 的失敗都是一般失敗。

## 後處理

引擎只回傳原始 EPUB，不可自行轉換字形、排版或改檔名；所有引擎的輸出都由 `lib/epub/` 處理（[架構](architecture.md#關鍵決策)）。

## 新增引擎

1. **引擎目錄**：建立 `engines/<id>/engine.json` 與轉接程式，至少實作 `info` 和 `download`；來源的書目要逐一探測書號時再加 `probe`。`selftest` 使用 `engines/<id>/fixtures/` 的離線資料，因為測試不連網。
2. **建置**：`runtime: python` 的引擎由 Dockerfile 的 `engines-python` 階段自動建置。Dart 引擎要有 `bin/engine_<id>.dart`，上游鎖定在 `pubspec.yaml`，並在 Dockerfile 的 `build` 階段加上編譯步驟（目前只編譯 `engine_bilinovel`）。新的執行環境要在 Dockerfile 加一個建置階段。
3. **Windows 版**：`scripts/build-windows.ps1` 逐一列出每個引擎要複製和編譯的檔案，把新引擎加進去；Windows 上的指令不同時，在設定檔寫 `command_windows`。
4. **新的來源**：
   - 在 `lib/sources/sources.dart` 登記顯示名稱（`label`）、抓封面時送出的 `referer`、網站的網域（`domains`）和書籍網址（`bookUrl`）。封面只從 `domains`（含子網域）抓取，貼上的書籍網址也靠它辨認，所以網站用到的每個網域都要列出。
   - 在 `lib/catalog/book_ref.dart` 加上書籍網址的路徑規則。
   - 書目：引擎支援 `probe` 時，伺服器自動用 `ProbeIndexer` 建立書目；否則要在 `bin/server.dart` 接上自己的索引器（bilinovel 的列表爬取就是這樣）。
   - 在 `lib/health/source_health.dart` 的 `healthProbeBooks` 填一本已知的書號。沒有它，這個來源沒有每日的狀態檢查，smoke test 也不會實際查書。
   - 在 `web/app.js` 的 `SOURCE_SHORT` 加上介面用的簡稱。
5. **授權與說明**：在 `THIRD_PARTY_NOTICES` 加上上游的授權（[第三方聲明](operations.md#第三方聲明)），並把評估結果寫進 [sources.md](sources.md)。
