# lightnovel-epub-hub

English | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

Self-hosted web service that searches light novels on 嗶哩輕小說 (bilinovel) and 輕小說文庫 (wenku8) and downloads them as EPUB. Downloads run through unmodified open-source tools wrapped as **engines** ([docs/engines.md](docs/engines.md)): [bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) and [mojimoon/wenku8](https://github.com/mojimoon/wenku8) ([why these](docs/sources.md)).

## Features

- **Search both sites** from a local index (the sites' own search needs a captcha or login). One result and one book page per work; volumes are aligned across sources and each can come from either site (default: wenku8 when it has illustrations, setting `sourcePreference`).
- **Traditional Chinese** by default (OpenCC `s2tw`) for EPUBs and the UI; Simplified on request.
- **Editions side by side**: the same volume from another source or edition (台版, 網譯, web 版) is kept as a separate file. The library filters by script, source and edition.
- **Quality labels**: edition and repost group from the credit line, illustration count, missing images.
- **Book layout**: indented paragraphs, chapter headings, full-size cover, illustrations on their own pages, credits moved to the end, `calibre:series` where upstream omits it.
- **Follow books**: daily check for new or changed volumes, optional auto-download.
- **Queue and library**: reorderable queue, one download per source at a time, retry, multi-select delete or ZIP download, list or cover view.

## Run

```bash
docker compose up -d --build
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

The UI is at `https://<host>.<tailnet>.ts.net:8445`. There is no login: the service binds to loopback and the tailnet controls access. LCM monitors it as `lightnovel-epub-hub` (`/api/status`).

Data in `./data`: `app.db` (SQLite), `library/<book>/` (EPUBs, one Traditional-named folder per work), `jobs/<id>/` (logs, kept 7 days), `cache/`, `logs/`.

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | Listen address (image: `0.0.0.0`) |
| `DATA_DIR` / `WEB_DIR` / `ENGINES_DIR` | `data` / `web` / `engines` | Paths |
| `JOB_BIN` | `dart run bin/job.dart` | Job executable |
| `WENKU8_COOKIE` | unset | Optional; not needed for downloads |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | from image | Pinned upstream tag shown in the UI |
| `UPSTREAM_CHECK` | on | `0` disables the daily upstream tag check |
| `OPENCC_BIN` | `opencc` | OpenCC CLI |

## Updating engines

```bash
scripts/update.sh bilinovel v0.2.53   # or: scripts/update.sh wenku8 <commit>
git push
scripts/rollback.sh                   # previous image, if needed
```

`update.sh` builds and runs the smoke test (every engine's offline selftest, one live lookup per source, OpenCC, SQLite) before it swaps the running service and commits. If upstream changed its API, fix only that engine's adapter.

## Design

- Each engine is a separate process behind one CLI protocol, with its own runtime and pinned version. Only `lib/upstream/adapter.dart` and `engines/wenku8/adapter.py` touch upstream code.
- A job runs `bin/job.dart`, which drives the engine and post-processes every EPUB in `lib/epub/`, whatever the source. The server then places the file: a re-download with the same source, edition and volumes replaces its file; any other file gets `［edition・source］` added to its name.
- Catalogs: bilinovel listing pages are crawled (6 s per page, refreshed daily); wenku8 book pages are probed one id at a time (new ids daily, all weekly).
- Works match by normalized title, or by the same author with one title containing the other. Manual links are kept in `work_links`.

## Development

No Dart on the host; [CLAUDE.md](CLAUDE.md) lists the toolchain image and checks. To try the UI without a backend, serve `web/` and open `index.html?mock`.

## Uninstall

```bash
sudo tailscale serve --https=8445 off
lcm resource retire lightnovel-epub-hub --reason uninstall --confirm lightnovel-epub-hub  # then unmanage and drop its seed-inventory line
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous 2>/dev/null
rm -rf ~/lightnovel-epub-hub   # includes downloaded EPUBs
```

## License

MIT ([LICENSE](LICENSE)). The engines' upstream tools (both MIT) are fetched at build time. Downloaded content belongs to its rights holders; this project is for personal use.
