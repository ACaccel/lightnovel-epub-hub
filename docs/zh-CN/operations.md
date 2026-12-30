[繁體中文](../operations.md) | 简体中文

# 运维

前半部是 Docker 版的部署与运维，后半部（[Windows 版构建](#windows-版构建)起）是维护者的构建、发布与版本固定。Windows 版的用法见 [README](README.md#windows)，设计见 [architecture.md](architecture.md)。

## 部署

需要 GNU/Linux 主机（脚本使用 GNU coreutils 和 sed）、Docker（含 Compose）和 git；`scripts/` 里的脚本另外需要 bash、curl 和 python3，当前用户也要能运行 `docker`。

第一次部署：

```bash
git clone https://github.com/ACaccel/lightnovel-epub-hub.git
cd lightnovel-epub-hub
scripts/deploy.sh
```

`deploy.sh` 会构建镜像、跑 smoke test、创建 `data/`、启动服务，并等它开始响应。完成后在主机的浏览器打开 `http://127.0.0.1:8445`。

- **smoke test 会连接到两个网站**各查一本书。网站暂时连不上时，加上 `--offline` 只跑离线检查。
- **`data/` 由脚本创建**，服务以这个文件夹所有者的身份运行，所以文件属于执行脚本的用户，不需要特定的 uid。脚本把 uid 和 gid 写进 `.env`（`APP_UID`、`APP_GID`；已列入 `.gitignore`），之后直接执行 `docker compose up -d` 也会沿用。以 root 执行脚本时，服务改用 uid 1000，不以 root 运行。
- **`data/` 属于 root 时**（服务在文件夹创建前就被启动过，Docker 会以 root 创建它），脚本会先把它交还给执行脚本的用户。
- **不用脚本**也可以：`mkdir -p data && docker compose up -d --build`。没有 `.env` 时服务以 uid 1000 运行，`data/` 必须属于这个 uid；不符时先运行一次脚本，或自己在 `.env` 写入 `APP_UID` 和 `APP_GID`。这样会直接重建 `:current`，不保留 `:previous`，之后的[回滚](#回滚)会回到更早的镜像。
- **rootless Docker** 未支持：容器里的普通用户对不上主机的用户，脚本的写入检查会失败并停下来。
- **第一次启动**会导入内附的书目快照（`seed/catalog.json.gz`），所以马上能搜索；接着在后台把书目更新到最新，界面顶端会显示进度。快照较旧时这次更新要数小时，期间搜索照常可用（规则见[架构](architecture.md#需要知道的行为)）。没有快照文件时改为从网站创建书目，完成前搜索结果不完整。

没有登录机制：服务只绑定本机回环地址，其他设备要通过下面两种方式之一连接。

### 从其他设备使用

有 [Tailscale](https://tailscale.com/) 时，把服务提供给自己的 tailnet：

```bash
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

再把 tailnet 名称加进项目文件夹的 `.env`，然后运行 `scripts/deploy.sh`（或 `docker compose up -d`）让它生效：

```bash
echo 'ALLOWED_HOSTS=<host>.<tailnet>.ts.net' >> .env
```

主端口只接受本机名称和 `ALLOWED_HOSTS` 列出的名称，没有列出时经 tailnet 的连接会得到 403（原因见[架构](architecture.md#关键决策)）。

界面网址是 `https://<host>.<tailnet>.ts.net:8445`，OPDS 书目是同一地址的 `/opds/tw` 和 `/opds/cn`，在外面的网络也能用。访问控制交给 tailnet。

### 没有 Tailscale 时

管理界面没有登录机制，所以 8445 维持只在回环地址发布，界面在主机上用 `http://127.0.0.1:8445` 打开。

要让同一个局域网上的阅读器抓书，另开只读端口：它只提供 `/opds` 和书库文件下载，没有界面和 API，也不接受 `GET`、`HEAD` 以外的请求。在 `compose.yaml` 旁边创建 `compose.override.yaml`（Compose 会自动合并；已列入 `.gitignore`，不影响更新）：

```yaml
services:
  app:
    environment:
      OPDS_PORT: "8446"
      OPDS_PASSWORD: ${OPDS_PASSWORD}   # 值写在 .env；不需要密码就删掉这行
      OPDS_URL: "http://192.168.1.10:8446"   # 阅读器连到这台主机的地址，显示在设置窗口
    ports:
      - "192.168.1.10:8446:8446"   # 换成主机的局域网 IP
```

密码写在 `.env`（`OPDS_PASSWORD=<至少 8 个字符>`），Compose 会代入，密码就不会出现在 override 文件里。`docker compose up -d` 之后，在阅读器加入 `http://192.168.1.10:8446/opds/tw`（简体用 `/opds/cn`）。设置窗口的“阅读器书目”会显示这个网址，可以直接复制；没有设置 `OPDS_URL` 时，主机地址的部分要自己代换。

- **密码**：HTTP Basic 验证，填在阅读器书目设置的密码栏，账号栏任意。同一个地址一分钟内猜错 10 次，就要等这一分钟过去。不设密码时，同一个网络上的任何设备都能读取书目和文件（其他网站的网页也可能读到，见[架构](architecture.md#需要知道的行为)），但无法修改任何东西。
- **明文 HTTP**：密码和文件都以明文发送，同一个网络上能监听流量的设备看得到密码。只在信任的局域网使用，也不要和其他服务共用这个密码。要从外面的网络访问，请用 VPN，或在前面放提供 HTTPS 的反向代理并转发到这个端口。
- **防火墙**：Docker 发布的端口由 Docker 自己设置转发规则，不经过 ufw 等主机防火墙的一般规则，所以不需要另外开放端口，也不能靠 ufw 挡住它。开放范围由发布地址决定：写主机的局域网 IP（主机的 IP 要固定，否则容器会启动失败）。主机有公网 IP 时不要写成 `"8446:8446"`，那等于对所有网络开放。
- **封面**：这个端口只提供文件内嵌的封面；没有内嵌封面的文件在阅读器里不显示封面。
- 这个端口不检查 `Host`，所以不需要 `ALLOWED_HOSTS`。有 Tailscale 的部署不需要它，两种方式也可以同时使用。

### 更新

```bash
git pull
scripts/deploy.sh
```

脚本做的事和第一次部署相同，并降低出错风险：

1. 构建候选镜像 `lightnovel-epub-hub:candidate`，运行中的服务不受影响。
2. 对候选镜像跑 smoke test（每个引擎的离线 selftest、每个来源实际查一本书、OpenCC、SQLite、书目快照）。失败就停在这里。
3. 把运行中的镜像保留为 `:previous`，供[回滚](#回滚)使用；运行中的就是候选镜像本身，或仍标为 `:failed`（上次切换失败或中断）时不保留，所以 `:previous` 一定是响应过的镜像。
4. 把候选镜像升为 `:current`，并以它重启服务。
5. 等服务响应 `/api/status`。新镜像在切换前先标为 `:failed`，服务响应后才移除标记，所以等待中途被中断也不会让没响应过的镜像成为 `:previous`。一分钟内没有响应时，脚本自己换回 `:previous` 并再等一次。

| 退出码 | 状态 |
|---|---|
| 0 | 服务运行新的镜像 |
| 1 | 在切换前停止，服务没有变动 |
| 3 | 新镜像没有响应，服务已换回 `:previous` |
| 4 | 新镜像没有响应，`:previous` 也没有响应（看 `docker compose logs`） |
| 5 | 新镜像没有响应，也没有 `:previous` 可换回，服务留在新镜像 |

切换会重启服务，所以有下载正在运行，或读不到 `/api/jobs` 的任务列表（连接被拒，也就是服务没在运行，则不算）时，脚本会拒绝切换；请等下载完成，或加上 `--force`。`scripts/deploy.sh --check` 只检查这一点，并忽略 `--force`。服务不在 `http://127.0.0.1:8445` 时，用 `SERVICE_URL` 指定地址。

重启会中断运行中的下载，服务回来后会接着下载（规则见[架构](architecture.md#需要知道的行为)）。需要的话，请在队列闲置时部署，或先全部暂停下载。

CI（`.github/workflows/ci.yml`）在 push 到 `main`、推送 `v*` tag 和 pull request 时运行 `scripts/check.sh --ci`，和本机的检查相同（见 [README](README.md#开发)）。其中的 smoke test 加上 `--offline`：网站可能屏蔽 GitHub 托管的运行环境，所以实际查书只在部署时跑。

compose 服务以丢弃所有 capabilities、`no-new-privileges`、2 GB 内存上限、最多 512 个进程的方式运行；大型任务被终止时，在 `compose.override.yaml` 调高 `mem_limit`。健康检查用镜像里的 `python3` 调用 `/api/status`（镜像没有 curl；端口跟着 `PORT`），服务器有响应时 `docker ps` 显示 `healthy`；与[监控](#监控)的检查一致，来源失效不会让它变成 unhealthy。设置在下次 `docker compose up -d` 生效。

## 数据

所有数据都在 `./data`（挂载到 `/data`）：

| 路径 | 内容 |
|---|---|
| `app.db` | SQLite：书目、任务、下载、探查、设置 |
| `library/繁體/<書名>/`、`library/简体/<书名>/` | EPUB，名称用各自的字形。旧版配置会在启动时搬过来。 |
| `jobs/<id>/` | 下载任务日志，保留 7 天 |
| `transfer/` | 上传后等待确认的导入文件、上次导入前保存的数据库、临时的导出文件 |
| `cache/`、`logs/` | 缓存与日志 |

搬移或备份数据时，在设置窗口按“导出”（数据库，可选择包含书库文件），再到另一边按“导入”。导入会先列出文件内容，套用时先保存目前的数据库再取代，并补上还没有的书库文件，已有的文件保留不动。数据库记录的文件路径若指向书库以外，整份导入文件会被拒绝。“还原到导入前”会还原保存的数据库，并删除导入加入的文件；只能还原最近一次导入。有下载进行中时无法导入；任务编号会改变，所以下载任务日志会清空。导入文件的大小上限由 `IMPORT_MAX_BYTES` 设置（默认不限制）。

也可以直接复制 `data/`：先 `docker compose down` 停止服务，复制整个文件夹；还原时把它放回项目文件夹的 `data/`，再运行 `scripts/deploy.sh`。

## 设置

服务器启动时读取并检查所有变量。值为空字符串时视同没有设置。有任何错误时，服务器在 stderr 打印出 `Invalid configuration:` 和每一项错误，并以退出码 78 停止。

| 变量 | 默认值 | 用途与规则 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | 监听地址（IP 地址或主机名称）与端口（1–65535） |
| `ALLOWED_HOSTS` | 未设置 | 主端口除了 `127.0.0.1`、`localhost`、`[::1]` 之外接受的 `Host` 名称，以逗号分隔，不含端口，不分大小写；IPv6 地址可加或不加方括号。经 tailnet 或其他名称连接时必须设置（见[从其他设备使用](#从其他设备使用)） |
| `DATA_DIR` | `data` | 数据文件夹；不存在时创建，必须可写 |
| `WEB_DIR` / `ENGINES_DIR` | `web` / `engines` | 界面与引擎的文件夹，必须存在 |
| `JOB_BIN` | `dart run bin/job.dart` | 下载任务的可执行文件；有设置时必须存在 |
| `OPENCC_BIN` | `opencc` | OpenCC 命令：命令名称或绝对路径，不接受相对路径；启动时运行一次确认可用 |
| `CATALOG_SEED` | `seed/catalog.json.gz` | 内附书目快照的路径；有设置时文件必须存在。默认的文件不存在时，改为从网站创建书目 |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | 由镜像提供 | 界面显示的上游固定版本；设置了文件时必须存在 |
| `UPSTREAM_CHECK` | `1` | `0` 禁用每日上游版本检查；只接受 `0` 或 `1` |
| `IMPORT_MAX_BYTES` | 未设置（不限制） | 导入文件的大小上限，以字节为单位的正整数；超过时返回 413 |
| `WENKU8_COOKIE` | 未设置 | 登录 wenku8 后浏览器发送的 Cookie 字符串。目前不需要；wenku8 要求登录时，错误消息会提示设置它 |
| `OPDS_PORT` | 未设置 | 选用；只读端口，只提供阅读器书目和书库文件（见[没有 Tailscale 时](#没有-tailscale-时)）。不能与 `PORT` 相同 |
| `OPDS_PASSWORD` | 未设置 | 选用；只读端口要求的密码，至少 8 个字符，需要同时设置 `OPDS_PORT` |
| `OPDS_URL` | 未设置 | 选用；其他设备连到只读端口的地址（`http://<主机 IP>:<端口>`，不含路径），只用来在设置窗口显示完整的书目网址，需要同时设置 `OPDS_PORT` |
| `APP_UPDATE_URL` | GitHub `releases/latest` | Windows 版：更新检查读取的发布信息网址（http 或 https），让测试改读另一个 GitHub API 格式的来源 |

- **Docker**：`ALLOWED_HOSTS` 和 `WENKU8_COOKIE` 写在 `.env`，`compose.yaml` 会转给服务；其他变量写在 `compose.override.yaml` 的 `environment:`。镜像另外设置 `HOST=0.0.0.0`、`DATA_DIR=/data`、`WEB_DIR=/app/web`、`JOB_BIN=/app/bin/job`、`ENGINES_DIR=/app/engines`、`CATALOG_SEED=/app/seed/catalog.json.gz` 和 `UPSTREAM_VERSION_FILE=/app/UPSTREAM_VERSION`。
- **Windows 文件夹**会改变默认值（见[文件夹的内容](#文件夹的内容)）。

## 监控

监控工具可以轮询 `/api/status`。来源故障时这个端点仍返回 200：监控工具通常只看响应代码，而重启服务修不好网站。来源故障或有较新的上游版本时，界面会显示横幅。

端点返回的字段：

- `indexes`、`sources`、`engines`、`settings`、`counts`。
- `upstream`：顶层是 bilinovel 引擎的 `current`、`latest`、`updateAvailable`、`checkedAt`；`engines` 按引擎列出同样的字段，另有 `name` 和 `repo`。
- `health`：每个来源的 `ok`、`since`、`reason` 和 `checkedAt`（判定方式见 [architecture.md](architecture.md#需要知道的行为)）。
- `bundle`：服务版为 false；Windows 版另有 `library` 和 `appUpdate`。
- `readerPort`：启用只读端口时才有；设置 `OPDS_URL` 时另有 `readerUrl`。

服务器的输出用 `docker compose logs` 查看，设置错误（退出码 78）的消息也在这里；设置错误时容器会不断重启。下载任务的日志在 `data/jobs/<id>/`。

## 升级引擎

```bash
scripts/update.sh bilinovel v0.2.53   # 或：scripts/update.sh wenku8 <commit>
git push
```

Dart 引擎的 ref 是 `vX.Y.Z` 形式的 tag，Python 引擎的 ref 必须是完整的 40 位十六进制 commit。版本固定的文件有未提交的变更时，脚本拒绝运行。

1. 固定新版本。Dart 引擎还会在工具链镜像里运行 `dart analyze` 和 `dart test`（不联网），并重新生成 `THIRD_PARTY_NOTICES`。
2. 用 `deploy.sh` 部署（[更新](#更新)的全部步骤）。
3. 成功后替镜像加上 `lightnovel-epub-hub:<engine>-<ref 前 12 码>` 标签，用 `scripts/gitleaks.sh --staged` 扫描后 commit 固定结果。

- **失败时**：切换前任何一步失败，就还原固定，服务不动。`deploy.sh` 换回上一版时（退出码 3、4），同样还原固定并说明服务目前的状态。没有上一版可换回时（退出码 5），服务留在新版本，固定保留但不 commit。
- **下载运行中**：切换会重启服务，所以和 `deploy.sh` 一样会停下来；请等它完成，或加上 `--force`（`scripts/update.sh --force <engine> <ref>`）。`SERVICE_URL` 可指定服务的地址。
- 上游改了接口时，只改该引擎的适配器（[engines.md](engines.md)）。

## 回滚

```bash
scripts/rollback.sh
```

把 `lightnovel-epub-hub:current` 指回 `:previous`，不构建直接重启，并等服务响应 `/api/status`。被取代的镜像保留为 `:rolled-back`；`:rolled-back` 原本指向另一个镜像时，脚本会打印出它的 ID，那个镜像要等清理才会消失。

- **下载运行中时拒绝运行**，和 `deploy.sh` 相同；加上 `--force` 仍会回滚。
- `:previous` 不存在，或就是服务正在用的镜像时，脚本拒绝运行。
- 回滚不会动 `data/`，也没有备份数据。新版本可能已经升级了数据库结构，旧版会直接在新结构上运行，结果未验证；更新会改变数据库结构的版本前，先在设置窗口导出一份数据（见[数据](#数据)）。
- `update.sh` 生成的固定 commit 会留着；若不想再试那个上游版本，用 `git revert` 还原。

## 移除

在项目文件夹里执行：

```bash
sudo tailscale serve --https=8445 off   # 有用 Tailscale 时
docker compose down --rmi all
docker images 'lightnovel-epub-hub*' --format '{{.Repository}}:{{.Tag}}' | xargs -r docker image rm
cd .. && rm -rf lightnovel-epub-hub   # 包含已下载的 EPUB
```

第三行删除这个项目的所有镜像标签（`-dev`、`:candidate`、`:previous`、`:failed`、`:rolled-back`、`:check` 和 `:<engine>-<ref>`）。运行过 `scripts/check.sh` 时，检查工具的镜像（Biome、ruff、shellcheck、actionlint、gitleaks、Playwright）也还在，用 `docker image ls` 找出后删除。

## Windows 版构建

`scripts/build-windows.ps1` 生成 `dist\lightnovel-epub-hub\` 和 `dist\lightnovel-epub-hub-<version>-windows-x64.zip`。在 Windows 上运行，需要 PowerShell 5.1 以上，以及 `PATH` 里的 Dart SDK、.NET SDK 8 以上、Python 3.13 和 git。

### 构建步骤

1. 编译服务器、job 和 bilinovel 引擎。
2. 从 `packaging/windows/app/` 构建应用程序窗口（NuGet 按 `packages.lock.json` 以锁定模式还原）。
3. 取得固定版本的 wenku8 上游，并把依赖包装进 embeddable Python（`--require-hashes`）。
4. 加入 OpenCC 和它需要的 Microsoft C++ 运行时 DLL。
5. 复制 `web\`（不含 `web\dev\`）、`seed\`、`README.txt`、`README.zh-CN.txt`、`LICENSE` 和 `THIRD_PARTY_NOTICES`，写入 `VERSION` 并打包 zip。

- **版本号**：`-Version` 会把版本号写进 `VERSION`、应用程序窗口的 exe 和 zip 文件名；没有指定时标示 0.0.0。
- **C++ 运行时 DLL**：`-VcRuntimeDir` 指定放这些 DLL 的文件夹；没指定时从 Visual Studio 的可再发行文件夹和 `System32` 中取最新的版本。DLL 必须有 Microsoft 签名，版本也不能比编译 OpenCC 的工具集旧（从 `opencc.exe` 读出）；版本太旧时 OpenCC 会因访问冲突而崩溃。
- **下载文件**：Python 和 OpenCC 的下载文件会比对固定的 SHA-256，并缓存在 `dist\cache\`。
- **zip 内的路径**以 `/` 分隔；遇到非 ASCII 的文件名时脚本会中止，让每种解压工具看到的文件名都一样。

### Windows 的 CI

CI 的 `windows` 任务运行 `scripts/check-windows.ps1`，在 Windows VM 里也能用同一条命令（`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-windows.ps1`）。它按顺序运行：

1. 构建（`build-windows.ps1`；`-Version` 会转给它）。
2. `dart test`，使用构建出的 OpenCC。
3. `bin\smoke.exe --offline`。
4. `scripts\test-windows-update.ps1`：以构建出的窗口 exe 当更新程序，用真实的 `--apply-update` 参数，对程序换成替身的假文件夹做换文件和还原。`-App` 可以指定任何一个构建。

zip 保留为 artifact 14 天；推送版本 tag 时还会把它发布成 release（见[发布版本](#发布版本)）。

### 文件夹的内容

用户运行 `lightnovel-epub-hub.exe`；`README.txt`（简体版是 `README.zh-CN.txt`）说明 SmartScreen、缩到通知区域、数据文件夹、更新和移除。

| 路径 | 内容 |
|---|---|
| `data\logs\server.log` | 窗口写入的服务器输出 |
| `data\window.json` | 窗口偏好设置 |
| `data\webview\` | WebView2 的配置文件 |
| `data\library.json` | 在设置里选的书库文件夹（`{"dir": "D:\\輕小說"}`，搬移期间另有 `"moving"`，搬到另一个磁盘后删除旧文件期间另有 `"leaving"`）；没有这个文件时，书库在 `data\library\` |

- **设置的默认值**：在文件夹内，[设置](#设置)表中的默认值改用文件夹自己的 `data\`、`web\`、`engines\`、`seed\`、`bin\job.exe` 和 `opencc\`。`HOST` 固定为 `127.0.0.1`，上游版本检查关闭；有设置 `HOST`、`OPDS_PORT`、`OPDS_PASSWORD`、`OPDS_URL` 或 `UPSTREAM_CHECK` 时，服务器忽略它们并在 stderr 警告。缺少 `VERSION` 文件时以 0.0.0 运行。环境变量仍可覆写路径。
- **登录时自动启动**：用户级的 Run 项 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\lightnovel-epub-hub`，以 `--background` 启动程序（只有通知区域图标，第一次打开窗口时才加载网页）。
- **书库文件夹不存在**（例如外置硬盘没接上）：界面会显示横幅，队列中的下载会等待，每 30 秒再检查一次。
- **排查**：`bin\server.exe` 仍可单独在控制台运行（这时会打开默认浏览器），窗口出问题时可以用来排查。

### 程序内更新

窗口提供从最新 release 一键更新：每天检查（设置里可以关闭），由服务器下载并核对 SHA-256，由窗口安装并重新启动，新版没有正常启动就还原（机制见[架构](architecture.md#windows-版的软件更新)）。

- 0.0.0 的构建只在用户要求时检查。
- 用户无法写入的文件夹（Program Files）改为提供下载页。
- 更新程序（`Updater.cs`）的修正要晚一个版本才对用户生效，因为运行更新的是被换掉的那个版本。
- `README.txt` 说明更新中断时怎么恢复（把 release 解压后覆盖到文件夹，保留 `data\`），以及怎么还原 `data\update\app.db.bak`。

## 发布版本

版本号格式是 `vMAJOR.MINOR.PATCH`，开发阶段用 0.x。[CHANGELOG.md](CHANGELOG.md) 是发布说明的唯一来源，以繁體中文撰写，写给看 release 页面的人读；tag 消息照抄该版本的段落，它也会显示在 Windows 版的更新对话框里。

1. 在已部署的主机上运行 `scripts/export-catalog.sh` 更新书目快照，提交并推送。
2. 在 `CHANGELOG.md` 和 `docs/zh-CN/CHANGELOG.md` 把“未发布”的内容移到新的 `## vX.Y.Z` 段落（标题下一行写发布日期），提交到 `main` 并推送，等 CI 通过。
3. 从该段落打一个 annotated tag 并推送：

```bash
awk -v h='## vX.Y.Z' '$0 == h { f = 1; next } /^## / { f = 0 } f' CHANGELOG.md > notes.md
git tag -a vX.Y.Z -F notes.md
git push origin vX.Y.Z
```

CI 会对这个 tag 跑完所有检查，用这个版本号构建 Windows zip，再由 `release` 任务发布一个附上 zip 的 GitHub release。`release` 任务在发布前确认：tag 名称符合 `vX.Y.Z`、tag 所在的 commit 在 `main` 上、`CHANGELOG.md` 有一行 `## vX.Y.Z`，而且是 annotated tag（没有消息的 lightweight tag 会失败）。

- **`notes.md`** 已列入 `.gitignore`。
- **文件名与网址**：zip 文件名带有版本号（`lightnovel-epub-hub-X.Y.Z-windows-x64.zip`）；`https://github.com/ACaccel/lightnovel-epub-hub/releases/latest` 永远打开最新的 release。
- **发布失败时**，先在 GitHub 删掉该 release 和 tag，修正原因后再打一次 tag。
- **不要手动替换已发布的文件**，请改为发布新版本：已安装的 Windows 版通过 `releases/latest` 找到新版，并用 GitHub 为文件列出的 `digest` 核对 zip。
- Docker 部署不受影响，它是从工作目录构建的。

## 固定的输入

下列输入都固定版本，重建时取用相同的版本。例外是 Debian 的 apt 包（`Dockerfile`、`docker/dev.Dockerfile`）不固定版本，因为旧版会从镜像站消失，重建时会装到当时的版本；Windows CI 的 Python（`3.13`）和 .NET SDK（`8.0.x`）也不固定补丁版本。

| 输入 | 位置 | 更新方式 |
|---|---|---|
| GitHub Actions | `ci.yml` 的 `uses:`：完整 commit SHA，版本写在行尾注释 | `gh api repos/<owner>/<repo>/commits/<tag> --jq .sha`，两处一起换 |
| Dart 基底镜像 | `Dockerfile` 与 `docker/dev.Dockerfile`：同一个 `dart:stable@sha256:...`；两者不同时 `scripts/check.sh` 和 `update.sh` 都会失败 | 拉新的 `dart:stable`，把新 digest 填进两处 |
| Windows CI 的 Dart | `windows` 任务里 `setup-dart` 的 `sdk:`（3.14.2）；`scripts/check.sh` 确认它和镜像里的 Dart 版本相同。`pubspec.yaml` 只设下限（`^3.11.0`） | 随 Dart 镜像一起换 |
| Dart 包 | `pubspec.lock`；CI、镜像与 Windows 构建都运行 `dart pub get --enforce-lockfile`，固定文件不符就失败，不会重新解析 | `scripts/dart.sh pub get`，再重新生成[第三方声明](#第三方声明) |
| Python 包 | `engines/wenku8/requirements.txt`：版本加上 Linux（x86_64、aarch64）与 Windows wheel 的 SHA-256；pip 以 `--require-hashes` 且只装 wheel | 改版本或更新哈希时，替每个平台的 wheel 算哈希（各平台运行 `pip download --no-deps --only-binary=:all:`，再 `sha256sum`） |
| Debian 基底镜像、Windows 的 Python 与 OpenCC | `Dockerfile` 的 digest；`build-windows.ps1` 的版本与 SHA-256 | digest 或版本与哈希一起改 |
| 检查工具（Biome、ruff、shellcheck、actionlint、gitleaks、Playwright） | `scripts/check.sh`、`scripts/test-web.sh` 和 `scripts/gitleaks.sh` 里的 `标签@sha256:...` | 标签和 digest 一起改（`docker buildx imagetools inspect <标签>` 会列出 digest），再运行 `scripts/check.sh`。Playwright 的标签版本要和 `test/browser/requirements.txt` 相同，不同时 `test-web.sh` 会失败 |

不使用 Dependabot，因为它会自行开 pull request；有安全公告或需要新功能时，再手动更新。CI 在同一个 ref 有较新的 push 时，会取消进行中的运行；tag 的运行不会被取消，因为它负责发布。

## 第三方声明

`THIRD_PARTY_NOTICES` 列出随附的第三方软件与许可全文。镜像把它放在 `/app/THIRD_PARTY_NOTICES`，Windows zip 放在根目录（`scripts/build-windows.ps1` 负责复制）。

- **`DART PACKAGES` 标记之间的段落**由 `pubspec.lock` 生成：锁文件变动后，运行 `scripts/third-party-notices.sh` 并提交结果（Dart 引擎由 `update.sh` 升级时会自动做）。脚本自己构建工具链镜像，另外需要主机的 python3。`scripts/check.sh` 以 `--check` 运行它，段落过期时检查失败。
- **其余内容手写**：引擎的 requirements、引擎上游、`build-windows.ps1` 里的 OpenCC 或 Python 版本、WebView2 软件包、内附的 opencc-js 有变动时，依该版本的许可文本更新对应区块。
