# 来源与引擎的选择

[English](../sources.md) | [繁體中文](../zh-TW/sources.md) | 简体中文

评估于 2026-12-07 在本主机（台湾家用 IP）进行，记录每个引擎的选择理由，以及添加来源前要确认的事。这些网站经常更换反爬手段，引用任何结论前请重新测试。

## 内容从哪里来

两站都不是原始来源，转载的是同一批社群：轻之国度（lightnovel.us）、天使动漫（tsdm）、深夜读书会、轻书架、百度贴吧与各翻译组。转载署名会写出版本（台版、网译或网译 web 版），`lib/epub/quality.dart` 会读取它。

质量主要由版本决定，而两站通常收录同一个版本。网译 web 版在两站都没有插图。

## 下载前探查

书籍页面打开时，以及追踪中书籍尚未下载的卷，`lib/probe/` 会通过引擎的 `inspect` 命令（[engines.md](engines.md)）抽样每一卷。结果按卷的 key 缓存 30 天（失败只保留一小时）；已下载的卷改用文件分析的结果，前提是下载时的卷 key 与当前相同。接着 `lib/sources/preference.dart` 的 `recommendSource` 为每一卷挑选来源：先排除已下架的副本（整本下架，或抽样看到下架公告的卷），再比版本（台版 > 网译 > web版 > 不明；依同书其他卷推测，或依译者署名推定的版本，低于确认的版本），然后是有无插图、图片是否失效、探查失败的排在成功的后面，最后按来源偏好。已下架的副本不能选取下载，服务器也会拒绝为已下架的书创建下载任务。

| | 哔哩 | 轻库 |
|---|---|---|
| 每卷请求数 | 1 页＋1 次图片 HEAD | 2 页＋1 次图片 HEAD |
| 请求间隔 | 每页 4 秒、每张图 6 秒（上游的限制） | 每页 1.0–1.8 秒；遇 429 退避 |
| 实测，第一卷含目录 | 6.3 秒 | 4.9 秒 |
| 转载信息位置 | 插图章节第一页 | 第一个正文章节 |
| 插图数 | 只算第一页；较长的章节标为不完整（86 第 10 集：29 张中的 7 张） | 完整 |

## 采用的引擎

| 来源 | 引擎 | 理由 |
|---|---|---|
| 哔哩 | montaro2017/bili_novel_packer（Dart，MIT） | 同样 4 章的实测中，唯一产出完整且段落顺序正确内文的工具。它从 `chapterlog.js` 解析段落打乱规则、救回 `javascript:cid()` 章节，并追踪分页章节。每月发版；issue 首次回应中位数不到一天。 |
| 轻库 | mojimoon/wenku8（Python，MIT） | 在本主机唯一能通过 Cloudflare 的工具（curl_cffi 仿真 Chrome 连接特征）。遇 429 会退避重试，能逐卷输出 EPUB 并保留原图。作者每天用它跑正式的自动化流程。 |

同一卷在两站的比较（文学少女 第 1 卷）：

| | 轻库 | 哔哩 |
|---|---|---|
| 下载时间 | 40 秒 | 175 秒 |
| 插图 | 14 张＋封面 | 13 张＋封面 |
| 插图长边 | 1600 px | 1400 px |
| 正文 | 相同 | 相同 |

## 未采用的候选

| 工具 | 结果 |
|---|---|
| saudadez21/novel-downloader | linovelib 部分的改写（2026-11-29，尚未发版）每章只抓到约 480 字，是被截断的页面，还会漏掉 `cid()` 章节。它的轻库支持搭配 curl_cffi 可以运作。2025-12 到 2026-10 几乎没有维护。 |
| guohuiyuan/go-novel-dl（AGPL） | linovelib 内文第 20 段之后顺序错乱。轻库支持需要登录。只能整本输出，图片强制转成 JPEG。有 REST API。 |
| bestnite/bilinovel-downloader | 需要 Playwright，结束码永远是 0，有数据竞争问题，遇到 `cid()` 链接会失败。 |
| kotorimiku/epub_download | 命令行路径会崩溃；主要是 GUI 程序。 |
| ShqWW/bilinovel-download | 只支持 Windows Edge，产生无效的 EPUB，没有授权条款。 |
| lightnovel-center/linovelib2epub | 2025-06 起停更；用 OCR 处理字体混淆。 |
| Messiahhh/wenku8-downloader | 工程质量好，但使用一般 `fetch`，在本主机会被 Cloudflare 挡。只能整本输出。 |
| JeffersonQin/lightnovel_epub | 2022 年后未维护；需要交互输入。 |
| lncrawl/lightnovel-crawler | 不支持任何中文轻小说网站。 |

## 轻库的事实

- 网站在 Cloudflare 挑战之后。一般 HTTP 用户端（curl、Dart dio、requests、aiohttp、httpx）会得到 403，无头 Playwright 会被要求验证，curl_cffi 搭配 Chrome 设置可以通过。
- 书籍页、目录与章节不需要登录；书目列表（`articlelist.php`）、搜索与论坛需要。
- 部分书因版权被撤下：书籍页会有公告，章节只剩那一句公告。
- 官方 App API（`app.wenku8.com`）据报自 2026-10 起失效。

## 暂不加入（供日后参考）

| 来源 | 备注 |
|---|---|
| ESJ Zone（esjzone.cc） | 2026-12-10 评估后不加入。未登录时，所有列表和标签搜索都只显示“原创”（中文原创）分类，和其他来源重叠的日轻网译推测要有账号才看得到（未确认）。网站又慢又不稳（每页 0.6 到 40 秒，偶尔返回 520、522），没有 Cloudflare，也没遇到限流。工具：novel-downloader（MIT）把超时调长后可以使用，保留原始插图并按卷分层，但失败时仍以 0 退出，且需要配置文件；go-novel-dl（AGPL）在代码里把 ESJ 超时限制在 10 到 12 秒（12 次有 9 次失败），失败的章节留空，插图转成 JPEG，默认转成简体。两者都不会自己解章节密码，也不能只下载某一卷；卷是作者自行排版的标记，换算成章节范围只能靠推断。 |
| 轻之国度（lightnovel.us） | 许多台版扫图的原始张贴处。有 Cloudflare，部分文章需要登录与积分。找不到有在维护的工具。 |
| 天使动漫（tsdm） | 需要登录与积分。找不到工具。 |
| 真白萌（masiro.me） | 已关闭注册；以网译为主。 |
| 轻书架（lightnovel.app） | 有官方开源客户端（LightNovelShelf，AGPL）；以 refresh token 登录。 |
| 官方书城（BOOK☆WALKER 台湾、Kobo、Readmoo） | 质量最好且合法，但有 DRM，无法集成。 |
