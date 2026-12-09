# Operations

English | [繁體中文](zh-TW/operations.md) | [简体中文](zh-CN/operations.md)

How to deploy, configure, monitor, update and remove the service. Design is in [architecture.md](architecture.md).

## Deploy

First run:

```bash
docker compose up -d --build
sudo tailscale serve --bg --https=8445 http://127.0.0.1:8445
```

The UI is at `https://<host>.<tailnet>.ts.net:8445`, the OPDS catalog at `/opds/tw` and `/opds/cn` on the same address. There is no login: the service binds to loopback and the tailnet controls access.

Deploying a new version without downtime risk:

1. Build the candidate: `docker build -t lightnovel-epub-hub:candidate .`
2. Smoke test it (offline selftest of every engine, one live lookup per source, OpenCC, SQLite): `docker run --rm --read-only --tmpfs /tmp lightnovel-epub-hub:candidate /app/bin/smoke`
3. Keep the running image: `docker tag lightnovel-epub-hub:current lightnovel-epub-hub:previous`
4. Promote: `docker tag lightnovel-epub-hub:candidate lightnovel-epub-hub:current`
5. Restart on it: `docker compose up -d --no-build`

CI (`.github/workflows/ci.yml`) runs the checks in [AGENTS.md](../AGENTS.md) on every push and builds the image, but smoke-tests it with `--offline`: the sites may block hosted runners, so the live lookups only run here.

The compose service runs with all capabilities dropped, `no-new-privileges`, a 2 GB memory limit and 512 processes at most; raise `mem_limit` in `compose.yaml` if a large job is killed. Its health check calls `/api/status` with the image's `python3` (the image has no curl), so `docker ps` shows `healthy` once the server answers; as with the [monitoring](#monitoring) check, a failing source does not make it unhealthy. The settings apply at the next `docker compose up -d`.

A restart interrupts running downloads. They resume at the first unfinished volume when the service is back; a job that merges volumes into one file starts over. Deploy when the queue is idle if that matters, or pause all downloads first (the pause outlasts the restart).

## Data

Everything is in `./data` (mounted at `/data`):

| Path | Content |
|---|---|
| `app.db` | SQLite: catalog, jobs, downloads, probes, settings |
| `library/繁體/<書名>/`, `library/简体/<书名>/` | EPUBs, names in each script. Older layouts are moved at start. |
| `jobs/<id>/` | Job logs, kept 7 days |
| `transfer/` | An uploaded import awaiting confirmation, the database saved before the last import, temporary exports |
| `cache/`, `logs/` | Caches and logs |

To move or back up the data, use 匯出 in the settings dialog (the database, optionally with the library files) and 匯入 on the other side. An import first shows what the file holds, then replaces the database after saving the current one and adds the library files that do not exist yet; existing files are kept. An archive whose database records a file path outside the library is refused. 還原到匯入前 restores the saved database and deletes the files the import added; only the last import can be undone. An import waits while a download runs, and job logs are cleared because job ids change. Copying `data/` with the service stopped also works.

## Configuration

Read at startup; an invalid value stops the server with exit code 78.

| Variable | Default | Purpose |
|---|---|---|
| `HOST` / `PORT` | `127.0.0.1` / `8445` | Listen address (image: `0.0.0.0`) |
| `DATA_DIR` / `WEB_DIR` / `ENGINES_DIR` | `data` / `web` / `engines` | Paths |
| `JOB_BIN` | `dart run bin/job.dart` | Job executable |
| `WENKU8_COOKIE` | unset | Optional; not needed for downloads |
| `UPSTREAM_VERSION` / `UPSTREAM_VERSION_FILE` | from image | Pinned upstream tag shown in the UI |
| `UPSTREAM_CHECK` | on | `0` disables the daily upstream tag check |
| `OPENCC_BIN` | `opencc` | OpenCC CLI |
| `APP_UPDATE_URL` | GitHub `releases/latest` | Windows build: release feed of the update check (tests) |

The Windows folder changes these defaults ([Windows build](#windows-build)).

## Windows build

`scripts/build-windows.ps1` (PowerShell 5.1 or later, on Windows with the Dart SDK, the .NET SDK 8 or later, Python 3.13 and git on `PATH`) writes `dist\lightnovel-epub-hub\` and `dist\lightnovel-epub-hub-<version>-windows-x64.zip`. It compiles the server, job and bilinovel engine, builds the app window from `packaging/windows/app/` (NuGet restore in locked mode against `packages.lock.json`), fetches the pinned wenku8 upstream and installs its wheels into an embeddable Python, and adds OpenCC with the Microsoft C++ runtime DLLs it needs (`-VcRuntimeDir` names a folder that holds them; otherwise the newest of Visual Studio's redistributable folders and `System32`). The DLLs must carry Microsoft's signature and be at least as new as the toolset OpenCC was built with, read from `opencc.exe`; an older runtime makes OpenCC crash with an access violation. Python and OpenCC downloads are checked against pinned SHA-256 hashes and cached in `dist\cache\`.

The CI `windows` job runs the build, `dart test`, `bin\smoke.exe --offline` and `scripts\test-windows-update.ps1` (the built window exe as the updater, with the real `--apply-update` arguments, swapping and rolling back fabricated folders whose program is a stub; `-App` runs it against any build, e.g. in a Windows VM), and keeps the zip as an artifact for 14 days; a version tag also publishes it as a release (see [Releases](#releases)). `-Version` stamps that version into the app window's exe and the zip name; other builds say 0.0.0. The zip's entries use `/` as separators, and the script stops on a non-ASCII file name so every unzip tool shows the same names. Users start `lightnovel-epub-hub.exe`; `README.txt` covers SmartScreen, closing to the tray, the data folder, updating and removal. The window writes the server's output to `data\logs\server.log`, keeps its preferences in `data\window.json` and WebView2's profile in `data\webview\`. Starting at login is the per-user Run entry `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\lightnovel-epub-hub`, which starts the program with `--background` (tray only; the page loads when the window first opens). A library folder chosen in settings is stored in `data\library.json` (`{"dir": "D:\\輕小說"}`, plus `"moving"` while a move runs); without it the library is `data\library\`. When that folder is missing at start (an unplugged drive), the UI shows a banner and queued downloads wait, checking again every 30 s. `bin\server.exe` still runs alone in a console (it then opens the default browser), which helps when the window fails.

The build writes `VERSION` (0.0.0 without `-Version`). The window offers one-click updates from the latest release: daily check (settings can turn it off), download and SHA-256 check by the server, install and restart by the window, rollback when the new version does not start ([architecture](architecture.md#behavior-worth-knowing) has the mechanism). A 0.0.0 build checks only when asked, and a folder the user cannot write (Program Files) gets the release page instead. `APP_UPDATE_URL` points the check at another feed in the GitHub API's release format, for testing. v0.1.0 has no updater; users replace it by hand once. Fixes to the updater (`Updater.cs`) and to the log kept on rollback reach users one release late, since the version being replaced runs them. After a rollback, `data\logs\update.log` and `server.prev.log` hold the failed version's story. `README.txt` tells users how to recover from an update cut short (unzip the release over the folder, keeping `data\`) and how to restore `data\update\app.db.bak`.

Inside the folder the configuration below defaults to the folder's own `data\`, `web\`, `engines\`, `bin\job.exe` and `opencc\`; `HOST` is always `127.0.0.1`, a request whose `Host` header names anything else gets 403, and the upstream check is off. Environment variables still override the paths.

## Releases

Versions are `vMAJOR.MINOR.PATCH`, 0.x while the project is in development. Tag a commit on `main` whose CI passed with an annotated tag; its message becomes the release notes. Then push the tag:

```bash
git tag -a v0.1.0 -F notes.md
git push origin v0.1.0
```

CI runs every check on the tag, builds the Windows zip with that version, and the `release` job publishes a GitHub release with the zip. Installed Windows copies find it through `releases/latest` and verify the zip against the `digest` GitHub lists for the asset, so never replace a published asset by hand; publish a new version instead. The release notes are shown in the update dialog. A lightweight tag (no message) fails the job. That tag message is the project's changelog: there is no `CHANGELOG` file, so write it for readers of the release page. The zip is named after the version (`lightnovel-epub-hub-0.1.0-windows-x64.zip`); `https://github.com/ACaccel/lightnovel-epub-hub/releases/latest` always opens the newest release. To redo a failed release, delete the release and the tag on GitHub, fix the cause, and tag again. The Docker deploy is unaffected: it builds from the checkout.

## Pinned inputs

Builds use only inputs that are pinned, so a rebuild gives the same result:

| Input | Where | Refresh |
|---|---|---|
| GitHub Actions | `uses:` lines in `ci.yml`: a full commit SHA, the version in the trailing comment | `gh api repos/<owner>/<repo>/commits/<tag> --jq .sha`, then replace both |
| Dart base image | `Dockerfile` and `docker/dev.Dockerfile`: the same `dart:stable@sha256:...`; `update.sh` refuses to run when they differ | pull `dart:stable`, copy the new digest into both |
| Dart for Windows CI | `sdk:` of `setup-dart` in the `windows` job (3.14.2, the version of the image above); `pubspec.yaml` only sets the floor (`^3.11.0`) | move it with the Dart image |
| Dart packages | `pubspec.lock`; CI, the image and the Windows build run `dart pub get --enforce-lockfile` and fail instead of re-resolving | `dart pub get` in the toolchain image, then regenerate the [notices](#third-party-notices) |
| Python packages | `engines/wenku8/requirements.txt`: versions with SHA-256 hashes of the Linux (x86_64, aarch64) and Windows wheels; pip runs with `--require-hashes` and wheels only | keep the versions; to change one, hash its wheels for every platform (`pip download --no-deps --only-binary=:all:` per platform, then `sha256sum`) |
| Debian base image, Python and OpenCC for Windows | digest in `Dockerfile`; version and SHA-256 in `build-windows.ps1` | change the digest or the version and hash together |

Dependabot is not used because it opens pull requests on its own; refresh the pins by hand when a security notice or a needed feature calls for it. CI cancels a run when a newer push to the same ref starts; tag runs are never cancelled, since they publish the release.

## Third-party notices

`THIRD_PARTY_NOTICES` lists the third-party software that ships and its license texts. The image carries it as `/app/THIRD_PARTY_NOTICES` and the Windows zip in its root (`scripts/build-windows.ps1` copies it). The section between the `DART PACKAGES` markers comes from `pubspec.lock`: after changing the lock file, run `scripts/third-party-notices.sh` (it uses the toolchain image `lightnovel-epub-hub-dev`, see [AGENTS.md](../AGENTS.md)) and commit the result. The rest is written by hand: when the engine requirements, an engine upstream, the OpenCC or Python version in `build-windows.ps1`, the WebView2 package or the vendored opencc-js change, update the matching block with the license text of that release.

## Monitoring

LCM, the owner's own host manager, monitors the service as `lightnovel-epub-hub` by polling `/api/status`, which returns `indexes`, `sources`, `engines`, `upstream`, `health`, `settings`, `counts` and `bundle` (false for the service; the Windows build adds `library`). `health` holds, per source, `ok`, `since`, `reason` and `checkedAt` ([architecture.md](architecture.md) says how it is judged). The endpoint answers 200 even when a source fails: LCM judges the status code only, and restarting the service cannot fix a site. The UI shows a banner for a failing source and for a newer upstream tag. Job logs are in `data/jobs/<id>/`.

## Updating engines

```bash
scripts/update.sh bilinovel v0.2.53   # or: scripts/update.sh wenku8 <commit>
git push
```

The Python engine's ref must be the full 40-hex commit. `update.sh` pins the new ref, builds a candidate, runs the smoke test, and only then swaps the running service (steps 3 to 5 above) and commits the pin. A Dart engine bump also runs `dart analyze` and `dart test` in the toolchain image first. The swap restarts the service, so the script stops while `/api/jobs` lists a running download (queued and paused ones survive the restart); wait for it or pass `--force` (`scripts/update.sh --force <engine> <ref>`). `JOBS_URL` points the check at another address. If a step fails it restores the pin and leaves the service alone. If upstream changed its API, fix only that engine's adapter ([engines.md](engines.md)).

## Recovery

`scripts/rollback.sh` points `lightnovel-epub-hub:current` back at `:previous` and restarts without building. The image it replaces is kept as `:rolled-back`. The pin commit made by `update.sh` stays; `git revert` it if that upstream version should not be retried. Rollback does not touch `data/`.

## Uninstall

```bash
sudo tailscale serve --https=8445 off
lcm resource retire lightnovel-epub-hub --reason uninstall --confirm lightnovel-epub-hub  # deregisters it from the owner's host manager (LCM); skip it elsewhere
docker compose down --rmi all
docker image rm lightnovel-epub-hub-dev lightnovel-epub-hub:previous 2>/dev/null
rm -rf ~/lightnovel-epub-hub   # includes downloaded EPUBs
```
