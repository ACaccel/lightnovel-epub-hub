"""Fixtures for the static web UI tests.

The UI runs against web/dev/mock.js (`index.html?mock`), so a plain static
file server on port 8765 is all that is needed (scripts/test-web.sh starts it).
"""
import os

import pytest

BASE = os.environ.get("WEB_BASE_URL", "http://127.0.0.1:8765")
DESKTOP = {"width": 1440, "height": 900}
PHONE = {"width": 390, "height": 844}
SCHEMES = ["dark", "light"]


class Ui:
    """A page with error collection and a few helpers."""

    def __init__(self, page):
        self.page = page
        self.errors = []
        page.on("pageerror", lambda e: self.errors.append(f"pageerror: {e}"))
        page.on(
            "console",
            lambda m: self.errors.append(f"console: {m.text}") if m.type == "error" else None,
        )
        # Questions use the page's own dialog (#dlg-confirm), never the browser's.
        page.on("dialog", lambda d: (self.errors.append(f"native dialog: {d.message}"), d.dismiss()))

    def confirm(self, title_part, *, accept=True):
        """Answers the page's confirmation dialog, checking its title."""
        from playwright.sync_api import expect

        dlg = self.page.locator("#dlg-confirm")
        expect(dlg).to_be_visible()
        expect(dlg.locator("#confirm-title")).to_contain_text(title_part)
        if accept:
            dlg.locator("#btn-confirm-ok").click()
        else:
            dlg.get_by_role("button", name="取消").click()
        expect(dlg).to_be_hidden()

    def open(self, route="library", *, view=None, query=""):
        """Opens the UI on mock data; [query] adds mock options such as "&bundle"."""
        if view:
            self.page.add_init_script(
                f"try {{ localStorage.setItem('libView', '{view}') }} catch (e) {{}}"
            )
        self.page.goto(f"{BASE}/index.html?mock{query}#/{route}")
        if route == "library":
            self.page.wait_for_selector(".lib", state="attached")

    def tile(self, title):
        return self.page.locator(".lib.tile", has_text=title).first

    def open_book(self, title):
        self.tile(title).locator(".tile-link").click()
        self.page.wait_for_selector("#panel:not([hidden]) .panel-files")

    def tile_boxes(self):
        return self.page.eval_on_selector_all(
            ".lib.tile",
            "els => els.map(e => { const r = e.getBoundingClientRect();"
            " return {key: e.dataset.key, x: r.x, y: r.y + scrollY, w: r.width}; })",
        )

    def settled_boxes(self, timeout=3000):
        """Tile boxes once two consecutive reads agree (layout transitions done)."""
        import time

        end = time.monotonic() + timeout / 1000
        prev = self.tile_boxes()
        while time.monotonic() < end:
            self.page.wait_for_timeout(60)
            cur = self.tile_boxes()
            if cur == prev:
                return cur
            prev = cur
        return prev

    def grid_width(self):
        return self.page.eval_on_selector(".lib-grid", "e => e.getBoundingClientRect().width")

    def assert_clean(self):
        assert self.errors == []


@pytest.fixture(params=SCHEMES)
def scheme(request):
    return request.param


@pytest.fixture
def make_ui(browser, scheme):
    contexts = []

    def make(viewport):
        ctx = browser.new_context(viewport=viewport, color_scheme=scheme)
        contexts.append(ctx)
        return Ui(ctx.new_page())

    yield make
    for c in contexts:
        c.close()


@pytest.fixture
def desktop(make_ui):
    return make_ui(DESKTOP)


@pytest.fixture
def phone(make_ui):
    return make_ui(PHONE)
