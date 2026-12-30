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
import itertools
import json
import os
import re
import struct
import tempfile
import time
import traceback
import zipfile
import zlib
from collections.abc import Callable
from types import SimpleNamespace
from typing import Any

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
    if (
        ctypes.windll.kernel32.GetShortPathNameW(bundle, buffer, len(buffer))
        and buffer.value.isascii()
    ):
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
import requests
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
# Downloaded illustrations per log line.
IMAGE_LOG_EVERY = 10
MISSING_MARKER = "出现错误"
CHARSET_COOKIE = "jieqiUserCharset=utf-8"
# Protocol error code (docs/engines.md) for a site that limits the request rate.
RATE_LIMITED = "rate_limited"

# A catalog: volume names with their (chapter title, url) pairs, as upstream's
# parse_toc returns it.
Chapters = list[tuple[str, str]]
Toc = list[tuple[str, Chapters]]


class EngineError(Exception):
    """A failure whose message is shown to the user as is; [code] is the
    protocol error code, if any."""

    def __init__(self, message: str, code: str | None = None) -> None:
        super().__init__(message)
        self.code = code


# ─── Helpers ────────────────────────────────────────────


# Protocol output always goes to the real stdout, even while upstream's
# prints are redirected (see main).
def emit_event(event: dict[str, object]) -> None:
    print(
        EVENT_PREFIX + json.dumps(event, ensure_ascii=False),
        file=sys.__stdout__,
        flush=True,
    )


def print_json(obj: dict[str, object]) -> None:
    print(json.dumps(obj, ensure_ascii=False), file=sys.__stdout__, flush=True)


def ensure_charset_cookie() -> None:
    # Book pages are GBK unless this cookie asks for UTF-8, which is what
    # upstream decodes them as. Fetcher reads WENKU8_COOKIE when constructed.
    cookie = os.environ.get("WENKU8_COOKIE", "").strip()
    if "jieqiUserCharset=" not in cookie:
        os.environ["WENKU8_COOKIE"] = (
            f"{cookie}; {CHARSET_COOKIE}" if cookie else CHARSET_COOKIE
        )


def new_fetcher(delay: tuple[float, float] | None = None) -> Fetcher:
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


def error_code(error: Exception) -> str | None:
    """The protocol error code of a failure, if it has one."""
    if isinstance(error, EngineError):
        return error.code
    if isinstance(error, FetchError) and is_rate_limited(error):
        return RATE_LIMITED
    return None


def volume_key(chapters: Chapters) -> str:
    lines = [f"{title}\0{url}" for title, url in chapters]
    return hashlib.sha1("\n".join(lines).encode("utf-8")).hexdigest()


def detail_fields(aid: int, detail: dict[str, Any]) -> dict[str, object]:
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


def info_json(aid: int, detail: dict[str, Any], toc: Toc) -> dict[str, object]:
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


def probe_json(aid: int, detail: dict[str, Any]) -> dict[str, object]:
    result = detail_fields(aid, detail)
    result["updated"] = detail.get("update", "")
    result["words"] = detail.get("length", "")
    return result


def fetch_detail(fetcher: Fetcher, aid: int) -> dict[str, Any] | None:
    """Detail fields, or None when the site has no such book."""
    html = fetcher.get(gen_epub.book_url(aid))
    if is_missing(html):
        return None
    return gen_epub.parse_detail(html)


def fetch_toc(fetcher: Fetcher, aid: int) -> Toc:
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


def text_sample(blocks: list[tuple[str, str]]) -> dict[str, object]:
    texts = [v for kind, v in blocks if kind == "p"]
    return {
        "creditLines": [
            t for t in texts[:CREDIT_SCAN_BLOCKS] if CREDIT_LINE.search(t)
        ],
        "sampleChars": sum(len("".join(t.split())) for t in texts),
        "blocked": any(gen_epub.COPYRIGHT_NOTICE in t for t in texts),
    }


def inline_pictures(result: dict[str, object], blocks: list[tuple[str, str]]) -> list[str]:
    """Records pictures inside the sampled text chapter of a volume without
    an illustration chapter. Only that chapter is read, so the count is a
    lower bound."""
    images = [v for kind, v in blocks if kind == "img"]
    if images:
        result["illustrations"] = len(images)
        result["illustrationsPartial"] = True
    return images


def image_alive(url: str) -> bool:
    # Upstream's image session, a requests.Session (checked by selftest).
    try:
        r = gen_epub._img_session.head(url, timeout=20, allow_redirects=True)
    except requests.RequestException:
        # No answer, or not one worth reading: the image is gone.
        return False
    if r.status_code == 429:
        raise EngineError(
            "圖片伺服器限制請求頻率（HTTP 429），請稍後再試", RATE_LIMITED
        )
    length = r.headers.get("content-length")
    # A tiny body is a placeholder, not a picture.
    too_small = length is not None and length.isdigit() and int(length) <= 100
    return r.status_code == 200 and not too_small


def inspect_volume(
    fetcher: Fetcher,
    name: str,
    chapters: Chapters,
    check_images: int,
    last_image: list[float],
) -> dict[str, Any]:
    illustration = next(
        (url for title, url in chapters if title == ILLUSTRATION_CHAPTER), None
    )
    text = next(
        (url for title, url in chapters if title != ILLUSTRATION_CHAPTER), None
    )
    # The illustration chapter is a single page on this site.
    result: dict[str, Any] = {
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
        chapters_of: dict[str, Chapters] = {}
        for name, chapters in fetch_toc(fetcher, aid):
            chapters_of.setdefault(name, chapters)
        last_image = [0.0]
        for name in names:
            entry: dict[str, Any]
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


def resolve_volumes(toc: Toc, names: list[str]) -> dict[int, str]:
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
        image_count = itertools.count(1)
        orig_parse_toc = gen_epub.parse_toc
        orig_fetch_chapter = gen_epub.fetch_chapter
        orig_fetch_image = gen_epub.fetch_image
        orig_create_epub = gen_epub.create_epub

        def parse_toc(html: str, base: str) -> Toc:
            # build_novel fetches the catalog again; indices must still match.
            fresh = orig_parse_toc(html, base)
            if any(
                i > len(fresh) or fresh[i - 1][0] != name
                for i, name in selected.items()
            ):
                raise EngineError("目錄在下載期間有變動，請重試")
            return fresh

        def fetch_chapter(fetcher_: Fetcher, aid_: int, url: str) -> str:
            label = volume_of_url.get(url)
            if label is not None and label != state["label"]:
                state["label"] = label
                emit_event({"type": "label", "label": label})
            content = orig_fetch_chapter(fetcher_, aid_, url)
            state["done"] += 1
            emit_event({"type": "progress", "done": state["done"]})
            return content

        def fetch_image(aid_: int, url: str) -> bytes | None:
            data = orig_fetch_image(aid_, url)
            # The site cover is only a fallback, not an illustration.
            if data is None and url != cover:
                state["missing_images"] += 1
            # build_novel prints nothing while it downloads the images, and
            # the server ends an engine that stays silent.
            count = next(image_count)
            if count % IMAGE_LOG_EVERY == 0:
                print(f"已處理 {count} 張插圖", flush=True)
            return data

        create_signature = inspect.signature(orig_create_epub)

        def create_epub(*args: object, **kwargs: object) -> object:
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

    def __init__(
        self,
        toc: Toc,
        book: str = "book_1.html",
        fail: dict[str, Exception] | None = None,
    ) -> None:
        self.toc = toc
        self.book = book
        self.fail = fail or {}

    def get(
        self,
        url: str,
        check: Callable[[str], bool] | None = None,
        encoding: str | None = None,
    ) -> str:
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


class FakeImageSession:
    """Stands in for upstream's image session: answers every HEAD request
    with [status] and [length], or raises [error]."""

    def __init__(
        self, status: int = 200, length: str = "5000", error: Exception | None = None
    ) -> None:
        self.status = status
        self.length = length
        self.error = error

    def head(self, url: str, timeout: float, allow_redirects: bool) -> SimpleNamespace:
        if self.error is not None:
            raise self.error
        return SimpleNamespace(
            status_code=self.status, headers={"content-length": self.length}
        )


def run_command(
    argv: list[str],
    fetcher: FixtureFetcher | Fetcher,
    events: list[dict[str, object]] | None = None,
) -> tuple[int, list[dict[str, object]]]:
    """Runs main() with the fetcher swapped in and returns the exit code and
    the JSON lines it printed; download events go to [events]."""
    out: list[dict[str, object]] = []
    saved = (print_json, emit_event, new_fetcher, sys.stdout, sys.stderr, os.getcwd())
    globals()["print_json"] = out.append
    globals()["emit_event"] = (events if events is not None else []).append
    globals()["new_fetcher"] = lambda delay=None: fetcher
    try:
        # main() sends upstream chatter and tracebacks to stderr; download
        # leaves it on stdout.
        with open(os.devnull, "w", encoding="utf-8") as sink:
            sys.stdout = sys.stderr = sink
            code = main(argv)
    finally:
        globals()["print_json"], globals()["emit_event"] = saved[0], saved[1]
        globals()["new_fetcher"] = saved[2]
        sys.stdout, sys.stderr = saved[3], saved[4]
        # download works inside its outDir.
        os.chdir(saved[5])
    return code, out


def expect_error(
    argv: list[str], fetcher: FixtureFetcher, message: str, code: str | None = None
) -> None:
    status, out = run_command(argv, fetcher)
    failure = {"error": message} if code is None else {"error": message, "code": code}
    assert status != 0 and out == [failure], (argv, status, out)


def write_spec(folder: str, spec: object) -> str:
    with tempfile.NamedTemporaryFile(
        "w", suffix=".json", dir=folder, delete=False, encoding="utf-8"
    ) as handle:
        if isinstance(spec, str):
            handle.write(spec)
        else:
            json.dump(spec, handle, ensure_ascii=False)
    return handle.name


def selftest_image_check() -> None:
    """image_alive on canned answers of the image host."""
    saved = gen_epub._img_session
    try:
        gen_epub._img_session = FakeImageSession()
        assert image_alive("u")
        for dead in (
            FakeImageSession(length="80"),
            FakeImageSession(status=404),
            FakeImageSession(error=requests.ConnectionError("refused")),
        ):
            gen_epub._img_session = dead
            assert not image_alive("u"), vars(dead)
        gen_epub._img_session = FakeImageSession(status=429)
        try:
            image_alive("u")
            raise AssertionError("HTTP 429 taken for an answer")
        except EngineError as e:
            assert e.code == RATE_LIMITED, e.code
    finally:
        gen_epub._img_session = saved


def selftest_commands(toc: Toc, folder: str) -> None:
    """info, probe, inspect and download end to end on fixture pages: their
    JSON output and the error messages the server shows. Spec files go to
    [folder]."""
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
    assert error_code(FetchError("curl_cffi 抓取失败: HTTP 429")) == RATE_LIMITED
    assert error_code(FetchError("HTTP 500")) is None
    assert error_code(EngineError("x", RATE_LIMITED)) == RATE_LIMITED
    assert error_code(EngineError("x")) is None
    assert error_code(ValueError("HTTP 429")) is None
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
    expect_error(["probe", "1", "1"], limited, "抓取失敗：HTTP 429", RATE_LIMITED)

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
            folder,
            {"bookId": "1", "volumes": [illustrated, "不存在", short], "checkImages": 2},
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

        spec = write_spec(folder, {"bookId": 1, "volumes": [illustrated], "checkImages": 0})
        code, out = run_command(["inspect", spec], site)
        assert code == 0 and out[0]["imagesChecked"] == 0 and len(checked) == 4, out

        # One failing volume is reported in its place; a rate limit ends the call.
        spec = write_spec(folder, {"bookId": 1, "volumes": [illustrated, short]})
        text_url = toc[0][1][1][1]
        failing = FixtureFetcher(toc, fail={text_url: ValueError("page broke")})
        code, out = run_command(["inspect", spec], failing)
        assert code == 0 and out[0] == {"volume": illustrated, "error": "page broke"}, out
        assert out[1]["volume"] == short and "error" not in out[1], out
        limited = FixtureFetcher(toc, fail={text_url: FetchError("HTTP 429")})
        code, out = run_command(["inspect", spec], limited)
        assert code == 1 and out == [
            {"error": "抓取失敗：HTTP 429", "code": RATE_LIMITED}
        ], out
    finally:
        globals()["image_alive"], globals()["IMAGE_CHECK_GAP"] = saved

    # The image host limiting the rate ends the call too.
    saved_session, saved_gap = gen_epub._img_session, IMAGE_CHECK_GAP
    gen_epub._img_session = FakeImageSession(status=429)
    globals()["IMAGE_CHECK_GAP"] = 0.0
    try:
        spec = write_spec(folder, {"bookId": 1, "volumes": [illustrated]})
        code, out = run_command(["inspect", spec], site)
        assert code == 1 and out == [
            {"error": "圖片伺服器限制請求頻率（HTTP 429），請稍後再試", "code": RATE_LIMITED}
        ], out
    finally:
        gen_epub._img_session = saved_session
        globals()["IMAGE_CHECK_GAP"] = saved_gap

    for bad_spec in (
        "not json",
        {"bookId": 1},
        {"bookId": 1, "volumes": []},
        {"bookId": 1, "volumes": [1]},
        {"bookId": 1, "volumes": ["a"], "checkImages": -1},
        {"bookId": 1, "volumes": ["a"], "checkImages": "1"},
        {"volumes": ["a"]},
    ):
        code, out = run_command(["inspect", write_spec(folder, bad_spec)], site)
        assert code == 1 and list(out[0]) == ["error"], (bad_spec, out)
    code, out = run_command(["inspect", "/nonexistent/spec.json"], site)
    assert code == 1 and out[0]["error"].startswith("無法讀取探查設定"), out

    # Download settings and the command line itself. The temp folder is an
    # absolute path on every system ("/tmp" is not one on Windows).
    absolute = folder
    for bad_spec in (
        {"bookId": 1, "volumes": ["a"], "outDir": "relative"},
        {"bookId": 1, "volumes": [], "outDir": absolute},
    ):
        try:
            read_spec(write_spec(folder, bad_spec))
            raise AssertionError(f"spec {bad_spec} accepted")
        except EngineError:
            pass
    good = {"bookId": "7", "volumes": ["a"], "merge": 1, "outDir": absolute}
    assert read_spec(write_spec(folder, good)) == (7, ["a"], True, absolute)

    # A failed download reports the error as an event and as the last line,
    # both with the error code.
    out_dir = os.path.join(folder, "out")
    spec = write_spec(folder, {"bookId": 1, "volumes": [illustrated], "outDir": out_dir})
    limited = FixtureFetcher(
        toc, fail={gen_epub.toc_url(1): FetchError("curl_cffi 抓取失败: HTTP 429")}
    )
    events: list[dict[str, object]] = []
    code, out = run_command(["download", spec], limited, events)
    message = "抓取失敗：curl_cffi 抓取失败: HTTP 429"
    assert code == 1 and out == [{"error": message, "code": RATE_LIMITED}], out
    assert events == [{"type": "error", "message": message, "code": RATE_LIMITED}], events
    for argv in ([], ["info"], ["info", "1", "2"], ["nope"]):
        expect_error(argv, site, "參數錯誤")
    expect_error(["selftest", "x"], site, "參數錯誤")


def check_signature(
    name: str,
    func: Callable[..., object],
    positional: tuple[str, ...],
    keywords: tuple[str, ...] = (),
    wrapped: bool = False,
) -> None:
    """Fails unless [func] still takes [positional] first, in that order, and
    accepts [keywords]. A function the adapter calls may gain optional
    parameters; one it wraps may not, as upstream could start passing them."""
    signature = inspect.signature(func)
    params = list(signature.parameters.values())
    head = params[: len(positional)]
    rest = params[len(positional) :]
    by_position = (
        inspect.Parameter.POSITIONAL_ONLY,
        inspect.Parameter.POSITIONAL_OR_KEYWORD,
    )
    matches = (
        [p.name for p in head] == list(positional)
        and all(p.kind in by_position for p in head)
        and all(k in signature.parameters for k in keywords)
    )
    if wrapped:
        matches = matches and not rest
    else:
        variadic = (inspect.Parameter.VAR_POSITIONAL, inspect.Parameter.VAR_KEYWORD)
        matches = matches and all(
            p.default is not p.empty or p.kind in variadic or p.name in keywords
            for p in rest
        )
    assert matches, f"upstream changed the signature of {name}: {signature}"


def selftest_signatures() -> None:
    """The upstream parameters the adapter depends on."""
    for name, positional in (
        ("book_url", ("aid",)),
        ("toc_url", ("aid",)),
        ("cover_url", ("aid",)),
        ("parse_detail", ("html",)),
        ("parse_chapter", ("content_html",)),
    ):
        check_signature(name, getattr(gen_epub, name), positional)
    for name, positional in (
        ("parse_toc", ("html", "base")),
        ("fetch_chapter", ("fetcher", "aid", "url")),
        ("fetch_image", ("aid", "url")),
    ):
        check_signature(name, getattr(gen_epub, name), positional, wrapped=True)
    check_signature(
        "build_novel",
        gen_epub.build_novel,
        ("fetcher", "aid"),
        ("split", "compress", "max_side", "with_images", "only_volumes"),
    )
    check_signature(
        "Fetcher", Fetcher.__init__, ("self", "scraper"), ("fallback", "delay")
    )
    check_signature(
        "Fetcher.get", Fetcher.get, ("self", "url", "validate"), ("encoding",)
    )
    check_signature("Fetcher.close", Fetcher.close, ("self",))
    # The adapter passes create_epub's arguments through and reads two by name.
    params = inspect.signature(gen_epub.create_epub).parameters
    assert "volumes" in params and "output_path" in params, (
        "upstream changed the signature of create_epub: "
        f"{inspect.signature(gen_epub.create_epub)}"
    )


class FixtureSiteSession:
    """Stands in for the HTTP session inside upstream's Fetcher, so that its
    request handling and page checks run as they do on the site."""

    def __init__(self, pages: dict[str, str]) -> None:
        self.pages = pages

    def get(self, url: str, timeout: float, allow_redirects: bool) -> SimpleNamespace:
        page = self.pages.get(url)
        return SimpleNamespace(
            url=url,
            status_code=404 if page is None else 200,
            headers={},
            text=page or "",
            encoding=None,
        )


class FixtureImageHost:
    """Stands in for upstream's image session on download: every url serves
    [data], except those in [dead]."""

    def __init__(self, data: bytes, dead: set[str]) -> None:
        self.data = data
        self.dead = dead

    def get(self, url: str, timeout: float) -> SimpleNamespace:
        if url in self.dead:
            return SimpleNamespace(status_code=404, content=b"")
        return SimpleNamespace(status_code=200, content=self.data)


def tiny_png() -> bytes:
    """A 16x16 grey PNG; stored uncompressed, as upstream rejects images of
    100 bytes or less."""

    def chunk(kind: bytes, body: bytes) -> bytes:
        crc = struct.pack(">I", zlib.crc32(kind + body))
        return struct.pack(">I", len(body)) + kind + body + crc

    rows = b"".join(b"\0" + bytes(range(0, 256, 16)) for _ in range(16))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", 16, 16, 8, 0, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(rows, 0))
        + chunk(b"IEND", b"")
    )


def run_download(
    folder: str,
    pages: dict[str, str],
    volumes: list[str],
    merge: bool = False,
) -> tuple[int, list[dict[str, object]]]:
    """Runs `download` with the real upstream Fetcher on [pages] and returns
    the exit code and the events."""
    fetcher = new_fetcher((0.0, 0.0))
    # Without this attribute the fetcher would open a real session.
    assert hasattr(fetcher, "_cffi"), "upstream Fetcher lost _cffi"
    fetcher._cffi = FixtureSiteSession(pages)
    # A fresh folder, so upstream's disk cache cannot answer for the site.
    out_dir = tempfile.mkdtemp(dir=folder)
    spec = write_spec(
        folder,
        {"bookId": 1, "volumes": volumes, "merge": merge, "outDir": out_dir},
    )
    events: list[dict[str, object]] = []
    code, out = run_command(["download", spec], fetcher, events)
    errors = [e for e in events if e["type"] == "error"]
    assert (code == 0) == (not errors) and len(out) == len(errors), (code, out, events)
    return code, events


def check_epub(path: object, volumes: list[str], images: int, png: bytes) -> None:
    """The EPUB holds the volumes, the chapter text and [images] illustrations."""
    assert isinstance(path, str) and os.path.isabs(path) and os.path.isfile(path), path
    with zipfile.ZipFile(path) as epub:
        assert epub.testzip() is None, path
        assert epub.read("mimetype") == b"application/epub+zip", path
        names = epub.namelist()
        pictures = [n for n in names if re.search(r"Images/(\w+_)?img\d+\.png$", n)]
        assert len(pictures) == images, (path, names)
        assert all(epub.read(n) == png for n in pictures), path
        text = "".join(
            epub.read(n).decode("utf-8") for n in names if n.endswith(".xhtml")
        )
    assert "台版 转自 天使动漫论坛" in text, path
    assert all(volume in text for volume in volumes), (path, volumes)
    assert all(os.path.basename(n) in text for n in pictures), path


def selftest_download(toc: Toc, folder: str) -> None:
    """The download path on fixtures: upstream fetches, parses and builds the
    EPUB, and the adapter reports events through its wrappers."""
    first, second = toc[0][0], toc[1][0]
    pages = {
        gen_epub.book_url(1): read_fixture("book_1.html"),
        gen_epub.toc_url(1): read_fixture("toc_1.html"),
    }
    for _, chapters in toc[:2]:
        for title, url in chapters:
            pages[url] = read_fixture(
                "chapter_illustrations.html"
                if title == ILLUSTRATION_CHAPTER
                else "chapter_text.html"
            )
    pictures = [
        v
        for kind, v in gen_epub.parse_chapter(
            read_fixture("chapter_illustrations.html")
        )
        if kind == "img"
    ]
    png = tiny_png()
    count = len(toc[0][1])

    saved = (gen_epub._img_session, gen_epub.time)
    wrapped = ("parse_toc", "fetch_chapter", "fetch_image", "create_epub")
    originals = [getattr(gen_epub, name) for name in wrapped]
    try:
        # Upstream waits between image retries.
        gen_epub.time = SimpleNamespace(sleep=lambda seconds: None)
        gen_epub._img_session = FixtureImageHost(png, set())
        code, events = run_download(folder, pages, [first])
        assert code == 0, events
        assert events[:-1] == [
            {"type": "total", "chapters": count},
            {"type": "label", "label": first},
            *({"type": "progress", "done": n} for n in range(1, count + 1)),
        ], events
        output = events[-1]
        assert output["type"] == "output" and output["volumes"] == [first], output
        check_epub(output["path"], [first], len(pictures), png)
        assert [getattr(gen_epub, name) for name in wrapped] == originals

        code, events = run_download(folder, pages, [second, first], merge=True)
        outputs = [e for e in events if e["type"] == "output"]
        assert code == 0 and [e["volumes"] for e in outputs] == [[first, second]], events
        assert [e["label"] for e in events if e["type"] == "label"] == [first, second]
        check_epub(outputs[0]["path"], [first, second], len(pictures), png)

        # Missing illustrations are counted and reported; the site cover, which
        # upstream then falls back to, is not one of them.
        for dead in (pictures[:1], pictures):
            gen_epub._img_session = FixtureImageHost(
                png, {*dead, gen_epub.cover_url(1)}
            )
            code, events = run_download(folder, pages, [first])
            warnings = [e for e in events if e["type"] == "warning"]
            assert code == 0 and [w["missingImages"] for w in warnings] == [
                len(dead)
            ], events
            check_epub(events[-1]["path"], [first], len(pictures) - len(dead), png)

        # A volume with nothing in it fails the job, after the others.
        gen_epub._img_session = FixtureImageHost(png, set())
        empty = dict(pages)
        empty.update({url: '<div id="content"></div>' for _, url in toc[1][1]})
        code, events = run_download(folder, empty, [first, second])
        assert code == 1 and [e["volumes"] for e in events if e["type"] == "output"] == [
            [first]
        ], events
        assert events[-1] == {
            "type": "error",
            "message": f"這些卷沒有可用的內容：{second}",
        }, events
    finally:
        gen_epub._img_session, gen_epub.time = saved


def cmd_selftest() -> None:
    for name in (
        "parse_toc",
        "fetch_chapter",
        "fetch_image",
        "create_epub",
        "CopyrightBlocked",
    ):
        assert hasattr(gen_epub, name), f"gen_epub lost {name}"
    # image_alive sends its HEAD requests through upstream's image session.
    assert isinstance(getattr(gen_epub, "_img_session", None), requests.Session), (
        "gen_epub lost _img_session"
    )
    selftest_signatures()
    selftest_image_check()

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
    with tempfile.TemporaryDirectory() as folder:
        selftest_commands(toc, folder)
        selftest_download(toc, folder)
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
        error, message = e, str(e)
    except gen_epub.CopyrightBlocked as e:
        error, message = e, "這本書已因版權問題被輕小說文庫下架，無法取得正文"
    except LoginExpired as e:
        error, message = e, "輕小說文庫要求登入，請設定 WENKU8_COOKIE"
    except FetchError as e:
        error, message = e, f"抓取失敗：{e}"
    except AssertionError as e:
        traceback.print_exc()
        error, message = e, f"自我檢查失敗：{e}"
    except Exception as e:  # noqa: BLE001 - report anything else per the protocol
        traceback.print_exc()
        error, message = e, f"內部錯誤：{e}"
    code = error_code(error)
    extra = {} if code is None else {"code": code}
    if argv[0] == "download":
        emit_event({"type": "error", "message": message, **extra})
    print_json({"error": message, **extra})
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
