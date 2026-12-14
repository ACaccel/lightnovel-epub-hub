# lightnovel-epub-hub

[繁體中文](README.md) | 简体中文

自托管网页服务：在哔哩轻小说（bilinovel）和轻小说文库（wenku8）搜索轻小说，并下载成 EPUB。下载交给未经修改的开源工具，包装成**引擎**（[docs/zh-CN/engines.md](docs/zh-CN/engines.md)）：[bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) 和 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)（[选用原因](docs/zh-CN/sources.md)）。

## 功能

- **两站一起搜索**：使用本地索引（两站内置搜索需要验证码或登录），也可以只搜单一来源。同一部作品只有一条结果和一个书籍页。
- **比较来源**：书籍页把各来源的分卷逐卷对齐，每个网站一栏，并替每卷预选建议的来源（依版本、插图、坏图；不分高下时选哔哩，因为它把插图放在正文，轻库则全部集中在插图章）。分页可看各网站原本的分卷列表。
- **下载前探查**：打开书籍时抽查每一卷（转载署名、插图数、抽查一张图），先查第一卷和最新一卷，其余先推测再确认。
- **每个浏览器自选繁體或简体**（默认繁體）：界面、新下载和书库画面都跟着它。文件放在 `library/繁體/` 或 `library/简体/`，也能把一本书转成另一种字形，不必重新下载。
- **多版本并存**：同一卷来自其他来源或其他版本（台版、网译、web 版）时，另存成独立文件。书库可依繁简、来源和版本筛选。
- **质量标示**：依转载署名标出版本和转载群组，并显示插图数与缺图。署名没写版本、但有网友译者或转载来源（「翻譯：…」「轉自 百度貼吧」）的文件标为网译；网站把这本书归在网络小说时标为 web 版。这类标签会注明是推定。下载前的探查也用同一套规则判读。
- **排版**：段落缩进、章节标题、完整尺寸封面、插图独立成页、署名移到书末；上游漏掉的卷补上 `calibre:series`。
- **追踪作品**：每天检查所有来源的新卷或内容变动，可自动下载。任一来源已下载的卷不算新卷，新卷只从一个来源下载。
- **来源故障提示**：网站无法使用时（每天读一本已知的书失败，或下载、探查、书目更新连续失败多次）显示横幅，恢复后自动消失。
- **队列与书库**：可调整顺序的队列、每个来源同时只下载一个、暂停与继续（单一工作或全部）、重试、多选删除或打包 ZIP、列表或封面视图。点封面会打开书籍页，最上方列出这部作品已下载的文件。
- **阅读器书目（OPDS）**：在 Readest、KOReader 等阅读器添加一次 `/opds/tw`（简体用 `/opds/cn`），就能按作品、最近下载、来源或搜索浏览书库并直接下载。会自动下载订阅书目的阅读器（Readest）只抓“最近下载”，新的一卷会自动送到手机，不会重抓整个书库。网址列在设置里。
- **导出与导入**：在设置里把数据库导出成一个 ZIP（可选择包含书库文件），到另一台电脑导入。导入前会先列出内容；应用时先保存当前的数据再替换，书库只补上没有的文件，之后也能还原。
- **Windows 版**：免安装的应用程序，不需要 Docker 就能在一台电脑上使用；解压后运行 `lightnovel-epub-hub.exe`。它有自己的窗口，也能缩到通知区域继续下载，或在登录 Windows 时自动在后台启动，并能一键更新到最新版本（v0.2.0 起）。书库的文件直接用电脑上的阅读器打开或在资源管理器中显示，不用下载；书库位置可以在设置里改到任何文件夹（例如另一块硬盘或云同步文件夹）；阅读器书目只能在这台电脑使用，所以不提供。
- **相关资源**：顶部的「资源」链接（手机版在设置里）列出阅读器（Readest，手机和电脑都有，内置朗读）、Android 朗读引擎（Edge TTS Engine），以及本站使用的开源工具。

## 运行

Docker Compose 加 `tailscale serve`：命令、地址和更新步骤都在[运维](docs/zh-CN/operations.md#部署)。没有登录机制：服务只绑定本机回环地址，访问控制交给 tailnet。没有 Tailscale 时，界面在主机上使用，局域网上的阅读器通过选用的只读端口抓书（[设置方式](docs/zh-CN/operations.md#没有-tailscale-时)）。

Windows 上从[最新版本](https://github.com/ACaccel/lightnovel-epub-hub/releases/latest)下载 `lightnovel-epub-hub-<version>-windows-x64.zip`（也可以用 `scripts/build-windows.ps1` 自行构建，见 [运维](docs/zh-CN/operations.md#windows-版构建)），解压后运行 `lightnovel-epub-hub.exe`。它只对这台电脑提供 `http://127.0.0.1:8445`，数据存在文件夹内；书库可以在设置里搬到其他文件夹。

## 文档

- [docs/zh-CN/architecture.md](docs/zh-CN/architecture.md)：组件、数据流、关键决策。
- [docs/zh-CN/operations.md](docs/zh-CN/operations.md)：部署、设置、监控、升级引擎、复原、移除。
- [docs/zh-CN/engines.md](docs/zh-CN/engines.md)：引擎协议与配置文件。
- [docs/zh-CN/sources.md](docs/zh-CN/sources.md)：选用这些来源和工具的原因。

## 开发

主机不需要 Dart；工具链镜像和检查命令见 [AGENTS.md](AGENTS.md)。不启动后端测试界面：以静态方式提供 `web/`，打开 `index.html?mock`。

## 授权

MIT（[LICENSE](LICENSE)）。镜像和 Windows zip 另含第三方软件，包括引擎的上游工具（bili_novel_packer 已编译进可执行文件），许可见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)。

## 免责声明

本项目是非官方工具，与 bilinovel、wenku8 及其他读取的网站没有任何关系，也未经其授权或背书。下载的作品属于作者、出版社与译者。请只用于个人阅读与备份，不要传播下载的文件，并遵守所在地的法律与各网站的使用条款；如何使用由用户自行负责。本软件按现状提供，不附任何保证（[LICENSE](LICENSE)）。
