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
import tempfile
import time
import traceback

ENGINE_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(ENGINE_DIR, "upstream"))


def use_ascii_ca_bundle() -> None:
    """Point curl at a CA bundle path it can open on Windows.

    libcurl in curl_cffi opens its CA file through the ANSI file API, so the
    bundle inside a folder with Chinese in its name fails with curl error 77.
    The short (8.3) path is ASCII; where the volume has none, a copy goes to
    ProgramData. curl_cffi reads CURL_CA_BUNDLE when it is imported.
    """
    if os.name != "nt" or os.environ.get("CURL_CA_BUNDLE"):
        return
    import certifi

    bundle = certifi.where()
    if bundle.isascii():
        return
    import ctypes

    buffer = ctypes.create_unicode_buffer(1024)
    if ctypes.windll.kernel32.GetShortPathNameW(bundle, buffer, len(buffer)):
        if buffer.value.isascii():
            os.environ["CURL_CA_BUNDLE"] = buffer.value
            return
    import shutil

    folder = os.path.join(
        os.environ.get("ProgramData", "C:\\ProgramData"), "lightnovel-epub-hub"
    )
    os.makedirs(folder, exist_ok=True)
    copy = os.path.join(folder, "cacert.pem")
    shutil.copyfile(bundle, copy)
    os.environ["CURL_CA_BUNDLE"] = copy


use_ascii_ca_bundle()

import gen_epub
from utils import Fetcher, FetchError, LoginExpired

EVENT_PREFIX = "@@ENGINE "
SCRAPER = "curl_cffi"
# Slightly slower than upstream's default when walking long id ranges or
# sampling volumes; the site answers bursts with HTTP 429.
PROBE_DELAY = (1.0, 1.8)
ILLUSTRATION_CHAPTER = "插图"
CREDIT_LINE = re.compile(r"[转轉][自载載]|[台臺]版|[网網][译譯]|翻[译譯]")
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


class FixtureFetcher:
    """Serves fixture pages in place of the site; `fail` maps a url to the
    exception its request raises."""

    def __init__(self, toc: list, book: str = "book_1.html", fail: dict | None = None):
        self.toc = toc
        self.book = book
        self.fail = fail or {}

    def get(self, url, check=None, encoding=None):
        if url in self.fail:
            raise self.fail[url]
        if url == gen_epub.book_url(1):
            return read_fixture(self.book)
        if url == gen_epub.toc_url(1):
            return read_fixture("toc_1.html")
        for name, chapters in self.toc:
            for title, chapter_url in chapters:
                if chapter_url != url:
                    continue
                # Only the first chapter of the short stories carries pictures.
                pictures = title == ILLUSTRATION_CHAPTER or (
                    name == self.toc[2][0] and chapter_url == chapters[0][1]
                )
                return read_fixture(
                    "chapter_illustrations.html" if pictures else "chapter_text.html"
                )
        raise FetchError(f"no fixture for {url}")

    def close(self) -> None:
        pass


def run_command(argv: list[str], fetcher: FixtureFetcher) -> tuple[int, list[dict]]:
    """Runs main() with the fetcher swapped in and returns the exit code and
    the JSON lines it printed."""
    out: list[dict] = []
    saved = (print_json, new_fetcher, sys.stdout, sys.stderr)
    globals()["print_json"] = out.append
    globals()["new_fetcher"] = lambda delay=None: fetcher
    try:
        # main() sends upstream chatter and tracebacks to stderr.
        with open(os.devnull, "w", encoding="utf-8") as sink:
            sys.stderr = sink
            code = main(argv)
    finally:
        globals()["print_json"], globals()["new_fetcher"] = saved[0], saved[1]
        sys.stdout, sys.stderr = saved[2], saved[3]
    return code, out


def expect_error(argv: list[str], fetcher: FixtureFetcher, message: str) -> None:
    code, out = run_command(argv, fetcher)
    assert code != 0 and out == [{"error": message}], (argv, code, out)


def write_spec(spec: object) -> str:
    handle = tempfile.NamedTemporaryFile(
        "w", suffix=".json", delete=False, encoding="utf-8"
    )
    with handle:
        if isinstance(spec, str):
            handle.write(spec)
        else:
            json.dump(spec, handle, ensure_ascii=False)
    return handle.name


def selftest_commands(toc: list) -> None:
    """info, probe and inspect end to end on fixture pages: their JSON
    output and the error messages the server shows."""
    # Ids and error classification.
    assert parse_id(" 12 ") == 12
    for bad in ("0", "-3", "abc", "", "1.5"):
        try:
            parse_id(bad)
            raise AssertionError(f"id {bad!r} accepted")
        except EngineError:
            pass
    assert is_rate_limited(FetchError("giving up: HTTP 429"))
    assert not is_rate_limited(FetchError("HTTP 500"))
    chapters = [("a", "u1"), ("b", "u2")]
    assert volume_key(chapters) == volume_key(list(chapters))
    assert volume_key(chapters) != volume_key(chapters[::-1])
    assert volume_key(chapters) != volume_key([("a", "u1"), ("b", "u3")])

    site = FixtureFetcher(toc)

    # info
    code, out = run_command(["info", "1"], site)
    assert code == 0 and out == [json.loads(read_fixture("expected_info_1.json"))], out
    expect_error(["info", "abc"], site, "無效的書籍編號：abc")
    expect_error(["info", "1"], FixtureFetcher(toc, "missing.html"), "找不到這本書")
    expect_error(
        ["info", "1"],
        FixtureFetcher(toc, fail={gen_epub.book_url(1): FetchError("HTTP 500")}),
        "抓取失敗：HTTP 500",
    )
    expect_error(
        ["info", "1"],
        FixtureFetcher(toc, fail={gen_epub.book_url(1): LoginExpired("login")}),
        "輕小說文庫要求登入，請設定 WENKU8_COOKIE",
    )
    # A withdrawn book still answers without a catalog; a live one does not.
    withdrawn = FixtureFetcher(
        toc, "book_2.html", {gen_epub.toc_url(1): FetchError("HTTP 404")}
    )
    code, out = run_command(["info", "1"], withdrawn)
    assert code == 0 and out[0]["blocked"] is True and out[0]["volumes"] == [], out
    expect_error(
        ["info", "1"],
        FixtureFetcher(toc, fail={gen_epub.toc_url(1): FetchError("HTTP 404")}),
        "抓取失敗：HTTP 404",
    )

    # probe
    code, out = run_command(["probe", "1", "1"], site)
    assert code == 0 and [e["id"] for e in out] == ["1"], out
    assert out[0]["title"] == "文学少女" and out[0]["words"].isdigit(), out
    code, out = run_command(["probe", "1", "1"], FixtureFetcher(toc, "missing.html"))
    assert code == 0 and out == [{"id": "1", "missing": True}], out
    expect_error(["probe", "3", "1"], site, "範圍無效：3 > 1")
    expect_error(["probe", "0", "1"], site, "無效的書籍編號：0")
    # One broken page is reported on its own line; a rate limit ends the scan.
    broken = FixtureFetcher(toc, fail={gen_epub.book_url(1): ValueError("bad page")})
    code, out = run_command(["probe", "1", "1"], broken)
    assert code == 0 and out == [{"id": "1", "error": "bad page"}], out
    limited = FixtureFetcher(toc, fail={gen_epub.book_url(1): FetchError("HTTP 429")})
    expect_error(["probe", "1", "1"], limited, "抓取失敗：HTTP 429")

    # inspect
    illustrated, short = toc[0][0], toc[2][0]
    saved = (image_alive, IMAGE_CHECK_GAP)
    checked: list[str] = []

    def fake_alive(url: str) -> bool:
        checked.append(url)
        return len(checked) != 2

    globals()["image_alive"], globals()["IMAGE_CHECK_GAP"] = fake_alive, 0.0
    try:
        spec = write_spec(
            {"bookId": "1", "volumes": [illustrated, "不存在", short], "checkImages": 2}
        )
        code, out = run_command(["inspect", spec], site)
        assert code == 0 and [e["volume"] for e in out] == [illustrated, "不存在", short]
        first, unknown, inline = out
        assert first["illustrations"] == 14 and not first["illustrationsPartial"], first
        assert first["creditLines"] == ["台版 转自 天使动漫论坛"], first
        assert first["imagesChecked"] == 2 and first["imagesDead"] == 1, first
        assert unknown == {"volume": "不存在", "error": "找不到這一卷"}, unknown
        # No illustration chapter: pictures inside the text chapter count, as a
        # lower bound.
        assert inline["illustrations"] == 14 and inline["illustrationsPartial"], inline
        assert len(checked) == 4, checked

        spec = write_spec({"bookId": 1, "volumes": [illustrated], "checkImages": 0})
        code, out = run_command(["inspect", spec], site)
        assert code == 0 and out[0]["imagesChecked"] == 0 and len(checked) == 4, out

        # One failing volume is reported in its place; a rate limit ends the call.
        spec = write_spec({"bookId": 1, "volumes": [illustrated, short]})
        text_url = toc[0][1][1][1]
        failing = FixtureFetcher(toc, fail={text_url: ValueError("page broke")})
        code, out = run_command(["inspect", spec], failing)
        assert code == 0 and out[0] == {"volume": illustrated, "error": "page broke"}, out
        assert out[1]["volume"] == short and "error" not in out[1], out
        limited = FixtureFetcher(toc, fail={text_url: FetchError("HTTP 429")})
        code, out = run_command(["inspect", spec], limited)
        assert code == 1 and out == [{"error": "抓取失敗：HTTP 429"}], out
    finally:
        globals()["image_alive"], globals()["IMAGE_CHECK_GAP"] = saved

    for bad_spec in (
        "not json",
        {"bookId": 1},
        {"bookId": 1, "volumes": []},
        {"bookId": 1, "volumes": [1]},
        {"bookId": 1, "volumes": ["a"], "checkImages": -1},
        {"bookId": 1, "volumes": ["a"], "checkImages": "1"},
        {"volumes": ["a"]},
    ):
        code, out = run_command(["inspect", write_spec(bad_spec)], site)
        assert code == 1 and list(out[0]) == ["error"], (bad_spec, out)
    code, out = run_command(["inspect", "/nonexistent/spec.json"], site)
    assert code == 1 and out[0]["error"].startswith("無法讀取探查設定"), out

    # Download settings and the command line itself. The temp directory is
    # an absolute path on every system ("/tmp" is not one on Windows).
    absolute = tempfile.gettempdir()
    for bad_spec in (
        {"bookId": 1, "volumes": ["a"], "outDir": "relative"},
        {"bookId": 1, "volumes": [], "outDir": absolute},
    ):
        try:
            read_spec(write_spec(bad_spec))
            raise AssertionError(f"spec {bad_spec} accepted")
        except EngineError:
            pass
    good = {"bookId": "7", "volumes": ["a"], "merge": 1, "outDir": absolute}
    assert read_spec(write_spec(good)) == (7, ["a"], True, absolute)
    for argv in ([], ["info"], ["info", "1", "2"], ["nope"]):
        expect_error(argv, site, "參數錯誤")
    expect_error(["selftest", "x"], site, "參數錯誤")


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
    # Every line that may credit an edition goes to the server, which
    # decides; story text without those words stays out.
    credits = text_sample(
        [("p", "网译版"), ("p", "翻译：某人"), ("p", "台版 转载 某论坛"), ("p", "他走进了房间。")]
    )
    assert credits["creditLines"] == ["网译版", "翻译：某人", "台版 转载 某论坛"], credits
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
    selftest_commands(toc)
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
