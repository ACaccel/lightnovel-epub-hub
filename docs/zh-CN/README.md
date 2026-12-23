[繁體中文](../../README.md) | 简体中文

# lightnovel-epub-hub

自托管网页服务：在哔哩轻小说（bilinovel）和轻小说文库（wenku8）搜索轻小说，并下载成 EPUB。下载交给未经修改的开源工具，包装成**引擎**（[engines.md](engines.md)）：[bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) 和 [mojimoon/wenku8](https://github.com/mojimoon/wenku8)（[选用原因](sources.md)）。

## 功能

- **两站一起搜索**：使用本地索引，同一部作品只有一条结果和一个书籍页。
- **比较来源**：书籍页把各来源的分卷逐卷对齐，并替每卷预选建议的来源。
- **下载前探查**：打开书籍时抽查每一卷的转载署名、插图数和图片是否损坏。
- **繁體或简体**：每个浏览器自选，也能把已下载的书转成另一种字形，不必重新下载。
- **多版本并存**：同一卷的其他来源或版本（台版、网译、web 版）另存成独立文件，书库可依此筛选。
- **质量标示**：标出版本、转载群组、插图数与缺图；推定的标签会注明。
- **排版**：段落缩进、章节标题、完整尺寸封面、插图独立成页、署名移到书末。
- **追踪作品**：每天检查新卷或内容变动，可自动下载。
- **来源故障提示**：网站无法使用时显示横幅，恢复后自动消失。
- **队列与书库**：可调整顺序、暂停、重试；书库可多选删除或打包 ZIP，有列表和封面两种视图。
- **阅读器书目（OPDS）**：在 Readest、KOReader 等阅读器添加一次网址，就能浏览书库并直接下载；新的一卷会自动送到会订阅书目的阅读器。网址列在设置里。Windows 版只服务本机，所以不提供。
- **导出与导入**：把数据库（可含书库文件）导出成一个 ZIP，到另一台电脑导入，之后也能还原。
- **相关资源**：顶部的“资源”链接列出阅读器、朗读引擎和本站使用的开源工具。

各项功能的规则和设计理由见[架构](architecture.md)，各版本的变更见 [CHANGELOG.md](CHANGELOG.md)。

## 快速开始

有两种用法，功能相同：Windows 版在一台电脑上使用；Docker 版适合放在长时间开机的主机上，手机和阅读器也能连。

### Windows

需要 Windows 10 或 11（64 位）。

1. 从[最新版本](https://github.com/ACaccel/lightnovel-epub-hub/releases/latest)下载 `lightnovel-epub-hub-<version>-windows-x64.zip`。
2. 解压到任何文件夹，运行 `lightnovel-epub-hub.exe`。

- 程序没有数字签名。Windows 显示“Windows 已保护你的电脑”时，点“更多信息”再点“仍要运行”。
- 数据和下载的书都在这个文件夹的 `data\` 里；书库可以在设置里搬到其他文件夹。
- 之后的新版本可以在程序里一键更新。
- 电脑缺少 Microsoft Edge WebView2 时，界面会改在浏览器打开，并提示安装方式。

### Docker

需要 GNU/Linux 主机、Docker（含 Compose）、git、bash、curl 和 python3，而且当前用户能运行 `docker`。

```bash
git clone https://github.com/ACaccel/lightnovel-epub-hub.git
cd lightnovel-epub-hub
scripts/deploy.sh
```

第一次构建需要几分钟。完成后在这台主机的浏览器打开 `http://127.0.0.1:8445`。

- **数据**：数据库和下载的书都在 `data/`（[数据](operations.md#数据)）。
- **测试连不上网站时**：网站暂时故障、部署前的 smoke test 查不到书时，改用 `scripts/deploy.sh --offline`。
- **从手机或其他设备使用**：服务没有登录机制，所以只对本机开放。要从其他设备连接，用 [Tailscale](operations.md#从其他设备使用)（完整界面，在外面也能用；要在 `.env` 设置 `ALLOWED_HOSTS`）；没有 Tailscale 时，局域网上的阅读器可以通过[只读端口](operations.md#没有-tailscale-时)抓书。
- **更新**：`git pull && scripts/deploy.sh`（[更新](operations.md#更新)）。

### 第一次使用

- 启动后就能搜索：程序内附一份书目快照，并在后台把它更新到最新，顶部会显示进度。快照之后才上架的书，更新完成前可以直接在搜索栏粘贴书籍网址。
- 右上角切换繁體或简体，界面和新下载的文件都跟着它。
- 搜索一本书，在书籍页勾选要的卷并下载；完成的文件在“书库”分页。

## 文档

- [docs/operations.md](operations.md)：部署、更新、从其他设备使用、数据、设置、监控、升级引擎、回滚、移除，以及 Windows 版构建、发布版本、固定的输入和第三方声明。
- [architecture.md](architecture.md)：组件、数据流、关键决策。
- [docs/engines.md](engines.md)：引擎协议与配置文件，以及添加引擎的步骤。
- [sources.md](sources.md)：选用这些来源和工具的原因。
- [CHANGELOG.md](CHANGELOG.md)：各版本的变更。

## 开发

需要 Docker 和 python3（第三方声明的检查用），主机不用安装 Dart。一条命令运行所有检查：

```bash
scripts/check.sh
```

它检查 Dart 版本固定是否一致、zh-CN 翻译的标题结构、Dart 的格式化与静态分析、单元测试（在没有网络的容器里）、第三方声明是否最新、JS、Python、shell 和 workflow 的 linter、界面的浏览器测试和密钥扫描，并构建镜像跑离线 smoke test。CI 运行同一个脚本；Windows 版的检查（`scripts/check-windows.ps1`）只在 CI 运行。

要在每次 commit 前扫描密钥，每个 clone 运行一次 `git config core.hooksPath .githooks`。

只改界面时不用启动后端：执行 `python3 -m http.server 8765 -d web`，打开 `http://127.0.0.1:8765/index.html?mock`，界面会使用示范数据。

目录与组件的说明见[架构](architecture.md#组件)。

## 许可

MIT（[LICENSE](../../LICENSE)）。镜像和 Windows zip 另含第三方软件，包括引擎的上游工具（bili_novel_packer 已编译进可执行文件），许可见 [THIRD_PARTY_NOTICES](../../THIRD_PARTY_NOTICES)。

## 免责声明

本项目是非官方工具，与 bilinovel、wenku8 及其他读取的网站没有任何关系，也未经其授权或背书。下载的作品属于作者、出版社与译者。请只用于个人阅读与备份，不要传播下载的文件，并遵守所在地的法律与各网站的使用条款；如何使用由用户自行负责。本软件按现状提供，不附任何保证（[LICENSE](../../LICENSE)）。
