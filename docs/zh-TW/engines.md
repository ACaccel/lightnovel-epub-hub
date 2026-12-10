# 下載引擎

[English](../engines.md) | 繁體中文 | [简体中文](../zh-CN/engines.md)

伺服器本身不抓取網站。每個**引擎**把一個上游工具包裝在下列協定之後，以獨立行程執行。新增或升級工具時，只會動到它的 `engines/<id>/` 目錄；Dart 引擎另外還有自己的 `bin/engine_<id>.dart` 進入點。

## 目錄結構

```
engines/<id>/
  engine.json      設定檔（見下）
  adapter.*        把上游工具轉成本協定的轉接程式（Python 引擎）
  engine           Dart 引擎的啟動程式，轉接程式隨伺服器一起建置
  ...              執行所需檔案（requirements.txt、fixtures）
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
| `sources` | 引擎服務的來源 id。同一來源由第一個列出它的引擎負責。 |
| `upstream.ref` | 鎖定的 tag 或 commit。`runtime: dart` 時僅供參考，實際鎖定在 `pubspec.yaml`。 |
| `runtime` | `python`（Dockerfile 建立 venv 並 checkout `upstream.ref`）或 `dart`（與伺服器一起建置）。 |
| `command` | 指令前段。`{dir}` 代表引擎目錄。 |
| `command_windows` | 選填，Windows 版使用的指令前段；Windows 上的啟動方式和直譯器路徑不同（編譯好的 `.exe`、`python/` 裡的嵌入式 Python）。沒有時沿用 `command`。 |
| `capabilities` | 支援下列哪些指令。 |

## 指令

書號在協定中以字串傳遞。分卷以 `info` 回傳的**卷名**原文識別。

### `info <bookId>`

輸出一個 JSON 物件後以 0 結束：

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
```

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
| `error` | `message` |

其他 stdout 與 stderr 的內容都保留為工作紀錄。只有每個要求的卷都產生了 `output`，才能以 0 結束。

暫停或重新啟動的工作再次執行時，`outDir` 不變，所以引擎可以把快取放在那裡（它也是引擎的工作目錄）。引擎啟動前會先刪除上一次留下的 EPUB；工作完成後，`outDir` 裡除了最上層的 `*.log` 檔案以外都會刪除。

### `selftest`（選用）

執行離線檢查（fixtures、匯入），成功時以 0 結束。每個候選映像檔都會在 smoke test 中執行它。

### 錯誤

失敗時引擎以非 0 結束，並把 `{"error": "<給使用者看的訊息>"}` 印在 stdout 最後一行。`download` 失敗時還要先送出同樣訊息的 `error` 事件；沒有收到事件時，下載工作行程會改用這一行。

## 後處理

引擎只回傳原始 EPUB。下載工作行程會用 `lib/epub/` 處理所有引擎的輸出：轉換成選定的字形（繁體或简体）、排版、品質標示與檔名。引擎不可自行做這些事。

## 升級引擎

```bash
scripts/update.sh <engine> <ref>   # 例如 bilinovel v0.2.53、wenku8 <commit>
```

腳本會修改版本鎖定、建置候選映像檔，並在切換前對每個引擎做 smoke test。上游若改了介面，只需修改該引擎的轉接程式。

## 新增引擎

1. 建立 `engines/<id>/engine.json` 與轉接程式，至少實作 `info` 和 `download`（來源需要時再加 `probe`）。
2. 若是新的執行環境，在 Dockerfile 加一個建置階段。
3. 若是新的來源，在 `lib/sources/sources.dart` 登記它的顯示名稱與書目建立方式。
