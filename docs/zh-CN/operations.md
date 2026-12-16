# 运维

[繁體中文](../operations.md) | 简体中文

如何部署、设置、监控、升级和移除这项服务（Docker 版；Windows 版的用法见 [README](README.md#windows)）。设计见 [architecture.md](architecture.md)。

## 部署

需要 Docker（含 Compose）和 git；`scripts/` 里的脚本另外需要 bash、curl 和 python3。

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
- **不用脚本**也可以：`mkdir -p data && docker compose up -d --build`。没有 `.env` 时服务以 uid 1000 运行，`data/` 必须属于这个 uid；不符时先执行一次脚本，或自己在 `.env` 写入 `APP_UID` 和 `APP_GID`。
- **rootless Docker** 未支持：容器里的普通用户对不上主机的用户，脚本的写入检查会失败并停下来。
- **第一次启动**会导入内附的书目快照（`seed/catalog.json.gz`），所以马上能搜索；接着在后台把书目更新到最新，界面顶部会显示进度。快照超过 7 天时，这次更新会完整重读两个网站，需要数小时，期间搜索照常可用。没有快照文件时改为从网站建立书目，完成前搜索结果不完整。

没有登录机制：服务只绑定本机回环地址，其他设备要通过下面两种方式之一连接。

### 从其他设备使用

有 [Tailscale](https://tailscale.com/) 时，把服务提供给自己的 tailnet：

```bash
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

界面网址是 `https://<host>.<tailnet>.ts.net:8445`，OPDS 书目是同一地址的 `/opds/tw` 和 `/opds/cn`，在外面的网络也能用。访问控制交给 tailnet。

### 没有 Tailscale 时

管理界面没有登录机制，所以 8445 维持只在回环地址发布，界面在主机上用 `http://127.0.0.1:8445` 打开。

要让同一个局域网上的阅读器抓书，另开只读端口：它只提供 `/opds` 和书库文件下载，没有界面和 API，也不接受 `GET`、`HEAD` 以外的请求。在 `compose.yaml` 旁边创建 `compose.override.yaml`（Compose 会自动合并；已列入 `.gitignore`，不影响更新）：

```yaml
services:
  app:
    environment:
      OPDS_PORT: "8446"
      OPDS_PASSWORD: "<至少 8 个字符>"   # 不需要密码就删掉这行
      OPDS_URL: "http://192.168.1.10:8446"   # 阅读器连到这台主机的地址，显示在设置窗口
    ports:
      - "192.168.1.10:8446:8446"   # 换成主机的局域网 IP
```

`docker compose up -d` 之后，在阅读器添加 `http://192.168.1.10:8446/opds/tw`（简体用 `/opds/cn`）。设置窗口的“阅读器书目”会显示这个网址，可以直接复制；没有设置 `OPDS_URL` 时，主机地址的部分要自己替换。

- **密码**：HTTP Basic 验证，填在阅读器书目设置的密码栏，帐号栏任意。同一个地址一分钟内猜错 10 次，就要等这一分钟过去。不设密码时，同一个网络上的任何设备（以及它们打开的网页）都能读取书目和文件，但无法修改任何东西。
- **防火墙**：Docker 发布的端口由 Docker 自己设置转发规则，不经过 ufw 等主机防火墙的一般规则，所以不需要另外开放端口，也不能靠 ufw 挡住它。开放范围由发布地址决定：写主机的局域网 IP（主机的 IP 要固定，否则容器会启动失败）。主机有公网 IP 时不要写成 `"8446:8446"`，那等于对所有网络开放。
- **明文 HTTP**：只适合信任的局域网。要从外面的网络访问，请用 VPN，或在前面放提供 HTTPS 的反向代理并转发到这个端口。
- **封面**：这个端口只提供文件内嵌的封面；没有内嵌封面的文件在阅读器里不显示封面。
- 有 Tailscale 的部署不需要它，两种方式也可以同时使用。Windows 版不提供。

### 更新

```bash
git pull
scripts/deploy.sh
```

脚本做的事和第一次部署相同，并降低出错风险：

1. 构建候选镜像 `lightnovel-epub-hub:candidate`，运行中的服务不受影响。
2. 对候选镜像跑 smoke test（每个引擎的离线 selftest、每个来源实际查一本书、OpenCC、SQLite）。失败就停在这里。
3. 把运行中的镜像保留为 `:previous`，供[复原](#复原)使用。
4. 把候选镜像升为 `:current`，并以它重启服务。
5. 等服务响应 `/api/status`；一分钟内没有响应就以错误结束。

切换会重启服务，所以有下载正在运行时，脚本会拒绝执行（排队和暂停的下载重启后会保留）；请等它完成，或加上 `--force`。`scripts/deploy.sh --check` 只检查这一点。服务不在 `http://127.0.0.1:8445` 时，用 `SERVICE_URL` 指定地址。

CI（`.github/workflows/ci.yml`）在每次 push 时执行 `scripts/check.sh --ci`，和本机的检查相同（见 [README](README.md#开发)）。其中的 smoke test 加上 `--offline`：网站可能屏蔽 GitHub 托管的运行环境，所以实际查书只在部署时跑。

compose 服务以丢弃所有 capabilities、`no-new-privileges`、2 GB 内存上限、最多 512 个进程的方式运行；大型任务被终止时，到 `compose.yaml` 调高 `mem_limit`。健康检查用镜像里的 `python3` 调用 `/api/status`（镜像没有 curl），服务器有回应时 `docker ps` 显示 `healthy`；与[监控](#监控)的检查一致，来源失效不会让它变成 unhealthy。设置在下次 `docker compose up -d` 生效。

重启会中断运行中的下载。服务回来后，下载会从第一个未完成的卷继续；合并成单一文件的工作则整本重下。需要的话，请在队列闲置时部署，或先全部暂停下载（暂停在重启后仍然有效）。

## 数据

所有数据都在 `./data`（挂载到 `/data`）：

| 路径 | 内容 |
|---|---|
| `app.db` | SQLite：书目、工作、下载、探查、设置 |
| `library/繁體/<書名>/`、`library/简体/<书名>/` | EPUB，名称用各自的字形。旧版配置会在启动时搬过来。 |
| `jobs/<id>/` | 下载工作日志，保留 7 天 |
| `transfer/` | 上传后等待确认的导入文件、上次导入前保存的数据库、临时的导出文件 |
| `cache/`、`logs/` | 缓存与日志 |

迁移或备份数据时，在设置窗口点「导出」（数据库，可选择包含书库文件），再到另一边点「导入」。导入会先列出文件内容，应用时先保存当前的数据库再替换，并补上还没有的书库文件，已有的文件保持不动。数据库记录的文件路径若指向书库以外，整份导入文件会被拒绝。「还原到导入前」会还原保存的数据库，并删除导入加入的文件；只能还原最近一次导入。有下载进行中时无法导入；任务编号会改变，所以下载工作日志会清空。停止服务后直接复制 `data/` 也可以。

## 设置

启动时读取；值无效时服务器会以结束码 78 停止。

| 变量 | 默认值 | 用途 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | 监听地址（镜像：`0.0.0.0`） |
| `DATA_DIR` / `WEB_DIR` / `ENGINES_DIR` | `data` / `web` / `engines` | 路径 |
| `JOB_BIN` | `dart run bin/job.dart` | 下载工作运行档 |
| `WENKU8_COOKIE` | 未设置 | 选用；下载不需要 |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | 由镜像提供 | 界面显示的上游固定版本 |
| `UPSTREAM_CHECK` | 打开 | 设为 `0` 禁用每日上游版本检查 |
| `OPENCC_BIN` | `opencc` | OpenCC 命令 |
| `CATALOG_SEED` | `seed/catalog.json.gz`（镜像：`/app/seed/catalog.json.gz`） | 内附书目快照的路径；文件不存在时从网站建立书目 |
| `OPDS_PORT` | 未设置 | 选用；只读端口，只提供阅读器书目和书库文件（见[没有 Tailscale 时](#没有-tailscale-时)）。不能与 `PORT` 相同 |
| `OPDS_PASSWORD` | 未设置 | 选用；只读端口要求的密码，至少 8 个字符，需要同时设置 `OPDS_PORT` |
| `OPDS_URL` | 未设置 | 选用；其他设备连到只读端口的地址（`http://<主机 IP>:<端口>`，不含路径），只用来在设置窗口显示完整的书目网址，需要同时设置 `OPDS_PORT` |
| `APP_UPDATE_URL` | GitHub `releases/latest` | Windows 版：更新检查读取的发布信息网址（测试用） |

Windows 文件夹会改变这些默认值（见 [Windows 版构建](#windows-版构建)）。

## Windows 版构建

`scripts/build-windows.ps1` 产生 `dist\lightnovel-epub-hub\` 和 `dist\lightnovel-epub-hub-<version>-windows-x64.zip`。在 Windows 上运行，需要 PowerShell 5.1 以上，以及 `PATH` 里的 Dart SDK、.NET SDK 8 以上、Python 3.13 和 git。

### 构建步骤

1. 编译服务器、job 和 bilinovel 引擎。
2. 从 `packaging/windows/app/` 构建应用程序窗口（NuGet 依 `packages.lock.json` 以锁定模式还原）。
3. 取得固定版本的 wenku8 上游，并把依赖包装进 embeddable Python。
4. 加入 OpenCC 和它需要的 Microsoft C++ 运行时 DLL。
5. 写入 `VERSION` 并打包 zip。

- **版本号**：`-Version` 会把版本号写进 `VERSION`、应用程序窗口的 exe 和 zip 文件名；没有指定时标示 0.0.0。
- **C++ 运行时 DLL**：`-VcRuntimeDir` 指定放这些 DLL 的文件夹；没指定时从 Visual Studio 的可再发行文件夹和 `System32` 中取最新的版本。DLL 必须有 Microsoft 签名，版本也不能比编译 OpenCC 的工具集旧（从 `opencc.exe` 读出）；版本太旧时 OpenCC 会因访问冲突而崩溃。
- **下载文件**：Python 和 OpenCC 的下载文件会比对固定的 SHA-256，并缓存在 `dist\cache\`。
- **zip 内的路径**以 `/` 分隔；遇到非 ASCII 的文件名时脚本会中止，让每种解压工具看到的文件名都一样。

### Windows 的 CI

CI 的 `windows` 任务依次执行：

1. 构建。
2. `dart test`。
3. `bin\smoke.exe --offline`。
4. `scripts\test-windows-update.ps1`：以构建出的窗口 exe 作为更新程序，用真实的 `--apply-update` 参数，对程序换成替身的假文件夹做替换和回滚。`-App` 可以指定任何一个构建，例如在 Windows VM 里。

zip 保留为 artifact 14 天；推送版本 tag 时还会把它发布成 release（见[发布版本](#发布版本)）。

### 文件夹的内容

用户运行 `lightnovel-epub-hub.exe`；`README.txt` 说明 SmartScreen、缩到通知区域、数据文件夹、更新和移除。

| 路径 | 内容 |
|---|---|
| `data\logs\server.log` | 窗口写入的服务器输出 |
| `data\window.json` | 窗口偏好设置 |
| `data\webview\` | WebView2 的配置文件 |
| `data\library.json` | 在设置里选的书库文件夹（`{"dir": "D:\\輕小說"}`，搬移期间另有 `"moving"`）；没有这个文件时，书库在 `data\library\` |

- **设置的默认值**：在文件夹内，[设置](#设置)表中的默认值改用文件夹自己的 `data\`、`web\`、`engines\`、`bin\job.exe` 和 `opencc\`；`HOST` 固定为 `127.0.0.1`，`Host` 标头不是本机名称的请求回 403，上游版本检查关闭。环境变量仍可覆盖路径。
- **登录时自动启动**：用户级的 Run 项 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\lightnovel-epub-hub`，以 `--background` 启动程序（只有通知区域图标，第一次打开窗口时才加载网页）。
- **书库文件夹不存在**（例如外置硬盘没接上）：界面会显示横幅，队列中的下载会等待，每 30 秒再检查一次。
- **排查**：`bin\server.exe` 仍可单独在控制台运行（这时会打开默认浏览器），窗口出问题时可以用来排查。

### 程序内更新

窗口提供从最新 release 一键更新：每天检查（设置里可以关闭），由服务器下载并核对 SHA-256，由窗口安装并重新启动，新版没有正常启动就还原（机制见[架构](architecture.md#windows-版的软件更新)）。

- 0.0.0 的构建只在用户要求时检查。
- 用户无法写入的文件夹（Program Files）改为提供下载页。
- `APP_UPDATE_URL` 可以让检查改读另一个 GitHub API 格式的发布信息，供测试使用。
- v0.1.0 没有更新程序，用户要手动替换一次。
- 更新程序（`Updater.cs`）和回滚时保留日志的修正，要晚一个版本才对用户生效，因为运行它们的是被替换的那个版本。
- 回滚之后，`data\logs\update.log` 和 `server.prev.log` 留有失败那个版本的日志。
- `README.txt` 说明更新中断时怎么恢复（把 release 解压后覆盖到文件夹，保留 `data\`），以及怎么还原 `data\update\app.db.bak`。

## 发布版本

版本号格式是 `vMAJOR.MINOR.PATCH`，开发阶段用 0.x。

1. 在已部署的主机上运行 `scripts/export-catalog.sh` 更新书目快照，提交并推送。CI 连不到这两个网站，所以快照只能从有完整书目的部署导出。
2. 在 `main` 上挑一个 CI 通过的提交。
3. 打一个 annotated tag，tag 的消息就是 release notes。
4. 推送这个 tag。

```bash
git tag -a v0.1.0 -F notes.md
git push origin v0.1.0
```

CI 会对这个 tag 跑完所有检查，用这个版本号构建 Windows zip，再由 `release` 任务发布一个附上 zip 的 GitHub release。

- **tag 消息**就是项目的变更日志：没有 `CHANGELOG` 文件，所以要写给看 release 页面的人读，并用繁体中文撰写。它也会显示在更新对话框里。没有消息的 lightweight tag 会让 `release` 任务失败。
- **文件名与网址**：zip 文件名带有版本号（`lightnovel-epub-hub-0.1.0-windows-x64.zip`）；`https://github.com/ACaccel/lightnovel-epub-hub/releases/latest` 总是打开最新的 release。
- **发布失败时**，先在 GitHub 删掉该 release 和 tag，修正原因后再打一次 tag。
- **不要手动替换已发布的文件**，请改为发布新版本：已安装的 Windows 版通过 `releases/latest` 找到新版，并用 GitHub 为文件列出的 `digest` 核对 zip。
- Docker 部署不受影响，它是从工作目录构建的。

## 固定的输入

构建只使用已固定的输入，所以重建的结果相同：

| 输入 | 位置 | 更新方式 |
|---|---|---|
| GitHub Actions | `ci.yml` 的 `uses:`：完整 commit SHA，版本写在行尾注释 | `gh api repos/<owner>/<repo>/commits/<tag> --jq .sha`，两处一起换 |
| Dart 基底镜像 | `Dockerfile` 与 `docker/dev.Dockerfile`：同一个 `dart:stable@sha256:...`；两者不同时 `update.sh` 拒绝运行 | 拉新的 `dart:stable`，把新 digest 填进两处 |
| Windows CI 的 Dart | `windows` 任务里 `setup-dart` 的 `sdk:`（3.14.2，与上述镜像同版）；`pubspec.yaml` 只设下限（`^3.11.0`） | 随 Dart 镜像一起换 |
| Dart 软件包 | `pubspec.lock`；CI、镜像与 Windows 构建都运行 `dart pub get --enforce-lockfile`，锁定文件不符就失败，不会重新解析 | 在工具链镜像运行 `dart pub get`，再重新生成[第三方声明](#第三方声明) |
| Python 软件包 | `engines/wenku8/requirements.txt`：版本加上 Linux（x86_64、aarch64）与 Windows wheel 的 SHA-256；pip 以 `--require-hashes` 且只装 wheel | 版本不动；要改版本时，替每个平台的 wheel 算哈希（各平台运行 `pip download --no-deps --only-binary=:all:`，再 `sha256sum`） |
| Debian 基底镜像、Windows 的 Python 与 OpenCC | `Dockerfile` 的 digest；`build-windows.ps1` 的版本与 SHA-256 | digest 或版本与哈希一起改 |
| 检查工具（Biome、ruff、shellcheck、actionlint、gitleaks、Playwright） | `scripts/check.sh` 与 `scripts/test-web.sh` 里的镜像标签 | 改标签后运行 `scripts/check.sh`；Playwright 的标签要和 `test/browser/requirements.txt` 的版本一致 |

不使用 Dependabot，因为它会自行开 pull request；有安全公告或需要新功能时，再手动更新。CI 在同一个 ref 有较新的 push 时，会取消进行中的运行；tag 的运行不会被取消，因为它负责发布。

## 第三方声明

`THIRD_PARTY_NOTICES` 列出随附的第三方软件与许可全文。镜像把它放在 `/app/THIRD_PARTY_NOTICES`，Windows zip 放在根目录（`scripts/build-windows.ps1` 负责复制）。

- **`DART PACKAGES` 标记之间的段落**由 `pubspec.lock` 产生：锁定文件变动后，运行 `scripts/third-party-notices.sh` 并提交结果。它使用工具链镜像 `lightnovel-epub-hub-dev`，`scripts/check.sh` 会构建这个镜像。
- **其余内容手写**：引擎的 requirements、引擎上游、`build-windows.ps1` 里的 OpenCC 或 Python 版本、WebView2 软件包、内附的 opencc-js 有变动时，依该版本的许可文本更新对应区块。

## 监控

监控工具可以轮询 `/api/status`。来源故障时这个端点仍返回 200：监控工具通常只看响应代码，而重启服务修不好网站。来源故障或有较新的上游版本时，界面会显示横幅。

端点返回的字段：

- `indexes`、`sources`、`engines`、`upstream`、`settings`、`counts`。
- `health`：每个来源的 `ok`、`since`、`reason` 和 `checkedAt`（判定方式见 [architecture.md](architecture.md)）。
- `bundle`：服务版为 false；Windows 版另有 `library`。
- `readerPort`：启用只读端口时才有；设置 `OPDS_URL` 时另有 `readerUrl`。

下载工作日志在 `data/jobs/<id>/`。

## 升级引擎

```bash
scripts/update.sh bilinovel v0.2.53   # 或：scripts/update.sh wenku8 <commit>
git push
```

Python 引擎的 ref 必须是完整的 40 位十六进制 commit。`update.sh` 会固定新版本，用 `deploy.sh` 部署（[更新](#更新)的全部步骤），成功后 commit 锁定结果。Dart 引擎升级时，还会先在工具链镜像里运行 `dart analyze` 和 `dart test`。切换会重启服务，所以 `/api/jobs` 列出运行中的下载时，脚本会停下来（排队和暂停的下载重启后会保留）；请等它完成，或加上 `--force`（`scripts/update.sh --force <engine> <ref>`）。`SERVICE_URL` 可指定服务的地址。任何一步失败，就还原锁定并保持服务不动。上游改了接口时，只改该引擎的适配器（[engines.md](engines.md)）。

## 复原

`scripts/rollback.sh` 把 `lightnovel-epub-hub:current` 指回 `:previous`，不构建直接重启。被取代的镜像保留为 `:rolled-back`。`update.sh` 产生的版本固定 commit 会留着；若不想再试那个上游版本，用 `git revert` 还原。复原不会动 `data/`。

## 移除

在项目文件夹里执行：

```bash
sudo tailscale serve --https=8445 off   # 有用 Tailscale 时
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous lightnovel-epub-hub:check 2>/dev/null
cd .. && rm -rf lightnovel-epub-hub   # 包含已下载的 EPUB
```
