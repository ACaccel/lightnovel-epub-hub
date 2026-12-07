# 下载引擎

[English](../engines.md) | [繁體中文](../zh-TW/engines.md) | 简体中文

> 本文是 [engines.md](../engines.md) 的翻译，内容以英文版为准。

服务器本身不抓取网站。每个**引擎**把一个上游工具包装在下列协议之后，以独立进程运行。添加或升级工具时，只会动到它的 `engines/<id>/` 目录；Dart 引擎另外还有自己的 `bin/engine_<id>.dart` 进入点。

## 目录结构

```
engines/<id>/
  engine.json      配置文件（见下）
  adapter.*        把上游工具转成本协议的适配器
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
  "capabilities": ["info", "download", "probe", "selftest"]
}
```

| 字段 | 意义 |
|---|---|
| `sources` | 引擎服务的来源 id。同一来源由第一个列出它的引擎负责。 |
| `upstream.ref` | 锁定的 tag 或 commit。`runtime: dart` 时仅供参考，实际锁定在 `pubspec.yaml`。 |
| `runtime` | `python`（Dockerfile 创建 venv 并 checkout `upstream.ref`）或 `dart`（与服务器一起构建）。 |
| `command` | 指令前段。`{dir}` 代表引擎目录。 |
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

### `selftest`（选用）

运行离线检查（fixtures、导入），成功时以 0 结束。每个候选镜像都会在 smoke test 中运行它。

### 错误

失败时引擎以非 0 结束，并把 `{"error": "<给用户看的消息>"}` 印在 stdout 最后一行。

## 后处理

引擎只回传原始 EPUB。下载任务进程会用 `lib/epub/` 处理所有引擎的输出：繁体转换、排版、质量标示与文件名。引擎不可自行做这些事。

## 升级引擎

```bash
scripts/update.sh <engine> <ref>   # 例如 bilinovel v0.2.53、wenku8 <commit>
```

脚本会修改版本锁定、构建候选镜像，并在切换前对每个引擎做 smoke test。上游若改了接口，只需修改该引擎的适配器。

## 添加引擎

1. 创建 `engines/<id>/engine.json` 与适配器，至少实现 `info` 和 `download`（来源需要时再加 `probe`）。
2. 若是新的运行环境，在 Dockerfile 加一个构建阶段。
3. 若是新的来源，在 `lib/sources/sources.dart` 登记它的显示名称与书目创建方式。
