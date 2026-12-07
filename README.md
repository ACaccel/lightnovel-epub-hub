# lightnovel-epub-hub

English | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

Self-hosted web service for searching light novels on 嗶哩輕小說 (bilinovel / linovelib) and 輕小說文庫 (wenku8) and downloading them as EPUB. Downloading is delegated to unmodified open-source tools wrapped as **engines** ([docs/engines.md](docs/engines.md)): [bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) for bilinovel and [mojimoon/wenku8](https://github.com/mojimoon/wenku8) for wenku8. Why these tools: [docs/sources.md](docs/sources.md). The server adds:

- **Local search across sources**: an index of each site's books (bilinovel ~5,500, wenku8 ~4,000). Results are merged per work and show which sources have it. The sites' own search needs a captcha or a login.
- **One book page for both sites**: the same work is matched across sources (title, author, aliases; correctable by hand), and volumes are aligned by number. Each volume can be downloaded from either source. By default wenku8 is chosen when it has the volume with an illustration chapter, since its scans are larger (setting `sourcePreference`). Copyright-withdrawn wenku8 books are flagged and never preferred.
- **Traditional by default**: OpenCC `s2tw` (Taiwan glyphs, no phrase rewriting); books already in Traditional are left as is. Untick per download for Simplified.
- **Traditional UI**: titles, tags, intros and volume names are shown through `s2tw` (display only; requests keep the site's original names).
- **Download state**: skips volumes already downloaded and flags volumes whose chapter list changed.
- **Quality labels** (`lib/epub/quality.dart`): the volume list flags volumes whose catalog has no illustration chapter. Downloaded files show the edition named by the repost credit (台版, 網譯, web 版, or 版本不明 when there is none), the source group and the illustration count. Images the site no longer serves are counted as missing, and the job shows a warning. Files from before this feature are analysed once at server start.
- **Follow books**: a daily check for new or changed volumes, with optional auto-download.
- **EPUB fixes**: correct `dc:language` and image media types, replace obsolete `<center>`.
- **Book layout** (`lib/epub/layout.dart`): indented paragraphs, real chapter headings, a cover page (using the full-size scan from the front matter when its pixels match the site's thumbnail), illustrations on their own pages with a volume's colour pages first, repost credits moved to a page at the end, drawn separator lines and half-width punctuation normalised. Translator notes stay inline. Applies to new downloads only.
- **Series**: volumes upstream leaves out of the series (上冊, 短篇集, 後日談 and similar names) get `calibre:series` set to the book title, without an index. Merged files get none.
- **Management**: retry failed jobs (unfinished volumes only), bulk-clear job records, and multi-select library files to delete or download as one ZIP.
- **Queue and library views**: drag queued jobs (or use the arrow keys on the handle) to change the download order; sort the library by download time, title, author, file count or size, and switch between the list and a cover grid. Both library choices are remembered per browser.
- **Parallel sources**: one download runs per source at a time, so a wenku8 job does not wait behind a bilinovel one.
- **Upstream release notice** in the UI (bili_novel_packer).
- **Chapter headings** are always added: the site's chapter bodies have none.

## Run

```bash
docker compose build            # or scripts/update.sh for engine bumps
docker compose up -d
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

The UI is at `https://<host>.<tailnet>.ts.net:8445`. The service binds to loopback only and has no login, so access control is the tailnet.

LCM monitors it as the monitoring-only resource `lightnovel-epub-hub` (HTTP check on `/api/status`, entry in `~/.config/lcm/seed-inventory`); deploys and rollbacks stay with the scripts here.

Data lives in `./data`:

| Path | Contents |
|---|---|
| `app.db` | SQLite: per-source index, cross-source links, jobs, downloads, follows, settings |
| `library/<book>/` | EPUBs; one folder per work whatever the source; folder name always Traditional, file name follows content (Simplified gets `（簡）` on a clash) |
| `jobs/<id>/` | Per-job log, kept 7 days |
| `cache/covers/` | Cover cache |
| `logs/` | Upstream log |

## Configuration (environment)

| Variable | Default | Purpose |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | Listen address (image sets `HOST=0.0.0.0`) |
| `DATA_DIR` | `data` | Data root |
| `WEB_DIR` | `web` | Static UI |
| `JOB_BIN` | `dart run bin/job.dart` | Job executable |
| `ENGINES_DIR` | `engines` (image: `/app/engines`) | Engine manifests and runtimes |
| `WENKU8_COOKIE` | unset | Optional wenku8 cookie; not needed for book pages and downloads |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | from image | Pinned upstream tag shown in the UI |
| `UPSTREAM_CHECK` | on | `0` disables the daily GitHub tag lookup |
| `OPENCC_BIN` | `opencc` | OpenCC CLI |

## Updating engines

Each engine pins its upstream: bilinovel in `pubspec.yaml` (resolved commit in `pubspec.lock`), wenku8 in `engines/wenku8/engine.json`.

```bash
scripts/update.sh bilinovel v0.2.53   # bump, build, smoke-test, swap, commit
scripts/update.sh wenku8 <commit>
git push
scripts/rollback.sh                   # back to the previous image if needed
```

`update.sh` stops before touching the running service if any of these fail:

- the bilinovel adapter no longer compiles against the new upstream;
- the smoke test fails. It runs every engine's offline `selftest`, looks up one known book per source, and checks OpenCC and SQLite.

If an upstream changed its API, fix only that engine's adapter (`lib/upstream/adapter.dart` or `engines/<id>/adapter.py`).

## Design

- **Engines** ([docs/engines.md](docs/engines.md)): every download tool runs as its own process behind one command-line protocol (`info`, `download`, optional `probe`). Each engine has its own runtime and pinned version, so adding or updating one touches only its directory. `lib/upstream/adapter.dart` is the only file that imports bili_novel_packer; `engines/wenku8/adapter.py` is the only code that touches mojimoon/wenku8.
- **Jobs**: each download runs `bin/job.dart` in its own work directory. It drives the engine, then post-processes every EPUB with `lib/epub/` (Traditional conversion, layout, quality labels), whatever the source. Progress reaches the server as prefixed JSON lines on stdout.
- **Concurrency**: at most one job per source. bili_novel_packer rate-limits itself to 15 text and 10 image requests per minute; mojimoon/wenku8 paces requests and backs off on HTTP 429.
- **Catalogs**: bilinovel's listing pages are crawled at one page per 6 s, then refreshed daily. wenku8 lists books only to logged-in users, so its index probes book pages one id at a time through the engine (about 2 s each). The first pass takes a few hours; new ids are checked daily and everything again weekly.
- **Matching**: books share a work key (normalized title without a trailing alias). Failing that, the same author and one title containing the other count as a match. Manual links and unlinks are kept in `work_links`.

## Development

Dart is not needed on the host. Use the toolchain image:

```bash
docker build -t lightnovel-epub-hub-dev -f docker/dev.Dockerfile docker
alias d='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v "$PWD":/app -w /app lightnovel-epub-hub-dev dart'
d pub get && d format . && d analyze && d test
```

UI without a backend: serve `web/` statically and open `index.html?mock`.

## Uninstall

```bash
sudo tailscale serve --https=8445 off
lcm resource retire lightnovel-epub-hub --reason uninstall --confirm lightnovel-epub-hub  # then: lcm resource unmanage ...; drop the seed-inventory line
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous 2>/dev/null
rm -rf ~/lightnovel-epub-hub   # also deletes downloaded EPUBs in data/
```

## License

MIT, see [LICENSE](LICENSE). The engines' upstream tools are fetched at build time under their own licenses (both MIT). Content downloaded from the sites belongs to its rights holders; this project is meant for personal, self-hosted use.
