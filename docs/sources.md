# Sources and engine choices

English | [繁體中文](zh-TW/sources.md) | [简体中文](zh-CN/sources.md)

Evaluation done 2026-12-07 on this host (Taiwan residential IP). It records why each engine was chosen and what to check before adding a source. Re-test before relying on any of it: these sites change anti-scraping often.

## Where the text comes from

Neither site is an original source. Both repost from the same communities: 輕之國度 (lightnovel.us), 天使動漫 (tsdm), 深夜讀書會, 輕書架, 百度貼吧 and translation groups. The repost credit line tells the edition (台版, 網譯 or 網譯 web 版), and `lib/epub/quality.dart` reads it.

The edition decides most of the quality, and both sites usually carry the same one. A web-serial fan translation has no illustrations on either site.

## Pre-download probe

`lib/probe/` samples each volume through the engines' `inspect` command ([engines.md](engines.md)) when a book page opens, and for not yet downloaded volumes of followed books. Results are cached per volume key for 30 days (failures for an hour); downloaded volumes use their file analysis instead, while the download matches the current volume key. `recommendSource` in `lib/sources/preference.dart` then picks a source per volume: withdrawn copies out (the whole book, or a volume whose sample shows the notice), then edition (台版 > 網譯 > web版 > unknown; one copied from other volumes or inferred from a translator credit ranks below a confirmed one), then illustrations, then dead images, then a failed probe below a working one, then the source preference. Withdrawn copies cannot be selected for download, and the server refuses jobs for a withdrawn book.

| | bilinovel | wenku8 |
|---|---|---|
| Requests per volume | 1 page + 1 image HEAD | 2 pages + 1 image HEAD |
| Pacing | 4 s per page, 6 s per image (upstream's limits) | 1.0–1.8 s per page; backs off on 429 |
| Measured, first volume incl. catalog | 6.3 s | 4.9 s |
| Credit location | illustration chapter, first page | first text chapter |
| Illustration count | first page only; long chapters are flagged partial (Ep.10 of 86: 7 of 29) | complete |

## Chosen engines

| Source | Engine | Why |
|---|---|---|
| bilinovel | montaro2017/bili_novel_packer (Dart, MIT) | Only tool that produced complete, correctly ordered text in a test on the same 4 chapters. It reads the paragraph shuffle from `chapterlog.js`, recovers `javascript:cid()` chapters and follows multi-page chapters. Releases monthly; median first response to issues under a day. |
| wenku8 | mojimoon/wenku8 (Python, MIT) | Only tool that passes Cloudflare here (curl_cffi Chrome fingerprint), backs off on 429, outputs one EPUB per volume and keeps original images. Its author runs it daily in production. |

Same volume on both sites (文學少女 1):

| | wenku8 | bilinovel |
|---|---|---|
| Time | 40 s | 175 s |
| Illustrations | 14 + cover | 13 + cover |
| Illustration long edge | 1600 px | 1400 px |
| Text | same | same |

## Rejected candidates

| Tool | Result |
|---|---|
| saudadez21/novel-downloader | Its linovelib rewrite (2026-11-29, not released) got about 480 characters per chapter, a truncated page. It also drops `cid()` chapters. Its wenku8 support works with curl_cffi. Almost no maintenance from 2025-12 to 2026-10. |
| guohuiyuan/go-novel-dl (AGPL) | linovelib text was shuffled after paragraph 20. Its wenku8 support needs a login. Output is a whole book only, with images forced to JPEG. Has a REST API. |
| bestnite/bilinovel-downloader | Needs Playwright, always exits 0, has a data race, fails on `cid()` links. |
| kotorimiku/epub_download | CLI path panics; mostly a GUI app. |
| ShqWW/bilinovel-download | Windows Edge only, writes invalid EPUBs, no license. |
| lightnovel-center/linovelib2epub | Stale since 2025-06; uses OCR for fonts. |
| Messiahhh/wenku8-downloader | Well engineered, but plain `fetch`, which Cloudflare blocks here. Whole-book output only. |
| JeffersonQin/lightnovel_epub | Unmaintained since 2022; interactive prompts. |
| lncrawl/lightnovel-crawler | No Chinese light-novel sites. |

## wenku8 facts

- Behind a Cloudflare challenge. Plain HTTP clients (curl, Dart dio, requests, aiohttp, httpx) get 403. Headless Playwright gets challenged. curl_cffi with a Chrome profile passes.
- Book pages, catalogs and chapters need no login. The book list (`articlelist.php`), search and forum do.
- Some books are withdrawn for copyright reasons. The book page then carries a notice, and their chapters hold only that notice.
- The official app API (`app.wenku8.com`) reportedly stopped working in 2026-10.

## Not added (for future work)

| Source | Notes |
|---|---|
| ESJ Zone (esjzone.cc) | Evaluated 2026-12-10 and not added. Without a login every listing and tag search shows only the 原創 (Chinese original) category, so the fan translations of Japanese novels that overlap with the other sources appear to need an account (unverified). The site is slow and unreliable (0.6 to 40 s per page, intermittent 520/522), with no Cloudflare and no rate limit seen. Tools: novel-downloader (MIT) worked with a long timeout, keeps original images and nests volumes, but exits 0 on failure and needs a config file; go-novel-dl (AGPL) caps its ESJ timeout at 10 to 12 s in code (9 of 12 runs failed), leaves failed chapters empty, re-encodes images to JPEG and converts to Simplified by default. Neither unlocks password chapters on its own or downloads a single volume; volumes are author-written markup, so mapping them to chapter ranges is heuristic. |
| 輕之國度 (lightnovel.us) | Original posting place for many 台版 scans. Cloudflare-protected, and some posts need a login and points. No maintained tool found. |
| 天使動漫 (tsdm) | Needs a login and points. No tool found. |
| 真白萌 (masiro.me) | Registration closed; mostly fan translations. |
| 輕書架 (lightnovel.app) | Official open-source clients exist (LightNovelShelf, AGPL); login by refresh token. |
| Official stores (BOOK☆WALKER TW, Kobo, Readmoo) | Best quality and legal, but DRM-protected; not integrable. |
