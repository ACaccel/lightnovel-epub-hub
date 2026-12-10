# lightnovel-epub-hub

English | [繁體中文](README.zh-TW.md) | [简体中文](README.zh-CN.md)

Self-hosted web service that searches light novels on 嗶哩輕小說 (bilinovel) and 輕小說文庫 (wenku8) and downloads them as EPUB. Downloads run through unmodified open-source tools wrapped as **engines** ([docs/engines.md](docs/engines.md)): [bili_novel_packer](https://github.com/Montaro2017/bili_novel_packer) and [mojimoon/wenku8](https://github.com/mojimoon/wenku8) ([why these](docs/sources.md)).

## Features

- **Search both sites** from a local index (the sites' own search needs a captcha or login), optionally limited to one source. One result and one book page per work.
- **Compare sources**: the book page lines up each volume across sources, one column per site, and pre-selects a recommended source per volume (edition, illustrations, broken images; on a tie, 嗶哩, which places illustrations in the text where 輕庫 keeps them all in one chapter). Tabs show each site's own volume list.
- **Probe before download**: opening a book samples every volume (credit line, illustration count, one image check), first and latest volumes first, and infers the rest until confirmed.
- **繁體 or 简体 per browser** (default 繁體): the UI, new downloads and the library view follow it. Files live under `library/繁體/` or `library/简体/`, and a book can be converted into the other script without re-downloading.
- **Editions side by side**: the same volume from another source or edition (台版, 網譯, web 版) is kept as a separate file. The library filters by script, source and edition.
- **Quality labels**: edition and repost group from the credit line, illustration count, missing images. A file whose credits name no edition but credit a fan translator ("翻譯：…", "轉自 百度貼吧") is labelled 網譯, or web 版 when the site files the book as a web novel, and marked as inferred. Probes before download read credits the same way.
- **Book layout**: indented paragraphs, chapter headings, full-size cover, illustrations on their own pages, credits moved to the end, `calibre:series` where upstream omits it.
- **Follow works**: daily check of every source for new or changed volumes, optional auto-download. A volume already downloaded from any source of the work is not new, and a new volume is downloaded from one source only.
- **Source warnings**: a banner when a site stops working (a daily check of a known book, or several failed downloads, probes or catalog runs in a row), cleared once it works again.
- **Queue and library**: reorderable queue, one download per source at a time, pause and resume (one job or all), retry, multi-select delete or ZIP download, list or cover view. A cover opens the book page, which lists the work's downloaded files first.
- **Reader catalog (OPDS)**: reader apps such as Readest or KOReader add `/opds/tw` (or `/opds/cn` for 简体) once, then browse the library by work, recent downloads, source or search and download files directly. A reader that auto-downloads a subscribed catalog (Readest) takes only the recent downloads, so new volumes reach the phone without fetching the whole library again. The address is in settings.
- **Export and import**: settings export the database, optionally with the library files, as one ZIP for another machine. An import shows what it holds first, replaces the data after saving the current one, adds library files that are missing, and can be undone.
- **Windows version**: a portable app for one PC without Docker; unzip it and start `lightnovel-epub-hub.exe`. It opens its own window, can keep downloading from the tray, and can start at login in the tray. It updates itself from the latest release with one click (from v0.2.0 on). Library files open in the PC's reader or show in Explorer instead of downloading, the library folder can be moved anywhere (another drive, a synced folder) from settings, and the reader catalog is left out because it serves this PC only.
- **Resources**: the header's 資源 link (in settings on phones) lists a reader (Readest, for phones and computers, with read-aloud), an Android text-to-speech engine (Edge TTS Engine), and the open-source tools this service runs on.

## Run

Docker Compose with `tailscale serve`: the commands, the address and the update steps are in [operations](docs/operations.md#deploy). There is no login: the service binds to loopback and the tailnet controls access.

On Windows, download `lightnovel-epub-hub-<version>-windows-x64.zip` from the [latest release](https://github.com/ACaccel/lightnovel-epub-hub/releases/latest) (or build it with `scripts/build-windows.ps1`, see [operations](docs/operations.md#windows-build)), unzip it and start `lightnovel-epub-hub.exe`. It serves `http://127.0.0.1:8445` to this PC only and keeps its data in the folder; the library can move to another folder from settings.

## Documentation

- [docs/architecture.md](docs/architecture.md): components, data flow, key decisions.
- [docs/operations.md](docs/operations.md): deploy, configuration, monitoring, engine updates, recovery, uninstall.
- [docs/engines.md](docs/engines.md): engine protocol and manifest.
- [docs/sources.md](docs/sources.md): why these sources and tools.

## Development

No Dart on the host; [AGENTS.md](AGENTS.md) lists the toolchain image and checks. To try the UI without a backend, serve `web/` and open `index.html?mock`.

## License

MIT ([LICENSE](LICENSE)). The image and the Windows zip also contain third-party software, among it the engines' upstream tools (bili_novel_packer is compiled into the binaries); their licenses are in [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).

## Disclaimer

This is an unofficial tool. It is not affiliated with or endorsed by bilinovel, wenku8 or any other site it reads. The works it downloads belong to their authors, publishers and translators. Use it only for personal reading and backup, do not redistribute downloaded files, and follow the law where you live and the terms of the sites you use; how you use it is your responsibility. The software is provided as is, without warranty ([LICENSE](LICENSE)).
