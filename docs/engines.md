# Download engines

English | [繁體中文](zh-TW/engines.md) | [简体中文](zh-CN/engines.md)

The server does not scrape sites itself. Each **engine** wraps one upstream tool behind the protocol below and runs as a separate process. Adding a tool, or updating one, touches only its `engines/<id>/` directory. A Dart engine also touches its `bin/engine_<id>.dart` entry point.

## Layout

```
engines/<id>/
  engine.json      manifest (below)
  adapter.*        translates the upstream tool to this protocol (Python engines)
  engine           launcher of a Dart engine, whose adapter is built with the server
  ...              runtime files (requirements.txt, fixtures)
```

In the image every engine lives in `$ENGINES_DIR/<id>/` (default `/app/engines`). Python engines get a private `venv/` and the upstream checkout in `upstream/`. The Dockerfile builds both from the manifest, so engines never share dependencies.

## Manifest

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

| Field | Meaning |
|---|---|
| `sources` | Source ids the engine serves. The first engine listed for a source serves it. |
| `upstream.ref` | Pinned tag or commit. For `runtime: dart` it is informational; the pin lives in `pubspec.yaml`. |
| `runtime` | `python` (Dockerfile builds a venv and checks out `upstream.ref`) or `dart` (built with the server). |
| `command` | Argv prefix. `{dir}` is the engine directory. |
| `command_windows` | Optional argv prefix for the Windows build, where launchers and interpreter paths differ (the compiled `.exe`, the embeddable Python in `python/`). Falls back to `command`. |
| `capabilities` | Subset of the commands below. |

## Commands

Book ids are strings on the wire. Volumes are identified by their **name** exactly as `info` returns it.

### `info <bookId>`

Prints one JSON object and exits 0:

```json
{"id": "1", "title": "…", "author": "…", "status": "…", "tags": ["…"],
 "publisher": "…", "description": "…", "coverUrl": "…", "blocked": false,
 "volumes": [{"name": "…", "chapterCount": 10, "key": "<fingerprint>", "hasIllustrations": true}]}
```

- `key` changes when the chapter list changes. The server uses it to flag updated volumes.
- `blocked` is true when the source withdrew the text, for example for copyright reasons.

### `probe <fromId> <toId>` (optional)

Used for sources whose book list needs the engine's transport. Prints one JSON line per id, in order, and paces requests itself:

```json
{"id": "5", "title": "…", "author": "…", "status": "…", "tags": [], "publisher": "…",
 "description": "…", "updated": "2026-11-25", "words": "123456", "blocked": false, "coverUrl": "…"}
{"id": "6", "missing": true}
```

### `inspect <spec.json>` (optional)

Samples volumes before a download so the server can compare sources:

```json
{"bookId": "1", "volumes": ["…"], "checkImages": 1}
```

Reads the catalog once, then per volume the illustration chapter's first page and the start of the first text chapter (an engine may read only the illustration page when its site puts the credits there; `sampleChars` is then null), and checks up to `checkImages` images with a HEAD request. Prints one JSON line per volume, in order, flushed as each finishes, and paces requests itself:

```json
{"volume": "…", "creditLines": ["台版 转自 轻之国度"], "illustrations": 14,
 "illustrationsPartial": false, "imagesChecked": 1, "imagesDead": 0,
 "sampleChars": 793, "blocked": false}
{"volume": "…", "error": "…"}
```

| Field | Meaning |
|---|---|
| `creditLines` | Raw lines that may credit the edition, a repost source or a translator (containing `转自`, `转载`, `台版`, `网译` or `翻译`, either script); the server reads editions and groups from them with the rules it applies to downloaded files. |
| `illustrations` | Images on the illustration chapter's first page. Without an illustration chapter: images on the sampled text page, or null when there are none. |
| `illustrationsPartial` | `illustrations` is a lower bound: the illustration chapter has more pages, or the count comes from one text page. |
| `sampleChars` | Text characters on the sampled text page; null when no text page was read. |
| `blocked` | The text page shows a withdrawal notice. |

A failure of one volume is an `error` line; a failure of the whole call (catalog, rate limit) follows the error rule below.

### `download <spec.json>`

```json
{"bookId": "1", "volumes": ["…"], "merge": false, "outDir": "/abs/dir"}
```

Writes raw EPUBs under `outDir` and reports on stdout with lines prefixed `@@ENGINE `:

| Event | Fields |
|---|---|
| `total` | `chapters` |
| `label` | `label` (volume being packed) |
| `progress` | `done` (chapters so far) |
| `output` | `path` (absolute), `volumes` (names in the file) |
| `warning` | `message`, optional `missingImages` |
| `error` | `message` |

Other stdout and stderr lines are kept as the job log. Exit 0 only when every requested volume produced an `output`.

`outDir` stays the same when a paused or restarted job runs again, so an engine may keep a cache there (it is also the engine's working directory). EPUBs from an earlier attempt are deleted before the engine starts; once the job is done, everything in `outDir` except top-level `*.log` files is deleted.

### `selftest` (optional)

Runs offline checks (fixtures, imports) and exits 0 on success. Smoke tests run it in every candidate image.

### Errors

On failure an engine exits non-zero and prints `{"error": "<user-facing message>"}` as its last stdout line. A failing `download` first sends the same message as an `error` event; the job falls back to the plain line when no event came.

## Post-processing

Engines return raw EPUBs. The job process then applies `lib/epub/` to every engine's output: conversion into the chosen script (繁體 or 简体), layout, quality labels and file naming. An engine must not do these itself.

## Updating an engine

```bash
scripts/update.sh <engine> <ref>   # e.g. bilinovel v0.2.53, wenku8 <commit>
```

The script edits the pin, builds a candidate image and smoke-tests every engine before swapping. If upstream changed its API, fix only that engine's adapter.

## Adding an engine

1. Create `engines/<id>/engine.json` and an adapter that implements `info` and `download` (plus `probe` if the source needs it).
2. For a new runtime, add a build stage in the Dockerfile.
3. For a new source, register its display name and catalog strategy in `lib/sources/sources.dart`.
