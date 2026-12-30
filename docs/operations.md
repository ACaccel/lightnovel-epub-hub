繁體中文 | [简体中文](zh-CN/operations.md)

# 維運

前半部是 Docker 版的部署與維運，後半部（[Windows 版建置](#windows-版建置)起）是維護者的建置、發布與版本鎖定。Windows 版的用法見 [README](../README.md#windows)，設計見 [architecture.md](architecture.md)。

## 部署

需要 GNU/Linux 主機（腳本使用 GNU coreutils 和 sed）、Docker（含 Compose）和 git；`scripts/` 裡的腳本另外需要 bash、curl 和 python3，目前的使用者也要能執行 `docker`。

第一次部署：

```bash
git clone https://github.com/ACaccel/lightnovel-epub-hub.git
cd lightnovel-epub-hub
scripts/deploy.sh
```

`deploy.sh` 會建置映像檔、跑 smoke test、建立 `data/`、啟動服務，並等它開始回應。完成後在主機的瀏覽器開啟 `http://127.0.0.1:8445`。

- **smoke test 會連線到兩個網站**各查一本書。網站暫時連不上時，加上 `--offline` 只跑離線檢查。
- **`data/` 由腳本建立**，服務以這個資料夾擁有者的身分執行，所以檔案屬於執行腳本的使用者，不需要特定的 uid。腳本把 uid 和 gid 寫進 `.env`（`APP_UID`、`APP_GID`；已列入 `.gitignore`），之後直接執行 `docker compose up -d` 也會沿用。以 root 執行腳本時，服務改用 uid 1000，不以 root 執行。
- **`data/` 屬於 root 時**（服務在資料夾建立前就被啟動過，Docker 會以 root 建立它），腳本會先把它交還給執行腳本的使用者。
- **不用腳本**也可以：`mkdir -p data && docker compose up -d --build`。沒有 `.env` 時服務以 uid 1000 執行，`data/` 必須屬於這個 uid；不符時先執行一次腳本，或自己在 `.env` 寫入 `APP_UID` 和 `APP_GID`。這樣會直接重建 `:current`，不保留 `:previous`，之後的[復原](#復原)會回到更早的映像檔。
- **rootless Docker** 未支援：容器裡的一般使用者對不上主機的使用者，腳本的寫入檢查會失敗並停下來。
- **第一次啟動**會匯入內附的書目快照（`seed/catalog.json.gz`），所以馬上能搜尋；接著在背景把書目更新到最新，介面頂端會顯示進度。快照較舊時這次更新要數小時，期間搜尋照常可用（規則見[架構](architecture.md#需要知道的行為)）。沒有快照檔時改為從網站建立書目，完成前搜尋結果不完整。

沒有登入機制：服務只綁定本機回環位址，其他裝置要透過下面兩種方式之一連線。

### 從其他裝置使用

有 [Tailscale](https://tailscale.com/) 時，把服務提供給自己的 tailnet：

```bash
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

再把 tailnet 名稱加進專案資料夾的 `.env`，然後執行 `scripts/deploy.sh`（或 `docker compose up -d`）讓它生效：

```bash
echo 'ALLOWED_HOSTS=<host>.<tailnet>.ts.net' >> .env
```

主連接埠只接受本機名稱和 `ALLOWED_HOSTS` 列出的名稱，沒有列出時經 tailnet 的連線會得到 403（原因見[架構](architecture.md#關鍵決策)）。

介面網址是 `https://<host>.<tailnet>.ts.net:8445`，OPDS 書目是同一位址的 `/opds/tw` 和 `/opds/cn`，在外面的網路也能用。存取控制交給 tailnet。

### 沒有 Tailscale 時

管理介面沒有登入機制，所以 8445 維持只在回環位址發布，介面在主機上用 `http://127.0.0.1:8445` 開啟。

要讓同一個區域網路上的閱讀器抓書，另開唯讀連接埠：它只提供 `/opds` 和書庫檔案下載，沒有介面和 API，也不接受 `GET`、`HEAD` 以外的請求。在 `compose.yaml` 旁邊建立 `compose.override.yaml`（Compose 會自動合併；已列入 `.gitignore`，不影響更新）：

```yaml
services:
  app:
    environment:
      OPDS_PORT: "8446"
      OPDS_PASSWORD: ${OPDS_PASSWORD}   # 值寫在 .env；不需要密碼就刪掉這行
      OPDS_URL: "http://192.168.1.10:8446"   # 閱讀器連到這台主機的位址，顯示在設定視窗
    ports:
      - "192.168.1.10:8446:8446"   # 換成主機的區域網路 IP
```

密碼寫在 `.env`（`OPDS_PASSWORD=<至少 8 個字元>`），Compose 會代入，密碼就不會出現在 override 檔裡。`docker compose up -d` 之後，在閱讀器加入 `http://192.168.1.10:8446/opds/tw`（简体用 `/opds/cn`）。設定視窗的「閱讀器書目」會顯示這個網址，可以直接複製；沒有設定 `OPDS_URL` 時，主機位址的部分要自己代換。

- **密碼**：HTTP Basic 驗證，填在閱讀器書目設定的密碼欄，帳號欄任意。同一個位址一分鐘內猜錯 10 次，就要等這一分鐘過去。不設密碼時，同一個網路上的任何裝置都能讀取書目和檔案（其他網站的網頁也可能讀到，見[架構](architecture.md#需要知道的行為)），但無法修改任何東西。
- **明文 HTTP**：密碼和檔案都以明文傳送，同一個網路上能監聽流量的裝置看得到密碼。只在信任的區域網路使用，也不要和其他服務共用這個密碼。要從外面的網路存取，請用 VPN，或在前面放提供 HTTPS 的反向代理並轉送到這個連接埠。
- **防火牆**：Docker 發布的連接埠由 Docker 自己設定轉送規則，不經過 ufw 等主機防火牆的一般規則，所以不需要另外開放連接埠，也不能靠 ufw 擋住它。開放範圍由發布位址決定：寫主機的區域網路 IP（主機的 IP 要固定，否則容器會啟動失敗）。主機有公開 IP 時不要寫成 `"8446:8446"`，那等於對所有網路開放。
- **封面**：這個連接埠只提供檔案內嵌的封面；沒有內嵌封面的檔案在閱讀器裡不顯示封面。
- 這個連接埠不檢查 `Host`，所以不需要 `ALLOWED_HOSTS`。有 Tailscale 的部署不需要它，兩種方式也可以同時使用。

### 更新

```bash
git pull
scripts/deploy.sh
```

腳本做的事和第一次部署相同，並降低出錯風險：

1. 建置候選映像檔 `lightnovel-epub-hub:candidate`，執行中的服務不受影響。
2. 對候選映像檔跑 smoke test（每個引擎的離線 selftest、每個來源實際查一本書、OpenCC、SQLite、書目快照）。失敗就停在這裡。
3. 把執行中的映像檔保留為 `:previous`，供[復原](#復原)使用；執行中的就是候選映像檔本身，或仍標為 `:failed`（上次切換失敗或中斷）時不保留，所以 `:previous` 一定是回應過的映像檔。
4. 把候選映像檔升為 `:current`，並以它重啟服務。
5. 等服務回應 `/api/status`。新映像檔在切換前先標為 `:failed`，服務回應後才移除標記，所以等待中途被中斷也不會讓沒回應過的映像檔成為 `:previous`。一分鐘內沒有回應時，腳本自己換回 `:previous` 並再等一次。

| 結束碼 | 狀態 |
|---|---|
| 0 | 服務執行新的映像檔 |
| 1 | 在切換前停止，服務沒有變動 |
| 3 | 新映像檔沒有回應，服務已換回 `:previous` |
| 4 | 新映像檔沒有回應，`:previous` 也沒有回應（看 `docker compose logs`） |
| 5 | 新映像檔沒有回應，也沒有 `:previous` 可換回，服務留在新映像檔 |

切換會重啟服務，所以有下載正在執行，或讀不到 `/api/jobs` 的工作清單（連線被拒，也就是服務沒在執行，則不算）時，腳本會拒絕切換；請等下載完成，或加上 `--force`。`scripts/deploy.sh --check` 只檢查這一點，並忽略 `--force`。服務不在 `http://127.0.0.1:8445` 時，用 `SERVICE_URL` 指定位址。

重啟會中斷執行中的下載，服務回來後會接著下載（規則見[架構](architecture.md#需要知道的行為)）。需要的話，請在佇列閒置時部署，或先全部暫停下載。

CI（`.github/workflows/ci.yml`）在 push 到 `main`、推送 `v*` tag 和 pull request 時執行 `scripts/check.sh --ci`，和本機的檢查相同（見 [README](../README.md#開發)）。其中的 smoke test 加上 `--offline`：網站可能封鎖 GitHub 代管的執行環境，所以實際查書只在部署時跑。

compose 服務以丟棄所有 capabilities、`no-new-privileges`、2 GB 記憶體上限、最多 512 個行程的方式執行；大型工作被終止時，在 `compose.override.yaml` 調高 `mem_limit`。健康檢查用映像檔裡的 `python3` 呼叫 `/api/status`（映像檔沒有 curl；連接埠跟著 `PORT`），伺服器有回應時 `docker ps` 顯示 `healthy`；與[監控](#監控)的檢查一致，來源失效不會讓它變成 unhealthy。設定在下次 `docker compose up -d` 生效。

## 資料

所有資料都在 `./data`（掛載到 `/data`）：

| 路徑 | 內容 |
|---|---|
| `app.db` | SQLite：書目、工作、下載、探查、設定 |
| `library/繁體/<書名>/`、`library/简体/<书名>/` | EPUB，名稱用各自的字形。舊版配置會在啟動時搬過來。 |
| `jobs/<id>/` | 下載工作紀錄，保留 7 天 |
| `transfer/` | 上傳後等待確認的匯入檔、上次匯入前保存的資料庫、暫存的匯出檔 |
| `cache/`、`logs/` | 快取與紀錄 |

搬移或備份資料時，在設定視窗按「匯出」（資料庫，可選擇包含書庫檔案），再到另一邊按「匯入」。匯入會先列出檔案內容，套用時先保存目前的資料庫再取代，並補上還沒有的書庫檔案，已有的檔案保留不動。資料庫記錄的檔案路徑若指向書庫以外，整份匯入檔會被拒絕。「還原到匯入前」會還原保存的資料庫，並刪除匯入加入的檔案；只能還原最近一次匯入。有下載進行中時無法匯入；工作編號會改變，所以下載工作紀錄會清空。匯入檔的大小上限由 `IMPORT_MAX_BYTES` 設定（預設不限制）。

也可以直接複製 `data/`：先 `docker compose down` 停止服務，複製整個資料夾；還原時把它放回專案資料夾的 `data/`，再執行 `scripts/deploy.sh`。

## 設定

伺服器啟動時讀取並檢查所有變數。值為空字串時視同沒有設定。有任何錯誤時，伺服器在 stderr 印出 `Invalid configuration:` 和每一項錯誤，並以結束碼 78 停止。

| 變數 | 預設值 | 用途與規則 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | 監聽位址（IP 位址或主機名稱）與連接埠（1–65535） |
| `ALLOWED_HOSTS` | 未設定 | 主連接埠除了 `127.0.0.1`、`localhost`、`[::1]` 之外接受的 `Host` 名稱，以逗號分隔，不含連接埠，不分大小寫；IPv6 位址可加或不加方括號。經 tailnet 或其他名稱連線時必須設定（見[從其他裝置使用](#從其他裝置使用)） |
| `DATA_DIR` | `data` | 資料資料夾；不存在時建立，必須可寫 |
| `WEB_DIR` / `ENGINES_DIR` | `web` / `engines` | 介面與引擎的資料夾，必須存在 |
| `JOB_BIN` | `dart run bin/job.dart` | 下載工作的執行檔；有設定時必須存在 |
| `OPENCC_BIN` | `opencc` | OpenCC 指令：指令名稱或絕對路徑，不接受相對路徑；啟動時執行一次確認可用 |
| `CATALOG_SEED` | `seed/catalog.json.gz` | 內附書目快照的路徑；有設定時檔案必須存在。預設的檔案不存在時，改為從網站建立書目 |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | 由映像檔提供 | 介面顯示的上游鎖定版本；有設定檔案時必須存在 |
| `UPSTREAM_CHECK` | `1` | `0` 停用每日上游版本檢查；只接受 `0` 或 `1` |
| `IMPORT_MAX_BYTES` | 未設定（不限制） | 匯入檔的大小上限，以位元組為單位的正整數；超過時回 413 |
| `WENKU8_COOKIE` | 未設定 | 登入 wenku8 後瀏覽器送出的 Cookie 字串。目前不需要；wenku8 要求登入時，錯誤訊息會提示設定它 |
| `OPDS_PORT` | 未設定 | 選用；唯讀連接埠，只提供閱讀器書目和書庫檔案（見[沒有 Tailscale 時](#沒有-tailscale-時)）。不能與 `PORT` 相同 |
| `OPDS_PASSWORD` | 未設定 | 選用；唯讀連接埠要求的密碼，至少 8 個字元，需要同時設定 `OPDS_PORT` |
| `OPDS_URL` | 未設定 | 選用；其他裝置連到唯讀連接埠的位址（`http://<主機 IP>:<連接埠>`，不含路徑），只用來在設定視窗顯示完整的書目網址，需要同時設定 `OPDS_PORT` |
| `APP_UPDATE_URL` | GitHub `releases/latest` | Windows 版：更新檢查讀取的發布資訊網址（http 或 https），讓測試改讀另一個 GitHub API 格式的來源 |

- **Docker**：`ALLOWED_HOSTS` 和 `WENKU8_COOKIE` 寫在 `.env`，`compose.yaml` 會轉給服務；其他變數寫在 `compose.override.yaml` 的 `environment:`。映像檔另外設定 `HOST=0.0.0.0`、`DATA_DIR=/data`、`WEB_DIR=/app/web`、`JOB_BIN=/app/bin/job`、`ENGINES_DIR=/app/engines`、`CATALOG_SEED=/app/seed/catalog.json.gz` 和 `UPSTREAM_VERSION_FILE=/app/UPSTREAM_VERSION`。
- **Windows 資料夾**會改變預設值（見[資料夾的內容](#資料夾的內容)）。

## 監控

監控工具可以輪詢 `/api/status`。來源故障時這個端點仍回 200：監控工具通常只看回應代碼，而重啟服務修不好網站。來源故障或有較新的上游版本時，介面會顯示橫幅。

端點回傳的欄位：

- `indexes`、`sources`、`engines`、`settings`、`counts`。
- `upstream`：最上層是 bilinovel 引擎的 `current`、`latest`、`updateAvailable`、`checkedAt`；`engines` 依引擎列出同樣的欄位，另有 `name` 和 `repo`。
- `health`：每個來源的 `ok`、`since`、`reason` 和 `checkedAt`（判定方式見 [architecture.md](architecture.md#需要知道的行為)）。
- `bundle`：服務版為 false；Windows 版另有 `library` 和 `appUpdate`。
- `readerPort`：啟用唯讀連接埠時才有；設定 `OPDS_URL` 時另有 `readerUrl`。

伺服器的輸出用 `docker compose logs` 查看，設定錯誤（結束碼 78）的訊息也在這裡；設定錯誤時容器會不斷重啟。下載工作的紀錄在 `data/jobs/<id>/`。

## 升級引擎

```bash
scripts/update.sh bilinovel v0.2.53   # 或：scripts/update.sh wenku8 <commit>
git push
```

Dart 引擎的 ref 是 `vX.Y.Z` 形式的 tag，Python 引擎的 ref 必須是完整的 40 位十六進位 commit。版本鎖定的檔案有未提交的變更時，腳本拒絕執行。

1. 鎖定新版本。Dart 引擎還會在工具鏈映像檔裡執行 `dart analyze` 和 `dart test`（不連網），並重新產生 `THIRD_PARTY_NOTICES`。
2. 用 `deploy.sh` 部署（[更新](#更新)的全部步驟）。
3. 成功後替映像檔加上 `lightnovel-epub-hub:<engine>-<ref 前 12 碼>` 標籤，用 `scripts/gitleaks.sh --staged` 掃描後 commit 鎖定結果。

- **失敗時**：切換前任何一步失敗，就還原鎖定，服務不動。`deploy.sh` 換回上一版時（結束碼 3、4），同樣還原鎖定並說明服務目前的狀態。沒有上一版可換回時（結束碼 5），服務留在新版本，鎖定保留但不 commit。
- **下載執行中**：切換會重啟服務，所以和 `deploy.sh` 一樣會停下來；請等它完成，或加上 `--force`（`scripts/update.sh --force <engine> <ref>`）。`SERVICE_URL` 可指定服務的位址。
- 上游改了介面時，只改該引擎的轉接程式（[engines.md](engines.md)）。

## 復原

```bash
scripts/rollback.sh
```

把 `lightnovel-epub-hub:current` 指回 `:previous`，不建置直接重啟，並等服務回應 `/api/status`。被取代的映像檔保留為 `:rolled-back`；`:rolled-back` 原本指向另一個映像檔時，腳本會印出它的 ID，那個映像檔要等清理才會消失。

- **下載執行中時拒絕執行**，和 `deploy.sh` 相同；加上 `--force` 仍會復原。
- `:previous` 不存在，或就是服務正在用的映像檔時，腳本拒絕執行。
- 復原不會動 `data/`，也沒有備份資料。新版本可能已經升級了資料庫結構，舊版會直接在新結構上執行，結果未驗證；更新會改變資料庫結構的版本前，先在設定視窗匯出一份資料（見[資料](#資料)）。
- `update.sh` 產生的鎖定 commit 會留著；若不想再試那個上游版本，用 `git revert` 還原。

## 移除

在專案資料夾裡執行：

```bash
sudo tailscale serve --https=8445 off   # 有用 Tailscale 時
docker compose down --rmi all
docker images 'lightnovel-epub-hub*' --format '{{.Repository}}:{{.Tag}}' | xargs -r docker image rm
cd .. && rm -rf lightnovel-epub-hub   # 包含已下載的 EPUB
```

第三行刪除這個專案的所有映像檔標籤（`-dev`、`:candidate`、`:previous`、`:failed`、`:rolled-back`、`:check` 和 `:<engine>-<ref>`）。執行過 `scripts/check.sh` 時，檢查工具的映像檔（Biome、ruff、shellcheck、actionlint、gitleaks、Playwright）也還在，用 `docker image ls` 找出後刪除。

## Windows 版建置

`scripts/build-windows.ps1` 產生 `dist\lightnovel-epub-hub\` 和 `dist\lightnovel-epub-hub-<version>-windows-x64.zip`。在 Windows 上執行，需要 PowerShell 5.1 以上，以及 `PATH` 裡的 Dart SDK、.NET SDK 8 以上、Python 3.13 和 git。

### 建置步驟

1. 編譯伺服器、job 和 bilinovel 引擎。
2. 從 `packaging/windows/app/` 建置應用程式視窗（NuGet 依 `packages.lock.json` 以鎖定模式還原）。
3. 取得固定版本的 wenku8 上游，並把套件裝進 embeddable Python（`--require-hashes`）。
4. 加入 OpenCC 和它需要的 Microsoft C++ 執行階段 DLL。
5. 複製 `web\`（不含 `web\dev\`）、`seed\`、`README.txt`、`README.zh-CN.txt`、`LICENSE` 和 `THIRD_PARTY_NOTICES`，寫入 `VERSION` 並打包 zip。

- **版本號**：`-Version` 會把版本號寫進 `VERSION`、應用程式視窗的 exe 和 zip 檔名；沒有指定時標示 0.0.0。
- **C++ 執行階段 DLL**：`-VcRuntimeDir` 指定放這些 DLL 的資料夾；沒指定時從 Visual Studio 的可轉散發資料夾和 `System32` 中取最新的版本。DLL 必須有 Microsoft 簽章，版本也不能比編譯 OpenCC 的工具組舊（從 `opencc.exe` 讀出）；版本太舊時 OpenCC 會因存取違規而崩潰。
- **下載檔**：Python 和 OpenCC 的下載檔會比對固定的 SHA-256，並快取在 `dist\cache\`。
- **zip 內的路徑**以 `/` 分隔；遇到非 ASCII 的檔名時腳本會中止，讓每種解壓縮工具看到的檔名都一樣。

### Windows 的 CI

CI 的 `windows` 工作執行 `scripts/check-windows.ps1`，在 Windows VM 裡也能用同一道指令（`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-windows.ps1`）。它依序執行：

1. 建置（`build-windows.ps1`；`-Version` 會轉給它）。
2. `dart test`，使用建置出的 OpenCC。
3. `bin\smoke.exe --offline`。
4. `scripts\test-windows-update.ps1`：以建置出的視窗 exe 當更新程式，用真實的 `--apply-update` 參數，對程式換成替身的假資料夾做換檔和還原。`-App` 可以指定任何一個建置。

zip 保留為 artifact 14 天；推送版本 tag 時還會把它發布成 release（見[發布版本](#發布版本)）。

### 資料夾的內容

使用者執行 `lightnovel-epub-hub.exe`；`README.txt`（简体版是 `README.zh-CN.txt`）說明 SmartScreen、縮到通知區域、資料資料夾、更新和移除。

| 路徑 | 內容 |
|---|---|
| `data\logs\server.log` | 視窗寫入的伺服器輸出 |
| `data\window.json` | 視窗偏好 |
| `data\webview\` | WebView2 的設定檔 |
| `data\library.json` | 在設定裡選的書庫資料夾（`{"dir": "D:\\輕小說"}`，搬移期間另有 `"moving"`，搬到另一個磁碟後刪除舊檔期間另有 `"leaving"`）；沒有這個檔案時，書庫在 `data\library\` |

- **設定的預設值**：在資料夾內，[設定](#設定)表中的預設值改用資料夾自己的 `data\`、`web\`、`engines\`、`seed\`、`bin\job.exe` 和 `opencc\`。`HOST` 固定為 `127.0.0.1`，上游版本檢查關閉；有設定 `HOST`、`OPDS_PORT`、`OPDS_PASSWORD`、`OPDS_URL` 或 `UPSTREAM_CHECK` 時，伺服器忽略它們並在 stderr 警告。缺少 `VERSION` 檔時以 0.0.0 執行。環境變數仍可覆寫路徑。
- **登入時自動啟動**：使用者層級的 Run 項目 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\lightnovel-epub-hub`，以 `--background` 啟動程式（只有通知區域圖示，第一次開啟視窗時才載入網頁）。
- **書庫資料夾不存在**（例如外接硬碟沒接上）：介面會顯示橫幅，佇列中的下載會等待，每 30 秒再檢查一次。
- **排查**：`bin\server.exe` 仍可單獨在主控台執行（這時會開啟預設瀏覽器），視窗出問題時可以用來排查。

### 程式內更新

視窗提供從最新 release 一鍵更新：每天檢查（設定裡可以關閉），由伺服器下載並核對 SHA-256，由視窗安裝並重新啟動，新版沒有正常啟動就還原（機制見[架構](architecture.md#windows-版的軟體更新)）。

- 0.0.0 的建置只在使用者要求時檢查。
- 使用者無法寫入的資料夾（Program Files）改為提供下載頁。
- 更新程式（`Updater.cs`）的修正要晚一個版本才對使用者生效，因為執行更新的是被換掉的那個版本。
- `README.txt` 說明更新中斷時怎麼復原（把 release 解壓縮後覆蓋到資料夾，保留 `data\`），以及怎麼還原 `data\update\app.db.bak`。

## 發布版本

版本號格式是 `vMAJOR.MINOR.PATCH`，開發階段用 0.x。[CHANGELOG.md](../CHANGELOG.md) 是發布說明的唯一來源，以繁體中文撰寫，寫給看 release 頁面的人讀；tag 訊息照抄該版本的段落，它也會顯示在 Windows 版的更新對話框裡。

1. 在已部署的主機上執行 `scripts/export-catalog.sh` 更新書目快照，提交並推送。
2. 在 `CHANGELOG.md` 和 `docs/zh-CN/CHANGELOG.md` 把「未發布」的內容移到新的 `## vX.Y.Z` 段落（標題下一行寫發布日期），提交到 `main` 並推送，等 CI 通過。
3. 從該段落打一個 annotated tag 並推送：

```bash
awk -v h='## vX.Y.Z' '$0 == h { f = 1; next } /^## / { f = 0 } f' CHANGELOG.md > notes.md
git tag -a vX.Y.Z -F notes.md
git push origin vX.Y.Z
```

CI 會對這個 tag 跑完所有檢查，用這個版本號建置 Windows zip，再由 `release` 工作發布一個附上 zip 的 GitHub release。`release` 工作在發布前確認：tag 名稱符合 `vX.Y.Z`、tag 所在的 commit 在 `main` 上、`CHANGELOG.md` 有一行 `## vX.Y.Z`，而且是 annotated tag（沒有訊息的 lightweight tag 會失敗）。

- **`notes.md`** 已列入 `.gitignore`。
- **檔名與網址**：zip 檔名帶有版本號（`lightnovel-epub-hub-X.Y.Z-windows-x64.zip`）；`https://github.com/ACaccel/lightnovel-epub-hub/releases/latest` 永遠開啟最新的 release。
- **發布失敗時**，先在 GitHub 刪掉該 release 和 tag，修正原因後再打一次 tag。
- **不要手動替換已發布的檔案**，請改發布新版本：已安裝的 Windows 版透過 `releases/latest` 找到新版，並用 GitHub 為檔案列出的 `digest` 核對 zip。
- Docker 部署不受影響，它是從工作目錄建置的。

## 固定的輸入

下列輸入都固定版本，重建時取用相同的版本。例外是 Debian 的 apt 套件（`Dockerfile`、`docker/dev.Dockerfile`）不固定版本，因為舊版會從鏡像站消失，重建時會裝到當時的版本；Windows CI 的 Python（`3.13`）和 .NET SDK（`8.0.x`）也不固定修補版本。

| 輸入 | 位置 | 更新方式 |
|---|---|---|
| GitHub Actions | `ci.yml` 的 `uses:`：完整 commit SHA，版本寫在行尾註解 | `gh api repos/<owner>/<repo>/commits/<tag> --jq .sha`，兩處一起換 |
| Dart 基底映像檔 | `Dockerfile` 與 `docker/dev.Dockerfile`：同一個 `dart:stable@sha256:...`；兩者不同時 `scripts/check.sh` 和 `update.sh` 都會失敗 | 拉新的 `dart:stable`，把新 digest 填進兩處 |
| Windows CI 的 Dart | `windows` 工作裡 `setup-dart` 的 `sdk:`（3.14.2）；`scripts/check.sh` 確認它和映像檔裡的 Dart 版本相同。`pubspec.yaml` 只設下限（`^3.11.0`） | 隨 Dart 映像檔一起換 |
| Dart 套件 | `pubspec.lock`；CI、映像檔與 Windows 建置都執行 `dart pub get --enforce-lockfile`，鎖定檔不符就失敗，不會重新解析 | `scripts/dart.sh pub get`，再重新產生[第三方聲明](#第三方聲明) |
| Python 套件 | `engines/wenku8/requirements.txt`：版本加上 Linux（x86_64、aarch64）與 Windows wheel 的 SHA-256；pip 以 `--require-hashes` 且只裝 wheel | 改版本或更新雜湊時，替每個平台的 wheel 算雜湊（各平台執行 `pip download --no-deps --only-binary=:all:`，再 `sha256sum`） |
| Debian 基底映像檔、Windows 的 Python 與 OpenCC | `Dockerfile` 的 digest；`build-windows.ps1` 的版本與 SHA-256 | digest 或版本與雜湊一起改 |
| 檢查工具（Biome、ruff、shellcheck、actionlint、gitleaks、Playwright） | `scripts/check.sh`、`scripts/test-web.sh` 和 `scripts/gitleaks.sh` 裡的 `標籤@sha256:...` | 標籤和 digest 一起改（`docker buildx imagetools inspect <標籤>` 會列出 digest），再執行 `scripts/check.sh`。Playwright 的標籤版本要和 `test/browser/requirements.txt` 相同，不同時 `test-web.sh` 會失敗 |

不使用 Dependabot，因為它會自行開 pull request；有安全公告或需要新功能時，再手動更新。CI 在同一個 ref 有較新的 push 時，會取消進行中的執行；tag 的執行不會被取消，因為它負責發布。

## 第三方聲明

`THIRD_PARTY_NOTICES` 列出隨附的第三方軟體與授權全文。映像檔把它放在 `/app/THIRD_PARTY_NOTICES`，Windows zip 放在根目錄（`scripts/build-windows.ps1` 負責複製）。

- **`DART PACKAGES` 標記之間的段落**由 `pubspec.lock` 產生：鎖定檔變動後，執行 `scripts/third-party-notices.sh` 並提交結果（Dart 引擎由 `update.sh` 升級時會自動做）。腳本自己建置工具鏈映像檔，另外需要主機的 python3。`scripts/check.sh` 以 `--check` 執行它，段落過期時檢查失敗。
- **其餘內容手寫**：引擎的 requirements、引擎上游、`build-windows.ps1` 裡的 OpenCC 或 Python 版本、WebView2 套件、內附的 opencc-js 有變動時，依該版本的授權文字更新對應區塊。
