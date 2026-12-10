# 下载引擎

[English](../engines.md) | [繁體中文](../zh-TW/engines.md) | 简体中文

服务器本身不抓取网站。每个**引擎**把一个上游工具包装在下列协议之后，以独立进程运行。添加或升级工具时，只会动到它的 `engines/<id>/` 目录；Dart 引擎另外还有自己的 `bin/engine_<id>.dart` 进入点。

## 目录结构

```
engines/<id>/
  engine.json      配置文件（见下）
  adapter.*        把上游工具转成本协议的适配器（Python 引擎）
  engine           Dart 引擎的启动程序，适配器随服务器一起构建
  ...              运行所需文件（requirements.txt、fixtures）
```

在镜像中，每个引擎位于 `$ENGINES_DIR/<id>/`（默认 `/app/engines`）。Python 引擎各有独立的 `venv/`，上游代码放在 `upstream/`，两者都由 Dockerfile 依配置文件构建，因此引擎之间不会共用相依套件。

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
| `sources` | 引擎服务的来源 id。同一来源由第一个列出它的引擎负责。 |
| `upstream.ref` | 锁定的 tag 或 commit。`runtime: dart` 时仅供参考，实际锁定在 `pubspec.yaml`。 |
| `runtime` | `python`（Dockerfile 创建 venv 并 checkout `upstream.ref`）或 `dart`（与服务器一起构建）。 |
| `command` | 指令前段。`{dir}` 代表引擎目录。 |
| `command_windows` | 可选，Windows 版使用的指令前段；Windows 上的启动方式和解释器路径不同（编译好的 `.exe`、`python/` 里的嵌入式 Python）。没有时沿用 `command`。 |
| `capabilities` | 支持下列哪些指令。 |

## 指令

书号在协议中以字符串传递。分卷以 `info` 回传的**卷名**原文识别。

### `info <bookId>`

输出一个 JSON 对象后以 0 结束：

```json
{"id": "1", "title": "…", "author": "…", "status": "…", "tags": ["…"],
 "publisher": "…", "description": "…", "coverUrl": "…", "blocked": false,
 "volumes": [{"name": "…", "chapterCount": 10, "key": "<fingerprint>", "hasIllustrations": true}]}
```

- 章节清单一变，`key` 就会变。服务器靠它标出有更新的卷。
- 来源撤下正文时（例如因为版权），`blocked` 为 true。

### `probe <fromId> <toId>`（选用）

给书目列表必须通过引擎连接方式取得的来源使用。依序为每个书号输出一行 JSON，请求间隔由引擎自行控制：

```json
{"id": "5", "title": "…", "author": "…", "status": "…", "tags": [], "publisher": "…",
 "description": "…", "updated": "2026-11-25", "words": "123456", "blocked": false, "coverUrl": "…"}
{"id": "6", "missing": true}
```

### `inspect <spec.json>`（选用）

下载前先抽样分卷，让服务器比较各来源：

```json
{"bookId": "1", "volumes": ["…"], "checkImages": 1}
```

目录只读一次，接着每卷读插图章节的第一页和第一个正文章节的开头（若网站把转载信息放在插图页，引擎可以只读插图页，此时 `sampleChars` 为 null），并用 HEAD 请求检查最多 `checkImages` 张图片。依序为每卷输出一行 JSON，每卷完成就立即送出，请求间隔由引擎自行控制：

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
| `error` | `message` |

其他 stdout 与 stderr 的内容都保留为任务记录。只有每个要求的卷都产生了 `output`，才能以 0 结束。

暂停或重新启动的任务再次运行时，`outDir` 不变，所以引擎可以把缓存放在那里（它也是引擎的工作目录）。引擎启动前会先删除上一次留下的 EPUB；任务完成后，`outDir` 里除了最上层的 `*.log` 文件以外都会删除。

### `selftest`（选用）

运行离线检查（fixtures、导入），成功时以 0 结束。每个候选镜像都会在 smoke test 中运行它。

### 错误

失败时引擎以非 0 结束，并把 `{"error": "<给用户看的消息>"}` 印在 stdout 最后一行。`download` 失败时还要先发出同样消息的 `error` 事件；没有收到事件时，下载任务进程会改用这一行。

## 后处理

引擎只回传原始 EPUB。下载任务进程会用 `lib/epub/` 处理所有引擎的输出：转换成选定的字形（繁體或简体）、排版、质量标示与文件名。引擎不可自行做这些事。

## 升级引擎

```bash
scripts/update.sh <engine> <ref>   # 例如 bilinovel v0.2.53、wenku8 <commit>
```

脚本会修改版本锁定、构建候选镜像，并在切换前对每个引擎做 smoke test。上游若改了接口，只需修改该引擎的适配器。

## 添加引擎

1. 创建 `engines/<id>/engine.json` 与适配器，至少实现 `info` 和 `download`（来源需要时再加 `probe`）。
2. 若是新的运行环境，在 Dockerfile 加一个构建阶段。
3. 若是新的来源，在 `lib/sources/sources.dart` 登记它的显示名称与书目创建方式。
