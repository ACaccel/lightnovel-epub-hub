# lightnovel-epub-hub

[English](README.md) | [繁體中文](README.zh-TW.md) | 简体中文

> 本文是 [README.md](README.md) 的翻译，内容以英文版为准。

自托管网页服务：在哔哩轻小说（bilinovel / linovelib）和轻小说文库（wenku8）搜索轻小说，并下载成 EPUB。实际下载交给未经修改的开源工具，包装成**引擎**（[docs/zh-CN/engines.md](docs/zh-CN/engines.md)）：哔哩用 [bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer)，文库用 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)。为什么选这两个工具，见 [docs/zh-CN/sources.md](docs/zh-CN/sources.md)。本服务在这之上提供：

- **跨来源本地搜索**：自建各站书目索引（哔哩约 5,500 本、文库约 4,000 本）。同一部作品合并成一笔结果，并标出哪些来源有。两站内置的搜索都需要验证码或登录。
- **两站共用的书籍页**：自动比对两站的同一部作品（依书名、作者、别名；比对错误可手动修正），并依卷号对齐分卷。每一卷都能选择从哪一站下载。默认在文库有该卷且有插图章节时选文库，因为它的扫图分辨率较高（设置 `sourcePreference`）。被文库因版权下架的书会另外标示，且不会被默认选中。
- **默认繁体**：使用 OpenCC `s2tw`（台湾字形，不改写用语）；原本就是繁体的书不转换。下载时取消勾选即可保留简体。
- **繁体界面**：书名、标签、简介与卷名都经 `s2tw` 显示（仅显示用，向站方请求时仍用原名）。
- **下载状态**：略过已下载的卷，并标出章节清单有变动的卷。
- **质量标示**（`lib/epub/quality.dart`）：选卷清单会标出目录中没有插图章节的卷。已下载的文件会显示转载署名所标明的版本（台版、网译、web 版；没有署名时标「版本不明」）、转载来源群组与插图数。站方已失效的图片会计为缺图，下载任务会显示警告。此功能上线前的旧文件，会在服务启动时分析一次。
- **追踪更新**：每天检查是否有新卷或内容变动，可选择自动下载。
- **EPUB 修正**：校正 `dc:language` 与图片的 media type，替换已淘汰的 `<center>`。
- **排版**（`lib/epub/layout.dart`）：
  - 段落缩进，章名改成真正的标题。
  - 封面页：前页里有像素吻合站方缩略图的完整扫图时，改用那张大图。
  - 插图独立成页，彩页排在该卷最前面。
  - 转载署名移到书末的独立页面。
  - 统一手绘分隔线与半角标点。
  - 译注保留在原位。
  - 只套用到新下载的文件。
- **系列信息**：上游没放进系列的卷（上册、短篇集、后日谈等名称）会补上 `calibre:series`（书名），但不设序号。合并文件不设系列。
- **管理**：重试失败的任务（只重下未完成的卷）、批量清除任务记录、在书库多选文件删除或打包成一个 ZIP 下载。
- **队列与书库查看**：
  - 拖曳排队中的任务（或在把手上用方向键）调整下载顺序。
  - 书库可依下载时间、书名、作者、文件数或容量排序，并在清单与封面格状查看间切换。
  - 书库的排序与查看方式会记在各浏览器。
- **来源并行**：每个来源同时只跑一个下载，因此文库的任务不必排在哔哩的后面。
- 界面会显示**上游新版通知**（bili_novel_packer）。
- 一律加上**章节标题**：站方的章节内文本身没有标题。

## 运行

```bash
docker compose build            # 升级引擎则用 scripts/update.sh
docker compose up -d
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

界面网址是 `https://<host>.<tailnet>.ts.net:8445`。服务只绑定本地回环地址且没有登录机制，访问控制交给 tailnet。

LCM 以「仅监控」资源 `lightnovel-epub-hub` 监控本服务（对 `/api/status` 做 HTTP 检查，设置在 `~/.config/lcm/seed-inventory`）；部署与回复仍使用本项目的脚本。

数据存放在 `./data`：

| 路径 | 内容 |
|---|---|
| `app.db` | SQLite：各来源索引、跨来源链接、任务、下载记录、追踪、设置 |
| `library/<book>/` | EPUB。同一部作品不论来源都放在同一个文件夹；文件夹名称一律繁体，文件名随内容字形（简体档撞名时加上「（简）」） |
| `jobs/<id>/` | 各任务的记录，保留 7 天 |
| `cache/covers/` | 封面缓存 |
| `logs/` | 上游记录 |

## 设置（环境变量）

| 变量 | 默认值 | 用途 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | 监听地址（镜像设为 `HOST=0.0.0.0`） |
| `DATA_DIR` | `data` | 数据根目录 |
| `WEB_DIR` | `web` | 静态界面 |
| `JOB_BIN` | `dart run bin/job.dart` | 下载任务可执行文件 |
| `ENGINES_DIR` | `engines`（镜像：`/app/engines`） | 引擎配置文件与运行环境 |
| `WENKU8_COOKIE` | 未设置 | 选用的文库 cookie；书籍页与下载都不需要 |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | 由镜像提供 | 界面显示的上游锁定版本 |
| `UPSTREAM_CHECK` | 打开 | 设为 `0` 禁用每日查找 GitHub 新版 |
| `OPENCC_BIN` | `opencc` | OpenCC 指令 |

## 升级引擎

每个引擎各自锁定上游版本：哔哩在 `pubspec.yaml`（实际 commit 记在 `pubspec.lock`），文库在 `engines/wenku8/engine.json`。

```bash
scripts/update.sh bilinovel v0.2.53   # 更新版本、构建、smoke test、切换、commit
scripts/update.sh wenku8 <commit>
git push
scripts/rollback.sh                   # 必要时回到前一版镜像
```

只要下列任一项失败，`update.sh` 就会在动到运行中的服务前停止：

- 哔哩的适配器无法对新版上游编译；
- smoke test 失败。它会运行每个引擎的离线 `selftest`、每个来源查一本已知的书，并检查 OpenCC 与 SQLite。

上游若改了接口，只需修改该引擎的适配器（`lib/upstream/adapter.dart` 或 `engines/<id>/adapter.py`）。

## 设计

- **引擎**（[docs/zh-CN/engines.md](docs/zh-CN/engines.md)）：每个下载工具都在独立的进程中运行，通过同一套命令行协议沟通（`info`、`download`，以及选用的 `probe`）。每个引擎有自己的运行环境与锁定版本，添加或升级时只会动到它自己的目录。`lib/upstream/adapter.dart` 是唯一 import bili_novel_packer 的文件；`engines/wenku8/adapter.py` 是唯一接触 mojimoon/wenku8 的程序。
- **下载任务**：每个下载都在自己的工作目录运行 `bin/job.dart`。它驱动引擎，再用 `lib/epub/` 后处理每个 EPUB（繁体转换、排版、质量标示），不论来源都一样。进度以加上前缀的 JSON 行从 stdout 回报给服务器。
- **并行**：每个来源最多同时一个任务。bili_novel_packer 自行限速为每分钟 15 次文本请求、10 次图片请求；mojimoon/wenku8 会控制请求间隔，遇到 HTTP 429 时退避重试。
- **书目**：哔哩的列表页以每 6 秒一页爬取，之后每天增量更新。文库的书目列表只给登录用户看，因此改由引擎逐一探测书籍页（每页约 2 秒）。第一次创建需要几小时；之后每天检查新书号，每周全部重扫一次。
- **比对**：书籍共用一个作品键（范式后、去掉结尾别名的书名）。对不上时，作者相同且其中一个书名包含另一个，也算同一部。手动链接与取消链接存在 `work_links`。

## 开发

主机不需要安装 Dart，使用工具链镜像：

```bash
docker build -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker
alias d='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v "$PWD":/app -w /app lightnovel-epub-hub-dev dart'
d pub get && d format . && d analyze && d test
```

不启动后端测试界面：以静态方式提供 `web/`，打开 `index.html?mock`。

## 移除

```bash
sudo tailscale serve --https=8445 off
lcm resource retire lightnovel-epub-hub --reason uninstall --confirm lightnovel-epub-hub  # 接着：lcm resource unmanage ...；删掉 seed-inventory 的那一行
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous 2>/dev/null
rm -rf ~/lightnovel-epub-hub   # 也会删除 data/ 中已下载的 EPUB
```

## 许可

MIT，见 [LICENSE](LICENSE)。引擎使用的上游工具在构建时才下载，各自依其许可（两者都是 MIT）。从网站下载的内容属于各自的权利人；本项目仅供个人自托管使用。
