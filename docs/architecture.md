# Architecture

English | [繁體中文](zh-TW/architecture.md) | [简体中文](zh-CN/architecture.md)

lightnovel-epub-hub is one Dart server process with a SQLite database, a static web UI, and download engines that run as child processes. It searches a local index of two sites (bilinovel, wenku8), compares their editions volume by volume, and downloads EPUBs into a library split by script (繁體, 简体). Setup is in [README.md](../README.md), running it in [operations.md](operations.md), the engine protocol in [engines.md](engines.md), and why these upstream tools in [sources.md](sources.md).

## Components

| Component | Where | Role |
|---|---|---|
| Server | `bin/server.dart`, `lib/web/` | JSON API, OPDS catalog (`opds.dart`, one per script root), static files, hourly scheduler. One isolate, one SQLite connection (`lib/db.dart`). |
| Job process | `bin/job.dart`, `lib/jobs/` | One download. The server starts it per job and talks to it through a JSON input file and tagged stdout lines (`job_protocol.dart`). |
| Engines | `engines/<id>/`, `lib/engines/` | One upstream tool each, behind a CLI protocol ([engines.md](engines.md)). `lib/engines/` holds the manifest, registry and subprocess client. |
| Upstream adapters | `lib/upstream/adapter.dart`, `engines/wenku8/adapter.py` | The only code that touches upstream tools. |
| Catalog | `lib/catalog/` | Per-source indexers, normalization, search, cross-source matching and volume alignment. |
| Probe | `lib/probe/` | Samples volumes before download through the engines' `inspect` command, with a cache. |
| Post-processing | `lib/epub/` | Turns raw engine EPUBs into the final file, for every source. |
| Library | `lib/library/` | Folder layout per script, file placement, script conversion, and the library folder's location (movable in the Windows build). |
| Export and import | `lib/transfer/` | One ZIP with a database snapshot and optionally the library files; an import replaces the rows and merges the files. |
| Follow and update checks | `lib/follow/`, `lib/update/` | New or changed volumes of followed works; upstream tag check; the Windows build's own update (`app_update.dart`). |
| Web UI | `web/` | Plain JS, no build step. `?mock` runs it without a backend. |
| Windows bundle | `lib/bundle.dart`, `scripts/build-windows.ps1`, `packaging/windows/` | A portable folder with compiled executables, an embedded Python for wenku8 and OpenCC. When `bin\job.exe` sits beside the server, paths default to the folder and the bind is forced to loopback. The app window (`packaging/windows/app/`, C#) starts `bin\server.exe --shell` without a console, shows the UI in WebView2 and keeps a tray icon; closing stdin stops the server, and a job object ends the server and its downloads if the window dies. `/api/status` reports `bundle`, and the UI hides the reader catalog there; in the window, library files open in place and the settings pick the library folder. |

## Data flow

1. **Index.** Each source has an indexer. bilinovel listing pages are crawled; wenku8 book pages are probed one id at a time. Both write to the `books` table, and search reads only that table, because the sites' own search needs a captcha or login.
2. **Book page.** `works.dart` groups books of both sources into one work (title and author matching, manual `work_links`) and aligns their volumes (subtitle first, then number, manual `volume_links`). Lookups for each source run in parallel with a time limit (`lib/web/settle.dart`), so a slow source shows as loading instead of blocking the page.
3. **Probe.** Opening a book queues its volumes for `inspect`. The result (edition, illustration count, dead images) is cached in `probes`, and `recommendSource` in `lib/sources/preference.dart` picks a source per volume.
4. **Job.** A download is a row in `jobs`. `JobRunner` runs one job per source at a time, each in its own `bin/job.dart` process, which drives the engine's `download` command.
5. **Post-processing.** The job process rewrites every EPUB with `lib/epub/`: script conversion with OpenCC, language and media types, layout, cover, quality analysis, file name.
6. **Placement.** The server stores the file under `library/<script>/<book>/` and records it in `downloads`. A re-download with the same source, edition and volumes replaces its file; any other file keeps its place and gets `［edition・source］` added to its name. Script conversion later adds a copy in the other script root without contacting the site.

## Behavior worth knowing

- A job interrupted by a restart resumes with the volumes not stored yet. A merged job (all volumes in one file) starts over.
- Pausing a job ends its process the same way; it keeps its queue place and waits until resumed. Pausing all holds the queue (`jobs.paused` in `kv`) and returns running jobs to its head. Both outlast a restart.
- App update (Windows window only): the server checks `releases/latest` daily, downloads the zip, checks the SHA-256 GitHub publishes and unpacks it to `data\update\staged\`. Applying pauses the queue, backs up `app.db` and prints `update-ready <folder>`; the window copies its exe to `data\update\updater\` and quits, and that copy swaps every top-level entry except `data\` (old ones go to `data\update\previous\`), starts the new version and waits up to 2 min for it to signal `Local\lightnovel-epub-hub-updated` when its server is ready; a tray icon shows meanwhile. Otherwise it puts the old files back, removes the new version's `-wal`/`-shm` and then restores the database, and starts the old version with `--update-failed <version>`. The next start resumes the queue the update paused; if the backup fails (a full disk), apply resumes it at once. The backup `data\update\app.db.bak` stays until the next update; the rest of `data\update\` is removed 10 min after a start. Each window start keeps the previous server log as `server.prev.log`, so a rollback keeps the failed version's log. Log: `data\logs\update.log`.
- Probes run one process per source at a time, sources in parallel. A book's probing pauses when its page stops polling for 30 s. A rate limit pauses the source (2 min, doubling up to 32 min) and keeps its volumes queued. While a book page looks up a source, that source starts no new probe batch, since the sites rate-limit per address.
- Source health (`lib/health/`): once a day each source's engine fetches a known book, retried once after 2 min. Downloads, probes and catalog runs also report their outcome: 5 failures within 24 h with no success in between mark the source failing, and any success clears it. A failing source is checked every hour. Rate limits never count. The state is in `kv` and shown in the UI and in `/api/status`.
- Catalogs: both sources are checked daily and read in full weekly. bilinovel listing pages are crawled at 6 s per page (daily until a page has nothing new, resuming after a failed run), plus the Web轻小说 listing to mark web versions. wenku8 lists books only to logged-in users, so its ids are probed one at a time; daily only ids past the highest known one, and a book found missing is deleted only when a pass a day or more later finds it missing again.
- Works match by normalized title (Japanese kanji forms and Traditional folded to Simplified; a trailing bracket counts as an alias unless it names a sequel, side story or collection), or by the same author with one title containing the other. A match must be each book's best candidate seen from both sides, so a web version listed as a book of its own never matches the 文庫 one.
- Volumes align by subtitle first (allowing small translation differences), then by number. When several subtitle pairs contradict the numbers, the sources number the work differently and the remaining volumes are left for a manual volume link.

## Constraints

- Both sites rate-limit per address and wenku8 sits behind Cloudflare, so the engines' pacing and the probe rules above are limits, not tuning.
- Tests never hit the network; engine fixtures are checked by each engine's `selftest`.
- The image runs read-only as UID 1000 with only `/data` and `/tmp` writable.
- The web UI's Content-Security-Policy (`lib/web/static_files.dart`) allows only same-origin scripts, styles and requests, and `data:` images: no inline scripts, event-handler attributes or `style` attributes; app.js sets styles through the CSSOM.
- The same code runs on Linux and Windows. Platform differences stay in the engine manifest (`command_windows`), `lib/bundle.dart` and `lib/jobs/process_tree.dart` (Windows has no SIGTERM, so a cancel ends the process tree with `taskkill`).
- The server is single-isolate and shares one SQLite connection. Anything that blocks for long belongs in a child process.

## Key Decisions

**Each engine is a separate process behind one CLI protocol.**
Upstream tools bring their own language, dependencies and failure modes; a process boundary keeps them from the server and from each other, and a new source adds a directory. Rejected: linking upstream libraries into the server.

**Never patch upstream; couple only in `lib/upstream/adapter.dart` and `engines/wenku8/adapter.py`.**
Patches rot with every upstream release and make `scripts/update.sh` unsafe. Upstream quirks are fixed in the adapter or in `lib/epub/`. Rejected: forking the tools.

**All post-processing lives in `lib/epub/`, for every source.**
Engines return raw EPUBs, so layout, script, cover and quality behave the same whatever the source and survive an engine swap. Rejected: per-engine fixes.

**Separate `繁體/` and `简体/` library roots, with names in each script.**
A reader should see one script only, and file and folder names must read naturally in it. A book can exist in both. Rejected: one tree with a script suffix on files, which mixes scripts in every listing.

**SQLite holds all state; the library holds only EPUB files.**
One file holds catalog, jobs, downloads, probes and settings, so the data directory is `app.db` plus `library/`, and one connection in one isolate avoids locking. Rejected: a server database, which needs another container for a personal service.

**An import replaces the rows over the live connection instead of swapping `app.db`.**
Every component holds the one shared connection, so copying the archive's rows in one transaction changes the data without a restart, which the Windows build has no supervisor for. An archive from an older schema is migrated on its own copy first; a newer one is refused. Rejected: replacing the file and restarting the process.

**The book side panel never resizes or reflows the page.**
Content keeps its width and only shifts left to clear the panel (`body.has-panel` rules in `web/app.css`); it narrows only when the window cannot hold both. Library covers open the panel instead of expanding in the grid, so the grid never jumps. Rejected: expanding a cover inside the grid, which split its row and shrank the cover, and a panel that widened the page, which resized every cover.

**Library paths in the database always use `/`.**
`downloads` rows and library keys are built with `p.posix`, so an exported database and its ZIP entries work on both Linux and Windows; file system calls accept `/` on Windows too. Rejected: native separators, which make an export from one platform miss every file on the other.

**Windows ships as a portable folder, not an installer or a single executable.**
Unzipping is the whole install: data stays in `data\` beside the program, nothing needs administrator rights, and removing the folder removes everything. wenku8 runs on the python.org embeddable Python rather than a PyInstaller executable, which antivirus products often flag. Rejected: an installer (needs signing and an uninstaller) and one self-extracting file (slower start, more false positives).

**The Windows window is a small WebView2 host around the same web UI.**
Users expect an app window with its own icon that can keep downloading in the tray, while the UI stays one code base for Docker and Windows. The host targets .NET Framework 4.8, which Windows 10 and 11 include, so users install nothing; its window preferences live in `data\window.json` and reach the settings dialog over WebView2 messages. Rejected: Edge app mode (Edge's icon, no tray, the server's lifetime separate from the window) and a native UI rewrite.

**Opening files and picking folders go through the window, never an HTTP endpoint.**
The server has no login, and any website open in the user's browser can send requests to `127.0.0.1`, so an endpoint that opens files would let it start programs. The page asks the WebView2 host instead, which only answers pages from the server's address and opens only existing `.epub` files. Rejected: `/api/files/<id>/open`.

**The API refuses requests that another website sends.**
For the same reason, a request whose `Sec-Fetch-Site` is not `same-origin` or `none` gets 403 when it changes state or goes to `/api/` (exports and ZIPs are GETs that fill the disk), so a page in the user's browser cannot delete files, change settings, start an update or build archives. A missing header passes, for scripts and older browsers. DNS rebinding makes such a page same-origin, so the Windows build (plain HTTP on 127.0.0.1) also accepts only the `Host` `127.0.0.1`, `localhost` or `[::1]`; Docker is reached through tailscale's HTTPS, where a rebound name fails the certificate check. Rejected: a CSRF token (state in every page and fetch for the same protection on current browsers) and an `Origin` or `Host` allowlist in Docker (the address depends on the tailnet name).

**The Windows library folder is stored beside the database, and only recorded files move.**
`data\library.json` names a folder the user chose; it is not in `app.db`, so an export taken to another computer never points at a folder that exists only on this one. A chosen folder may hold the user's other books, so moving, exporting and pruning touch only the files `downloads` records, a different file already at the target stops the move, and a failed move puts every file back. A move writes its target to `library.json` before touching a file, and a start that finds it there renames the moved files back, so a crash midway also leaves the library whole in one place. Targets in the program folder (other than in `data\`) and in `data\update`, `data\jobs` and `data\cache` are refused, since an update or cleanup deletes them. Rejected: a setting row in `kv`, and moving or listing the whole folder tree.

**The Windows build updates itself through a copy of the old version's window.**
A running program cannot replace its files on Windows, so the window copies its own exe out of the folder to do the swap; it is the version the user already runs, so its install and rollback steps are the ones that were tested. The new version only has to set the named event once its server is ready, and the `--apply-update` arguments, that event and the `VERSION` file stay fixed across releases. The zip is trusted through GitHub's HTTPS and its published SHA-256, since the build is unsigned. Rejected: a separate updater program (one more file to ship and keep compatible) and an installer framework (needs signing and an install location).

**Loopback bind plus tailnet instead of an app login.**
The service binds to `127.0.0.1` (compose publishes the port on loopback only) and `tailscale serve` exposes it to the tailnet, so access control is the network's. Rejected: accounts and sessions, which add attack surface and state for a single-user tool. Exposing the port beyond loopback removes all protection.
