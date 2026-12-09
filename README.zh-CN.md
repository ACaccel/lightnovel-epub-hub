# lightnovel-epub-hub

[English](README.md) | [繁體中文](README.zh-TW.md) | 简体中文

> 本文是 [README.md](README.md) 的翻译，内容以英文版为准。

自托管网页服务：在哔哩轻小说（bilinovel）和轻小说文库（wenku8）搜索轻小说，并下载成 EPUB。下载交给未经修改的开源工具，包装成**引擎**（[docs/zh-CN/engines.md](docs/zh-CN/engines.md)）：[bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) 和 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)（[选用原因](docs/zh-CN/sources.md)）。

## 功能

- **两站一起搜索**：使用本地索引（两站内置搜索需要验证码或登录），也可以只搜单一来源。同一部作品只有一条结果和一个书籍页。
- **比较来源**：书籍页把各来源的分卷逐卷对齐，每个网站一栏，并替每卷预选建议的来源（依版本、插图、坏图；不分高下时选哔哩，因为它把插图放在正文，轻库则全部集中在插图章）。分页可看各网站原本的分卷列表。
- **下载前探查**：打开书籍时抽查每一卷（转载署名、插图数、抽查一张图），先查第一卷和最新一卷，其余先推测再确认。结果缓存 30 天。
- **每个浏览器自选繁體或简体**（默认繁體）：界面、新下载和书库画面都跟着它。文件放在 `library/繁體/` 或 `library/简体/`，也能把一本书转成另一种字体，不必重新下载。
- **多版本并存**：同一卷来自其他来源或其他版本（台版、网译、web 版）时，另存成独立文件。书库可依繁简、来源和版本筛选。
- **质量标示**：依转载署名标出版本和转载群组，并显示插图数与缺图。
- **排版**：段落缩进、章节标题、完整尺寸封面、插图独立成页、署名移到书末；上游漏掉的卷补上 `calibre:series`。
- **追踪作品**：每天检查所有来源的新卷或内容变动，可自动下载。
- **队列与书库**：可调整顺序的队列、每个来源同时只下载一个、重试、多选删除或打包 ZIP、列表或封面视图。点封面会打开书籍页，最上方列出这部作品已下载的文件。
- **相关资源**：顶部的「资源」链接（手机版在设置里）列出阅读器（Readest，内置朗读）、Android 朗读引擎（Edge TTS Engine）、Calibre，以及本站使用的开源工具。

## 运行

```bash
docker compose up -d --build
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

界面网址是 `https://<host>.<tailnet>.ts.net:8445`。没有登录机制：服务只绑定本地回环地址，访问控制交给 tailnet。LCM 以 `lightnovel-epub-hub` 监控（`/api/status`）。

数据在 `./data`：`app.db`（SQLite）、`library/繁體/<書名>/` 和 `library/简体/<书名>/`（EPUB，名称用各自的字体；旧版布局会在启动时迁移过来）、`jobs/<id>/`（日志，保留 7 天）、`cache/`、`logs/`。

## 设置

| 变量 | 默认值 | 用途 |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | 监听地址（镜像：`0.0.0.0`） |
| `DATA_DIR` / `WEB_DIR` / `ENGINES_DIR` | `data` / `web` / `engines` | 路径 |
| `JOB_BIN` | `dart run bin/job.dart` | 下载任务可执行文件 |
| `WENKU8_COOKIE` | 未设置 | 选用；下载不需要 |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | 由镜像提供 | 界面显示的上游锁定版本 |
| `UPSTREAM_CHECK` | 开启 | 设为 `0` 禁用每日上游版本检查 |
| `OPENCC_BIN` | `opencc` | OpenCC 指令 |

## 升级引擎

```bash
scripts/update.sh bilinovel v0.2.53   # 或：scripts/update.sh wenku8 <commit>
git push
scripts/rollback.sh                   # 必要时回到前一版镜像
```

`update.sh` 会先构建并跑 smoke test（每个引擎的离线 selftest、每个来源实际查一本书、OpenCC、SQLite），通过后才切换运行中的服务并 commit。上游改了接口时，只改该引擎的适配器。

## 设计

- 每个引擎是独立进程，通过同一套命令行协议沟通，各有自己的运行环境和锁定版本。只有 `lib/upstream/adapter.dart` 和 `engines/wenku8/adapter.py` 接触上游代码。
- 下载任务运行 `bin/job.dart`：驱动引擎，再用 `lib/epub/` 后处理每个 EPUB，不论来源。接着由服务器决定文件位置：来源、版本和分卷都相同的重新下载会替换原文件；其他情况会在文件名加上「［版本・来源］」。
- 服务重启而中断的下载任务，只会重下还没存好的卷；合并成单一文件的任务则整本重下。
- 探查使用引擎的 `inspect` 命令：每个来源同时一个进程，来源之间并行。书籍页停止轮询 30 秒后，该书的探查就暂停。遇到网站限制请求频率时，该来源暂停（2 分钟，连续发生时加倍，最多 32 分钟），排队的卷保留。网站按 IP 限制请求频率，所以书籍页查询某个来源时，该来源不会开始新的探查批次；3 秒后仍未读到的来源会显示「读取中」，读到后自动补上。
- 书目：两个来源都每天检查、每周完整重读一次。哔哩爬列表页（每页 6 秒；每天从最新页读到没有新变动的页为止，中途失败会从断点续读，另外重读「Web轻小说」分类列表来标记 web 版）。轻库只对登录用户提供书单，所以逐一探测书籍页（每天只查比已知最大书号更新的书号，已知书籍的变动要等每周重扫；书不见时，要隔一天以上的下一轮再次确认不见才删除）。
- 作品比对依规范化书名（日文汉字与繁体都转成简体；书名结尾的括号视为别名，但标示续集、外传或短篇集的括号保留）；对不上时，作者相同且其中一个书名包含另一个也算同一部。两本书必须互相是对方的最佳候选，所以来源把 web 版和文库版分成两本书时（书名标「(Web)」，或哔哩归在「Web轻小说」分类），只有文库版会配对。手动链接存在 `work_links`。
- 分卷先依副标题对齐（书名与卷号之后的文字，容许少量译名差异），再依卷号。若有数组副标题配对和卷号矛盾，代表两站编号方式不同（一站把短篇集和正篇一起编号，另一站分开），其余分卷就不再依卷号配对，留给手动卷链接。

## 开发

主机不需要 Dart；工具链镜像和检查指令见 [AGENTS.md](AGENTS.md)。不启动后端测试界面：以静态方式提供 `web/`，打开 `index.html?mock`。

## 移除

```bash
sudo tailscale serve --https=8445 off
lcm resource retire lightnovel-epub-hub --reason uninstall --confirm lightnovel-epub-hub  # 接着 unmanage，并删掉 seed-inventory 的那一行
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous 2>/dev/null
rm -rf ~/lightnovel-epub-hub   # 包含已下载的 EPUB
```

## 授权

MIT（[LICENSE](LICENSE)）。引擎的上游工具（都是 MIT）在构建时下载。下载的内容属于各自的权利人；本项目仅供个人使用。
