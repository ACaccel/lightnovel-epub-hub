# 來源與引擎的選擇

[English](../sources.md) | 繁體中文 | [简体中文](../zh-CN/sources.md)

> 本文是 [sources.md](../sources.md) 的翻譯，內容以英文版為準。

評估於 2026-12-07 在本主機（台灣家用 IP）進行，記錄每個引擎的選擇理由，以及新增來源前要確認的事。這些網站經常更換反爬手段，引用任何結論前請重新測試。

## 內容從哪裡來

兩站都不是原始來源，轉載的是同一批社群：輕之國度（lightnovel.us）、天使動漫（tsdm）、深夜讀書會、輕書架、百度貼吧與各翻譯組。轉載署名會寫出版本（台版、網譯或網譯 web 版），`lib/epub/quality.dart` 會讀取它。

品質主要由版本決定，而兩站通常收錄同一個版本。網譯 web 版在兩站都沒有插圖。

## 採用的引擎

| 來源 | 引擎 | 理由 |
|---|---|---|
| 嗶哩 | montaro2017/bili_novel_packer（Dart，MIT） | 同樣 4 章的實測中，唯一產出完整且段落順序正確內文的工具。它從 `chapterlog.js` 解析段落打亂規則、救回 `javascript:cid()` 章節，並追蹤分頁章節。每月發版；issue 首次回應中位數不到一天。 |
| 輕庫 | mojimoon/wenku8（Python，MIT） | 在本主機唯一能通過 Cloudflare 的工具（curl_cffi 模擬 Chrome 連線特徵）。遇 429 會退避重試，能逐卷輸出 EPUB 並保留原圖。作者每天用它跑正式的自動化流程。 |

同一卷在兩站的比較（文學少女 第 1 卷）：

| | 輕庫 | 嗶哩 |
|---|---|---|
| 下載時間 | 40 秒 | 175 秒 |
| 插圖 | 14 張＋封面 | 13 張＋封面 |
| 插圖長邊 | 1600 px | 1400 px |
| 正文 | 相同 | 相同 |

## 未採用的候選

| 工具 | 結果 |
|---|---|
| saudadez21/novel-downloader | linovelib 部分的改寫（2026-11-29，尚未發版）每章只抓到約 480 字，是被截斷的頁面，還會漏掉 `cid()` 章節。它的輕庫支援搭配 curl_cffi 可以運作。2025-12 到 2026-10 幾乎沒有維護。 |
| guohuiyuan/go-novel-dl（AGPL） | linovelib 內文第 20 段之後順序錯亂。輕庫支援需要登入。只能整本輸出，圖片強制轉成 JPEG。有 REST API。 |
| bestnite/bilinovel-downloader | 需要 Playwright，結束碼永遠是 0，有資料競爭問題，遇到 `cid()` 連結會失敗。 |
| kotorimiku/epub_download | 命令列路徑會當掉；主要是 GUI 程式。 |
| ShqWW/bilinovel-download | 只支援 Windows Edge，產生無效的 EPUB，沒有授權條款。 |
| lightnovel-center/linovelib2epub | 2025-06 起停更；用 OCR 處理字型混淆。 |
| Messiahhh/wenku8-downloader | 工程品質好，但使用一般 `fetch`，在本主機會被 Cloudflare 擋。只能整本輸出。 |
| JeffersonQin/lightnovel_epub | 2022 年後未維護；需要互動輸入。 |
| lncrawl/lightnovel-crawler | 不支援任何中文輕小說網站。 |

## 輕庫的事實

- 網站在 Cloudflare 挑戰之後。一般 HTTP 用戶端（curl、Dart dio、requests、aiohttp、httpx）會得到 403，無頭 Playwright 會被要求驗證，curl_cffi 搭配 Chrome 設定可以通過。
- 書籍頁、目錄與章節不需要登入；書目列表（`articlelist.php`）、搜尋與論壇需要。
- 部分書因版權被撤下：書籍頁會有公告，章節只剩那一句公告。
- 官方 App API（`app.wenku8.com`）據報自 2026-10 起失效。

## 暫不加入（供日後參考）

| 來源 | 備註 |
|---|---|
| ESJ Zone（esjzone.cc） | 以網譯為主，其中許多是網路連載版。部分章節有密碼，部分頁面需要登入。go-novel-dl 支援最完整（登入、自動解章節密碼）；novel-downloader 也支援。兩者都可以包裝成引擎。預期拿到的是網路連載版，沒有插圖。 |
| 輕之國度（lightnovel.us） | 許多台版掃圖的原始張貼處。有 Cloudflare，部分文章需要登入與積分。找不到有在維護的工具。 |
| 天使動漫（tsdm） | 需要登入與積分。找不到工具。 |
| 真白萌（masiro.me） | 已關閉註冊；以網譯為主。 |
| 輕書架（lightnovel.app） | 有官方開源客戶端（LightNovelShelf，AGPL）；以 refresh token 登入。 |
| 官方書城（BOOK☆WALKER 台灣、Kobo、Readmoo） | 品質最好且合法，但有 DRM，無法整合。 |
