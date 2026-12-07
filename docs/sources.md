# Sources and engine choices

English | [繁體中文](zh-TW/sources.md) | [简体中文](zh-CN/sources.md)

Evaluation done 2026-12-07 on this host (Taiwan residential IP). It records why each engine was chosen and what to check before adding a source. Re-test before relying on any of it: these sites change anti-scraping often.

## Where the text comes from

Neither site is an original source. Both repost from the same communities: 輕之國度 (lightnovel.us), 天使動漫 (tsdm), 深夜讀書會, 輕書架, 百度貼吧 and translation groups. The repost credit line tells the edition (台版, 網譯 or 網譯 web 版), and `lib/epub/quality.dart` reads it.

The edition decides most of the quality, and both sites usually carry the same one. A web-serial fan translation has no illustrations on either site.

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
| ESJ Zone (esjzone.cc) | Mostly fan translations, many of the web serial. Some chapters are password-protected, and some pages need a login. go-novel-dl has the most complete support (login, automatic chapter-password unlock); novel-downloader also supports it. Either could be wrapped as an engine. Expect the web-serial edition, without illustrations. |
| 輕之國度 (lightnovel.us) | Original posting place for many 台版 scans. Cloudflare-protected, and some posts need a login and points. No maintained tool found. |
| 天使動漫 (tsdm) | Needs a login and points. No tool found. |
| 真白萌 (masiro.me) | Registration closed; mostly fan translations. |
| 輕書架 (lightnovel.app) | Official open-source clients exist (LightNovelShelf, AGPL); login by refresh token. |
| Official stores (BOOK☆WALKER TW, Kobo, Readmoo) | Best quality and legal, but DRM-protected; not integrable. |
