# lightnovel-epub-hub

English | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

Self-hosted web service that searches light novels on 嗶哩輕小說 (bilinovel) and 輕小說文庫 (wenku8) and downloads them as EPUB. Downloads run through unmodified open-source tools wrapped as **engines** ([docs/engines.md](docs/engines.md)): [bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) and [mojimoon/wenku8](https://github.com/mojimoon/wenku8) ([why these](docs/sources.md)).

## Features

- **Search both sites** from a local index (the sites' own search needs a captcha or login), optionally limited to one source. One result and one book page per work.
- **Compare sources**: the book page lines up each volume across sources, one column per site, and pre-selects a recommended source per volume (edition, illustrations, broken images; on a tie, 嗶哩, which places illustrations in the text where 輕庫 keeps them all in one chapter). Tabs show each site's own volume list.
- **Probe before download**: opening a book samples every volume (credit line, illustration count, one image check), first and latest volumes first, and infers the rest until confirmed. Results are cached for 30 days.
- **繁體 or 简体 per browser** (default 繁體): the UI, new downloads and the library view follow it. Files live under `library/繁體/` or `library/简体/`, and a book can be converted into the other script without re-downloading.
- **Editions side by side**: the same volume from another source or edition (台版, 網譯, web 版) is kept as a separate file. The library filters by script, source and edition.
- **Quality labels**: edition and repost group from the credit line, illustration count, missing images.
- **Book layout**: indented paragraphs, chapter headings, full-size cover, illustrations on their own pages, credits moved to the end, `calibre:series` where upstream omits it.
- **Follow works**: daily check of every source for new or changed volumes, optional auto-download.
- **Queue and library**: reorderable queue, one download per source at a time, retry, multi-select delete or ZIP download, list or cover view. A cover opens the book page, which lists the work's downloaded files first.
- **Resources**: the header's 資源 link (in settings on phones) lists a reader (Readest, with read-aloud), an Android text-to-speech engine (Edge TTS Engine), Calibre, and the open-source tools this service runs on.

## Run

```bash
docker compose up -d --build
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

The UI is at `https://<host>.<tailnet>.ts.net:8445`. There is no login: the service binds to loopback and the tailnet controls access. LCM monitors it as `lightnovel-epub-hub` (`/api/status`).

Data in `./data`: `app.db` (SQLite), `library/繁體/<書名>/` and `library/简体/<书名>/` (EPUBs, names in each script; older layouts are moved at start), `jobs/<id>/` (logs, kept 7 days), `cache/`, `logs/`.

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
- A job interrupted by a restart resumes with the volumes it has not stored yet; a merged job starts over.
- Probes run the engines' `inspect` command: one process per source at a time, sources in parallel. A book's probing pauses when its page stops polling for 30 s. A rate limit pauses the source (2 min, doubling up to 32 min) and keeps its volumes queued. While a book page looks up a source, that source starts no new probe batch, since the sites rate-limit per address; a source still loading after 3 s shows as 讀取中 and fills in when it arrives.
- Catalogs: both sources are checked daily and read in full weekly. bilinovel listing pages are crawled (6 s per page; daily, newest pages until one has nothing new, resuming after a failed run, plus the Web轻小说 listing to mark web versions). wenku8 lists books only to logged-in users, so its book pages are probed one id at a time (daily only ids past the highest known one, so changes to known books wait for the weekly pass; a book found missing is deleted only when a pass a day or more later finds it missing again).
- Works match by normalized title (Japanese kanji forms and Traditional folded to Simplified; a trailing bracket counts as an alias unless it names a sequel, side story or collection), or by the same author with one title containing the other. A match must be each book's best candidate seen from both sides, so when a source lists a web version as a book of its own next to the 文庫 one (a "(Web)" title, or a book bilinovel files under Web轻小说), only the 文庫 one matches. Manual links are kept in `work_links`.
- Volumes align by subtitle first (the name after the title and number, allowing small translation differences), then by volume number. When several subtitle pairs contradict the numbers, the sources number the work differently (short story collections counted with the main volumes in one, apart in the other) and the rest of the volumes do not pair by number; those are left for a manual volume link.

## Development

No Dart on the host; [AGENTS.md](AGENTS.md) lists the toolchain image and checks. To try the UI without a backend, serve `web/` and open `index.html?mock`.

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
