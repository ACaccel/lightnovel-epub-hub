[繁體中文](../engines.md) | 简体中文

# 下载引擎

服务器本身不抓取网站。每个**引擎**把一个上游工具包装在下列协议之后，以独立进程运行。升级工具时只会动到它的版本固定，上游改了接口时再改它的适配器（[升级引擎](operations.md#升级引擎)）；添加工具要另外登记几处（[添加引擎](#添加引擎)）。

## 目录结构

```
engines/<id>/
  engine.json      配置文件（见下）
  adapter.*        把上游工具转成本协议的适配器（Python 引擎）
  engine           Dart 引擎的启动程序；适配器是 bin/engine_<id>.dart，随服务器一起构建
  fixtures/        selftest 使用的离线测试数据
  ...              其他运行所需文件（例如 requirements.txt）
```

在镜像中，每个引擎位于 `$ENGINES_DIR/<id>/`（默认 `/app/engines`）。Python 引擎各有独立的 `venv/`，上游代码放在 `upstream/`，两者都由 Dockerfile 按配置文件构建，因此引擎之间不会共用依赖包。

## 配置文件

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

| 字段 | 意义 |
|---|---|
| `sources` | 引擎服务的来源 id。同一来源由第一个列出它的引擎负责（按引擎 id 排序）。 |
| `upstream.repo` | 上游的 GitHub 项目；服务器每天检查它有没有新版本。 |
| `upstream.ref` | 固定的 tag 或 commit。`runtime: dart` 时仅供参考，实际固定在 `pubspec.yaml`。 |
| `runtime` | `python`（Dockerfile 创建 venv 并 checkout `upstream.ref`）或 `dart`（与服务器一起构建）。 |
| `command` | 命令前段。`{dir}` 代表引擎目录。 |
| `command_windows` | 可选，Windows 版使用的命令前段；Windows 上的启动方式和解释器路径不同（编译好的 `.exe`、`python/` 里的嵌入式 Python）。没有时沿用 `command`。 |
| `capabilities` | 支持下列哪些命令。 |

## 命令

书号在协议中以字符串传递。分卷以 `info` 返回的**卷名**原文识别。

### `info <bookId>`

输出一个 JSON 对象后以 0 结束，最多 2 分钟：

```json
{"id": "1", "title": "…", "author": "…", "status": "…", "tags": ["…"],
 "publisher": "…", "description": "…", "coverUrl": "…", "blocked": false,
 "volumes": [{"name": "…", "chapterCount": 10, "key": "<fingerprint>", "hasIllustrations": true}]}
```

- 章节列表一变，`key` 就会变。服务器靠它标出有更新的卷。
- 来源撤下正文时（例如因为版权），`blocked` 为 true。

### `probe <fromId> <toId>`（选用）

给书目列表必须通过引擎连接方式取得的来源使用。按顺序为每个书号输出一行 JSON，请求间隔由引擎自行控制：

```json
{"id": "5", "title": "…", "author": "…", "status": "…", "tags": [], "publisher": "…",
 "description": "…", "updated": "2026-11-25", "words": "123456", "blocked": false, "coverUrl": "…"}
{"id": "6", "missing": true}
{"id": "7", "error": "…"}
```

单个书号读取失败时输出 `error` 行，服务器会再探测一次；一个书号都没有输出就结束，视为整次调用失败。

### `inspect <spec.json>`（选用）

下载前先抽样分卷，让服务器比较各来源：

```json
{"bookId": "1", "volumes": ["…"], "checkImages": 1}
```

目录只读一次，接着每卷读插图章节的第一页和第一个正文章节的开头（若网站把转载信息放在插图页，引擎可以只读插图页，此时 `sampleChars` 为 null），并用 HEAD 请求检查最多 `checkImages` 张图片。按顺序为每卷输出一行 JSON，每卷完成就立即发送，请求间隔由引擎自行控制：

```json
{"volume": "…", "creditLines": ["台版 转自 轻之国度"], "illustrations": 14,
 "illustrationsPartial": false, "imagesChecked": 1, "imagesDead": 0,
 "sampleChars": 793, "blocked": false}
{"volume": "…", "error": "…"}
```

| 字段 | 意义 |
|---|---|
| `creditLines` | 可能标明版本、转载来源或译者的原始文字行（含 `转自`、`转载`、`台版`、`网译` 或 `翻译`，简繁皆可）；服务器用判读已下载文件的同一套规则，从中读出版本与组别。 |
| `illustrations` | 插图章节第一页的图片数。没有插图章节时，改计抽样正文页的图片数，没有图片则为 null。 |
| `illustrationsPartial` | `illustrations` 只是下限：插图章节还有其他页，或数字来自单一正文页。 |
| `sampleChars` | 抽样正文页的字数；没有读正文页时为 null。 |
| `blocked` | 正文页显示下架公告。 |

单一卷失败时输出 `error` 行；整次调用失败（目录、请求频率限制）时依照下方的错误规则处理。

`probe` 和 `inspect` 在 stdout 或 stderr 超过 10 分钟没有任何输出时，服务器会结束进程并当成失败。等待网站的请求频率限制时，也要在这个时限内输出一行日志。

### `download <spec.json>`

```json
{"bookId": "1", "volumes": ["…"], "merge": false, "outDir": "/abs/dir"}
```

把原始 EPUB 写到 `outDir` 底下，并在 stdout 以 `@@ENGINE ` 开头的行回报事件：

| 事件 | 字段 |
|---|---|
| `total` | `chapters` |
| `label` | `label`（正在打包的卷） |
| `progress` | `done`（目前完成的章数） |
| `output` | `path`（绝对路径）、`volumes`（文件内的卷名） |
| `warning` | `message`，选用 `missingImages` |
| `error` | `message`，选用 `code`（见[错误](#错误)） |

其他 stdout 与 stderr 的内容都保留为任务日志。只有每个要求的卷都生成了 `output`，才能以 0 结束。超过 30 分钟没有任何输出时，服务器会结束下载并记为失败，所以长时间的步骤（下载图片、等待请求频率限制）也要定时输出一行日志。

暂停或重新启动的任务再次运行时，`outDir` 不变，所以引擎可以把缓存放在那里（它也是引擎的工作目录）。引擎启动前会先删除上一次留下的 EPUB；任务完成后，`outDir` 里除了顶层的 `*.log` 文件以外都会删除。

### `selftest`（选用）

运行离线检查（fixtures、导入），成功时以 0 结束，最多 5 分钟。每个候选镜像都会在 smoke test 中运行它。

### 错误

失败时引擎以非 0 结束，并把 `{"error": "<给用户看的消息>"}` 印在 stdout 最后一行。`download` 失败时还要先发出同样消息的 `error` 事件；没有收到事件时，下载任务进程会改用这一行。

网站限制请求频率时，错误行和 `error` 事件都加上 `"code": "rate_limited"`，例如 `{"error": "…", "code": "rate_limited"}`。这是目前唯一定义的代码；服务器只按这个字段判断，不看消息文本。有这个代码的失败不算来源故障，探查会暂停该来源一段时间。没有 `code` 的失败都是普通失败。

## 后处理

引擎只返回原始 EPUB，不可自行转换字形、排版或改文件名；所有引擎的输出都由 `lib/epub/` 处理（[架构](architecture.md#关键决策)）。

## 添加引擎

1. **引擎目录**：创建 `engines/<id>/engine.json` 与适配器，至少实现 `info` 和 `download`；来源的书目要逐一探测书号时再加 `probe`。`selftest` 使用 `engines/<id>/fixtures/` 的离线数据，因为测试不联网。
2. **构建**：`runtime: python` 的引擎由 Dockerfile 的 `engines-python` 阶段自动构建。Dart 引擎要有 `bin/engine_<id>.dart`，上游固定在 `pubspec.yaml`，并在 Dockerfile 的 `build` 阶段加上编译步骤（目前只编译 `engine_bilinovel`）。新的运行环境要在 Dockerfile 加一个构建阶段。
3. **Windows 版**：`scripts/build-windows.ps1` 逐一列出每个引擎要复制和编译的文件，把新引擎加进去；Windows 上的命令不同时，在配置文件写 `command_windows`。
4. **新的来源**：
   - 在 `lib/sources/sources.dart` 登记显示名称（`label`）、抓封面时发送的 `referer`、网站的域名（`domains`）和书籍网址（`bookUrl`）。封面只从 `domains`（含子域名）抓取，粘贴的书籍网址也靠它辨认，所以网站用到的每个域名都要列出。
   - 在 `lib/catalog/book_ref.dart` 加上书籍网址的路径规则。
   - 书目：引擎支持 `probe` 时，服务器自动用 `ProbeIndexer` 创建书目；否则要在 `bin/server.dart` 接上自己的索引器（bilinovel 的列表爬取就是这样）。
   - 在 `lib/health/source_health.dart` 的 `healthProbeBooks` 填一本已知的书号。没有它，这个来源没有每日的状态检查，smoke test 也不会实际查书。
   - 在 `web/app.js` 的 `SOURCE_SHORT` 加上界面用的简称。
5. **授权与说明**：在 `THIRD_PARTY_NOTICES` 加上上游的授权（[第三方声明](operations.md#第三方声明)），并把评估结果写进 [sources.md](sources.md)。
