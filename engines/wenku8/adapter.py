"""Engine adapter for mojimoon/wenku8; implements docs/engines.md.

Upstream is imported unmodified from ./upstream. The adapter only maps its
functions and results to the engine protocol, observing progress by wrapping
module-level functions that build_novel looks up at call time.
"""

import sys

# The image runs with a read-only root filesystem.
sys.dont_write_bytecode = True

import hashlib
import inspect
import json
import os
import re
import time
import traceback

ENGINE_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(ENGINE_DIR, "upstream"))

import gen_epub
from utils import Fetcher, FetchError, LoginExpired

EVENT_PREFIX = "@@ENGINE "
SCRAPER = "curl_cffi"
# Slightly slower than upstream's default when walking long id ranges or
# sampling volumes; the site answers bursts with HTTP 429.
PROBE_DELAY = (1.0, 1.8)
ILLUSTRATION_CHAPTER = "插图"
CREDIT_LINE = re.compile(r"[转轉]自")
# Credits sit at the top of the first text chapter.
CREDIT_SCAN_BLOCKS = 40
# The image host is not the site; a short gap keeps checks polite.
IMAGE_CHECK_GAP = 1.0
MISSING_MARKER = "出现错误"
CHARSET_COOKIE = "jieqiUserCharset=utf-8"


class EngineError(Exception):
    """A failure whose message is shown to the user as is."""


# ─── Helpers ────────────────────────────────────────────


# Protocol output always goes to the real stdout, even while upstream's
# prints are redirected (see main).
def emit_event(event: dict) -> None:
    print(
        EVENT_PREFIX + json.dumps(event, ensure_ascii=False),
        file=sys.__stdout__,
        flush=True,
    )


def print_json(obj: dict) -> None:
    print(json.dumps(obj, ensure_ascii=False), file=sys.__stdout__, flush=True)


def ensure_charset_cookie() -> None:
    # Book pages are GBK unless this cookie asks for UTF-8, which is what
    # upstream decodes them as. Fetcher reads WENKU8_COOKIE when constructed.
    cookie = os.environ.get("WENKU8_COOKIE", "").strip()
    if "jieqiUserCharset=" not in cookie:
        os.environ["WENKU8_COOKIE"] = (
            f"{cookie}; {CHARSET_COOKIE}" if cookie else CHARSET_COOKIE
        )


def new_fetcher(delay: tuple | None = None) -> Fetcher:
    ensure_charset_cookie()
    if delay is None:
        return Fetcher(SCRAPER, fallback=False)
    return Fetcher(SCRAPER, fallback=False, delay=delay)


def parse_id(value: object) -> int:
    text = str(value).strip()
    if not text.isdigit() or int(text) <= 0:
        raise EngineError(f"無效的書籍編號：{value}")
    return int(text)


def is_missing(html: str) -> bool:
    return 'id="content"' not in html and MISSING_MARKER in html


def is_rate_limited(error: Exception) -> bool:
    # Fetcher gives up after repeated 429s and only keeps the reason in the text.
    return "HTTP 429" in str(error)


def volume_key(chapters: list[tuple[str, str]]) -> str:
    lines = [f"{title}\0{url}" for title, url in chapters]
    return hashlib.sha1("\n".join(lines).encode("utf-8")).hexdigest()


def detail_fields(aid: int, detail: dict) -> dict:
    return {
        "id": str(aid),
        "title": detail.get("title", ""),
        "author": detail.get("author", ""),
        "status": detail.get("status", ""),
        "tags": detail.get("tags", "").split(),
        "publisher": detail.get("publisher", ""),
        "description": detail.get("description", ""),
        "coverUrl": gen_epub.cover_url(aid),
        "blocked": bool(detail.get("blocked")),
    }


def info_json(aid: int, detail: dict, toc: list) -> dict:
    result = detail_fields(aid, detail)
    result["volumes"] = [
        {
            "name": name,
            "chapterCount": len(chapters),
            "key": volume_key(chapters),
            "hasIllustrations": any(
                title == ILLUSTRATION_CHAPTER for title, _ in chapters
            ),
        }
        for name, chapters in toc
    ]
    return result


def probe_json(aid: int, detail: dict) -> dict:
    result = detail_fields(aid, detail)
    result["updated"] = detail.get("update", "")
    result["words"] = detail.get("length", "")
    return result


def fetch_detail(fetcher: Fetcher, aid: int) -> dict | None:
    """Detail fields, or None when the site has no such book."""
    html = fetcher.get(gen_epub.book_url(aid))
    if is_missing(html):
        return None
    return gen_epub.parse_detail(html)


def fetch_toc(fetcher: Fetcher, aid: int) -> list:
    url = gen_epub.toc_url(aid)
    return gen_epub.parse_toc(
        fetcher.get(url, lambda h: "vcss" in h, encoding="gbk"), url
    )


# ─── Commands ───────────────────────────────────────────


def cmd_info(book_id: str) -> None:
    aid = parse_id(book_id)
    fetcher = new_fetcher()
    try:
        detail = fetch_detail(fetcher, aid)
        if detail is None:
            raise EngineError("找不到這本書")
        try:
            toc = fetch_toc(fetcher, aid)
        except FetchError:
            # A withdrawn book still has useful metadata without a catalog.
            if not detail.get("blocked"):
                raise
            toc = []
        print_json(info_json(aid, detail, toc))
    finally:
        fetcher.close()


def cmd_probe(from_id: str, to_id: str) -> None:
    lo, hi = parse_id(from_id), parse_id(to_id)
    if lo > hi:
        raise EngineError(f"範圍無效：{lo} > {hi}")
    fetcher = new_fetcher(PROBE_DELAY)
    try:
        for aid in range(lo, hi + 1):
            try:
                detail = fetch_detail(fetcher, aid)
                entry = (
                    {"id": str(aid), "missing": True}
                    if detail is None
                    else probe_json(aid, detail)
                )
            except LoginExpired:
                raise
            except Exception as e:  # one bad page must not end the scan
                if is_rate_limited(e):
                    raise
                entry = {"id": str(aid), "error": str(e)}
            print_json(entry)
    finally:
        fetcher.close()


def chapter_blocks(fetcher: Fetcher, url: str) -> list[tuple[str, str]]:
    # Not gen_epub.fetch_chapter: that one caches pages on disk.
    html = fetcher.get(url, lambda h: 'id="content"' in h, encoding="gbk")
    return gen_epub.parse_chapter(html)


def text_sample(blocks: list[tuple[str, str]]) -> dict:
    texts = [v for kind, v in blocks if kind == "p"]
    return {
        "creditLines": [
            t for t in texts[:CREDIT_SCAN_BLOCKS] if CREDIT_LINE.search(t)
        ],
        "sampleChars": sum(len("".join(t.split())) for t in texts),
        "blocked": any(gen_epub.COPYRIGHT_NOTICE in t for t in texts),
    }


def inline_pictures(result: dict, blocks: list[tuple[str, str]]) -> list[str]:
    """Records pictures inside the sampled text chapter of a volume without
    an illustration chapter. Only that chapter is read, so the count is a
    lower bound."""
    images = [v for kind, v in blocks if kind == "img"]
    if images:
        result["illustrations"] = len(images)
        result["illustrationsPartial"] = True
    return images


def image_alive(url: str) -> bool:
    try:
        r = gen_epub._img_session.head(url, timeout=20, allow_redirects=True)
    except Exception:  # noqa: BLE001 - any failure means the image is gone
        return False
    if r.status_code == 429:
        raise EngineError("圖片伺服器限制請求頻率（HTTP 429），請稍後再試")
    length = r.headers.get("content-length")
    # A tiny body is a placeholder, not a picture.
    too_small = length is not None and length.isdigit() and int(length) <= 100
    return r.status_code == 200 and not too_small


def inspect_volume(
    fetcher: Fetcher, name: str, chapters: list, check_images: int, last_image: list
) -> dict:
    illustration = next(
        (url for title, url in chapters if title == ILLUSTRATION_CHAPTER), None
    )
    text = next(
        (url for title, url in chapters if title != ILLUSTRATION_CHAPTER), None
    )
    # The illustration chapter is a single page on this site.
    result = {
        "volume": name,
        "creditLines": [],
        "illustrations": None,
        "illustrationsPartial": False,
        "imagesChecked": 0,
        "imagesDead": 0,
        "sampleChars": None,
        "blocked": False,
    }
    images: list[str] = []
    if illustration is not None:
        images = [v for kind, v in chapter_blocks(fetcher, illustration) if kind == "img"]
        result["illustrations"] = len(images)
    if text is not None:
        blocks = chapter_blocks(fetcher, text)
        result.update(text_sample(blocks))
        if illustration is None:
            images = inline_pictures(result, blocks)
    for url in images[:check_images]:
        wait = IMAGE_CHECK_GAP - (time.time() - last_image[0])
        if wait > 0:
            time.sleep(wait)
        alive = image_alive(url)
        last_image[0] = time.time()
        result["imagesChecked"] += 1
        if not alive:
            result["imagesDead"] += 1
    return result


def read_inspect_spec(path: str) -> tuple[int, list[str], int]:
    try:
        with open(path, encoding="utf-8") as f:
            spec = json.load(f)
    except (OSError, ValueError) as e:
        raise EngineError(f"無法讀取探查設定：{e}") from e
    names = spec.get("volumes")
    if (
        not isinstance(names, list)
        or not names
        or not all(isinstance(n, str) for n in names)
    ):
        raise EngineError("探查設定缺少卷名")
    check = spec.get("checkImages", 1)
    if not isinstance(check, int) or check < 0:
        raise EngineError("探查設定的 checkImages 無效")
    return parse_id(spec.get("bookId")), names, check


def cmd_inspect(spec_path: str) -> None:
    aid, names, check_images = read_inspect_spec(spec_path)
    fetcher = new_fetcher(PROBE_DELAY)
    try:
        chapters_of: dict[str, list] = {}
        for name, chapters in fetch_toc(fetcher, aid):
            chapters_of.setdefault(name, chapters)
        last_image = [0.0]
        for name in names:
            if name not in chapters_of:
                entry = {"volume": name, "error": "找不到這一卷"}
            else:
                try:
                    entry = inspect_volume(
                        fetcher, name, chapters_of[name], check_images, last_image
                    )
                except (LoginExpired, EngineError):
                    raise
                except Exception as e:  # one bad volume must not end the call
                    if is_rate_limited(e):
                        raise
                    entry = {"volume": name, "error": str(e)}
            print_json(entry)
    finally:
        fetcher.close()


def read_spec(path: str) -> tuple[int, list[str], bool, str]:
    try:
        with open(path, encoding="utf-8") as f:
            spec = json.load(f)
    except (OSError, ValueError) as e:
        raise EngineError(f"無法讀取下載設定：{e}") from e
    names = spec.get("volumes")
    out_dir = spec.get("outDir")
    if (
        not isinstance(names, list)
        or not names
        or not all(isinstance(n, str) for n in names)
    ):
        raise EngineError("下載設定缺少卷名")
    if not isinstance(out_dir, str) or not os.path.isabs(out_dir):
        raise EngineError("下載設定的 outDir 必須是絕對路徑")
    return parse_id(spec.get("bookId")), names, bool(spec.get("merge")), out_dir


def resolve_volumes(toc: list, names: list[str]) -> dict[int, str]:
    """Maps requested names to 1-based catalog indices, in catalog order."""
    index_of: dict[str, int] = {}
    for i, (name, _) in enumerate(toc, 1):
        index_of.setdefault(name, i)
    unknown = [n for n in names if n not in index_of]
    if unknown:
        raise EngineError("找不到這些卷：" + "、".join(unknown))
    return {i: toc[i - 1][0] for i in sorted({index_of[n] for n in names})}


def cmd_download(spec_path: str) -> None:
    aid, names, merge, out_dir = read_spec(spec_path)
    os.makedirs(out_dir, exist_ok=True)
    # Upstream writes its cache and EPUBs relative to the cwd.
    os.chdir(out_dir)

    fetcher = new_fetcher()
    try:
        toc = fetch_toc(fetcher, aid)
        selected = resolve_volumes(toc, names)
        volume_of_url = {
            url: toc[i - 1][0] for i in selected for _, url in toc[i - 1][1]
        }
        emit_event(
            {"type": "total", "chapters": sum(len(toc[i - 1][1]) for i in selected)}
        )

        state = {"done": 0, "label": None, "missing_images": 0}
        outputs: list[tuple[str, list[str]]] = []
        cover = gen_epub.cover_url(aid)
        orig_parse_toc = gen_epub.parse_toc
        orig_fetch_chapter = gen_epub.fetch_chapter
        orig_fetch_image = gen_epub.fetch_image
        orig_create_epub = gen_epub.create_epub

        def parse_toc(html, base):
            # build_novel fetches the catalog again; indices must still match.
            fresh = orig_parse_toc(html, base)
            if any(
                i > len(fresh) or fresh[i - 1][0] != name
                for i, name in selected.items()
            ):
                raise EngineError("目錄在下載期間有變動，請重試")
            return fresh

        def fetch_chapter(fetcher_, aid_, url):
            label = volume_of_url.get(url)
            if label is not None and label != state["label"]:
                state["label"] = label
                emit_event({"type": "label", "label": label})
            content = orig_fetch_chapter(fetcher_, aid_, url)
            state["done"] += 1
            emit_event({"type": "progress", "done": state["done"]})
            return content

        def fetch_image(aid_, url):
            data = orig_fetch_image(aid_, url)
            # The site cover is only a fallback, not an illustration.
            if data is None and url != cover:
                state["missing_images"] += 1
            return data

        create_signature = inspect.signature(orig_create_epub)

        def create_epub(*args, **kwargs):
            bound = create_signature.bind(*args, **kwargs)
            bound.apply_defaults()
            result = orig_create_epub(*args, **kwargs)
            outputs.append(
                (
                    os.path.abspath(bound.arguments["output_path"]),
                    [v.title for v in bound.arguments["volumes"]],
                )
            )
            return result

        gen_epub.parse_toc = parse_toc
        gen_epub.fetch_chapter = fetch_chapter
        gen_epub.fetch_image = fetch_image
        gen_epub.create_epub = create_epub
        try:
            gen_epub.build_novel(
                fetcher,
                aid,
                split=not merge,
                compress=False,
                max_side=0,
                with_images=True,
                only_volumes=set(selected),
            )
        finally:
            gen_epub.parse_toc = orig_parse_toc
            gen_epub.fetch_chapter = orig_fetch_chapter
            gen_epub.fetch_image = orig_fetch_image
            gen_epub.create_epub = orig_create_epub
    finally:
        fetcher.close()

    if state["missing_images"]:
        emit_event(
            {
                "type": "warning",
                "message": f"{state['missing_images']} 張插圖下載失敗",
                "missingImages": state["missing_images"],
            }
        )
    for path, volumes in outputs:
        emit_event({"type": "output", "path": path, "volumes": volumes})
    produced = {name for _, volumes in outputs for name in volumes}
    empty = [name for name in selected.values() if name not in produced]
    if empty:
        raise EngineError("這些卷沒有可用的內容：" + "、".join(empty))


# ─── Selftest ───────────────────────────────────────────


def read_fixture(name: str) -> str:
    with open(os.path.join(ENGINE_DIR, "fixtures", name), encoding="utf-8") as f:
        return f.read()


def cmd_selftest() -> None:
    params = inspect.signature(gen_epub.build_novel).parameters
    for name in ("split", "compress", "max_side", "with_images", "only_volumes"):
        assert name in params, f"build_novel lost parameter {name}"
    for name in (
        "parse_toc",
        "fetch_chapter",
        "fetch_image",
        "create_epub",
        "CopyrightBlocked",
    ):
        assert hasattr(gen_epub, name), f"gen_epub lost {name}"
    create_params = inspect.signature(gen_epub.create_epub).parameters
    assert "volumes" in create_params and "output_path" in create_params, (
        "create_epub changed"
    )

    book = read_fixture("book_1.html")
    assert not is_missing(book)
    assert is_missing(read_fixture("missing.html"))

    detail = gen_epub.parse_detail(book)
    toc = gen_epub.parse_toc(read_fixture("toc_1.html"), gen_epub.toc_url(1))
    info = info_json(1, detail, toc)
    expected = json.loads(read_fixture("expected_info_1.json"))
    assert info == expected, (
        f"info mismatch:\n{json.dumps(info, ensure_ascii=False, indent=1)}"
    )

    probe = probe_json(1, detail)
    assert probe["updated"] and probe["words"].isdigit(), probe
    assert "volumes" not in probe

    blocked = gen_epub.parse_detail(read_fixture("book_2.html"))
    assert detail_fields(2, blocked)["blocked"] is True

    pictures = gen_epub.parse_chapter(read_fixture("chapter_illustrations.html"))
    assert sum(kind == "img" for kind, _ in pictures) == 14, pictures
    sample = text_sample(gen_epub.parse_chapter(read_fixture("chapter_text.html")))
    assert sample["creditLines"] == ["台版 转自 天使动漫论坛"], sample
    assert sample["sampleChars"] > 300 and not sample["blocked"], sample
    inline = {"illustrations": None, "illustrationsPartial": False}
    assert inline_pictures(inline, [("p", "x"), ("img", "a"), ("img", "b")]) == ["a", "b"]
    assert inline == {"illustrations": 2, "illustrationsPartial": True}, inline
    none = {"illustrations": None, "illustrationsPartial": False}
    assert inline_pictures(none, [("p", "x")]) == [] and none["illustrations"] is None
    withdrawn = text_sample([("p", gen_epub.COPYRIGHT_NOTICE)])
    assert withdrawn["blocked"] and withdrawn["sampleChars"] < 300, withdrawn

    assert resolve_volumes(toc, [toc[1][0], toc[0][0]]) == {1: toc[0][0], 2: toc[1][0]}
    try:
        resolve_volumes(toc, ["nonexistent"])
        raise AssertionError("unknown volume accepted")
    except EngineError:
        pass
    print("selftest ok")


# ─── Entry point ────────────────────────────────────────

COMMANDS = {
    "info": (cmd_info, 1),
    "probe": (cmd_probe, 2),
    "download": (cmd_download, 1),
    "inspect": (cmd_inspect, 1),
    "selftest": (cmd_selftest, 0),
}


def main(argv: list[str]) -> int:
    sys.stdout.reconfigure(encoding="utf-8", line_buffering=True)
    sys.stderr.reconfigure(encoding="utf-8")
    if not argv or argv[0] not in COMMANDS or len(argv) - 1 != COMMANDS[argv[0]][1]:
        usage = (
            "usage: adapter.py info <id> | probe <from> <to> | "
            "inspect <spec.json> | download <spec.json> | selftest"
        )
        print(usage, file=sys.stderr)
        print_json({"error": "參數錯誤"})
        return 2
    command, _ = COMMANDS[argv[0]]
    if argv[0] != "download":
        # info, probe and inspect stdout must be pure JSON; upstream's warnings
        # (e.g. 429 backoff) become log lines on stderr instead.
        sys.stdout = sys.stderr
    try:
        command(*argv[1:])
        return 0
    except EngineError as e:
        message = str(e)
    except gen_epub.CopyrightBlocked:
        message = "這本書已因版權問題被輕小說文庫下架，無法取得正文"
    except LoginExpired:
        message = "輕小說文庫要求登入，請設定 WENKU8_COOKIE"
    except FetchError as e:
        message = f"抓取失敗：{e}"
    except AssertionError as e:
        traceback.print_exc()
        message = f"自我檢查失敗：{e}"
    except Exception as e:  # noqa: BLE001 - report anything else per the protocol
        traceback.print_exc()
        message = f"內部錯誤：{e}"
    if argv[0] == "download":
        emit_event({"type": "error", "message": message})
    print_json({"error": message})
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
