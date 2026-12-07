# bili-novel-server

Self-hosted web service for searching 嗶哩輕小說 (bilinovel / linovelib) and downloading light novels as EPUB. It wraps the unmodified [bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) library and adds:

- **Local search**: an index of the site's book list (~5,500 books). The site's own search requires a captcha.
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
- **Upstream release notice** in the UI.
- **Chapter headings** are always added: the site's chapter bodies have none.

## Run

```bash
docker compose build            # or scripts/update.sh for upstream bumps
docker compose up -d
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

The UI is at `https://<host>.<tailnet>.ts.net:8445`. The service binds to loopback only and has no login, so access control is the tailnet.

LCM monitors it as the monitoring-only resource `bili-novel-server` (HTTP check on `/api/status`, entry in `~/.config/lcm/seed-inventory`); deploys and rollbacks stay with the scripts here.

Data lives in `./data`:

| Path | Contents |
|---|---|
| `app.db` | SQLite: index, jobs, downloads, follows, settings |
| `library/<book>/` | EPUBs; folder name always Traditional, file name follows content (Simplified gets `（簡）` on a clash) |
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
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | from image | Pinned upstream tag shown in the UI |
| `UPSTREAM_CHECK` | on | `0` disables the daily GitHub tag lookup |
| `OPENCC_BIN` | `opencc` | OpenCC CLI |

## Updating upstream

The upstream tag is pinned in `pubspec.yaml`, and the resolved commit is recorded in `pubspec.lock`.

```bash
scripts/update.sh v0.2.53   # bump, build, smoke-test, swap, commit
git push
scripts/rollback.sh         # back to the previous image if needed
```

`update.sh` stops before touching the running service if any of these fail:

- the adapter no longer compiles against the new upstream;
- the smoke test fails (it fetches book 1000's metadata and checks OpenCC and SQLite).

## Design

- `lib/upstream/adapter.dart` is the only file that imports upstream. It uses only the public `BiliNovelSource`, `NovelPacker`, `PackOption` and model classes.
- Each download runs as a separate process (`bin/job.dart`) in its own work directory. Upstream writes to the cwd and stdout and uses a global logger, so a separate process keeps that away from the server. Progress is reported through prefixed JSON lines on stdout.
- Jobs run one at a time. Upstream already rate-limits, at 15 text requests and 10 image requests per minute.
- The catalog index crawls `/wenku/lastupdate_*` pages at one page per 6 s. After that it refreshes incrementally every day.

## Development

Dart is not needed on the host. Use the toolchain image:

```bash
docker build -t bili-novel-server-dev -f docker/dev.Dockerfile docker
alias d='docker run --rm -u 1000:1000 -e HOME=/tmp -e PUB_CACHE=/app/.dart_tool/pub-cache -v "$PWD":/app -w /app bili-novel-server-dev dart'
d pub get && d format . && d analyze && d test
```

UI without a backend: serve `web/` statically and open `index.html?mock`.

## Uninstall

```bash
sudo tailscale serve --https=8445 off
lcm resource retire bili-novel-server --reason uninstall --confirm bili-novel-server  # then: lcm resource unmanage ...; drop the seed-inventory line
docker compose down --rmi all
docker image rm bili-novel-server-dev bili-novel-server:previous 2>/dev/null
rm -rf ~/bili-novel-server   # also deletes downloaded EPUBs in data/
```
