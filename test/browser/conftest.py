"""Fixtures for the static web UI tests.

The UI runs against web/dev/mock.js (`index.html?mock`), so a plain static
file server on port 8765 is all that is needed (scripts/test-web.sh starts it).
Every page fails its case on any page or console error, checked when the case
ends; a case that expects some calls `Ui.allow_errors` first.
"""

import os
import time
from collections.abc import Callable, Iterator

import pytest
from playwright.sync_api import Browser, Locator, Page, expect

BASE = os.environ.get("WEB_BASE_URL", "http://127.0.0.1:8765")
DESKTOP = {"width": 1440, "height": 900}
PHONE = {"width": 390, "height": 844}
SCHEMES = ["dark", "light"]

# Counts the page's unanswered fetch calls in window.__inFlight. Whatever is
# assigned to window.fetch later (the mock, a test's hook) is counted too.
TRACK_FETCH = """
(() => {
  window.__inFlight = 0;
  const track = (f) => (...args) => {
    window.__inFlight++;
    let pending;
    try {
      pending = Promise.resolve(f(...args));
    } catch (e) {
      window.__inFlight--;
      throw e;
    }
    return pending.finally(() => { window.__inFlight--; });
  };
  let current = track(window.fetch);
  Object.defineProperty(window, 'fetch', {
    configurable: true,
    get: () => current,
    set: (f) => { current = track(f); },
  });
})();
"""

Box = dict[str, float | str]


class Ui:
    """A page with error collection and a few helpers."""

    def __init__(self, page: Page) -> None:
        self.page = page
        self.errors: list[str] = []
        self.allowed: list[str] = []
        page.add_init_script(TRACK_FETCH)
        page.on("pageerror", lambda e: self.errors.append(f"pageerror: {e}"))
        page.on(
            "console",
            lambda m: self.errors.append(f"console: {m.text}") if m.type == "error" else None,
        )
        # Questions use the page's own dialog (#dlg-confirm), never the browser's.
        page.on("dialog", lambda d: (self.errors.append(f"native dialog: {d.message}"), d.dismiss()))

    def allow_errors(self, *parts: str) -> None:
        """Lets errors that contain one of [parts] pass the end-of-case check."""
        self.allowed.extend(parts)

    def unexpected_errors(self) -> list[str]:
        return [e for e in self.errors if not any(p in e for p in self.allowed)]

    def wait_idle(self) -> None:
        """Waits until every fetch the page has started is answered."""
        self.page.wait_for_function("window.__inFlight === 0")

    def confirm(self, title_part: str, *, accept: bool = True) -> None:
        """Answers the page's confirmation dialog, checking its title."""
        dlg = self.page.locator("#dlg-confirm")
        expect(dlg).to_be_visible()
        expect(dlg.locator("#confirm-title")).to_contain_text(title_part)
        if accept:
            dlg.locator("#btn-confirm-ok").click()
        else:
            dlg.get_by_role("button", name="取消").click()
        expect(dlg).to_be_hidden()

    def open(self, route: str = "library", *, view: str | None = None, query: str = "") -> None:
        """Opens the UI on mock data; [query] adds mock options such as "&bundle"."""
        if view:
            self.page.add_init_script(
                f"try {{ localStorage.setItem('libView', '{view}') }} catch (e) {{}}"
            )
        self.page.goto(f"{BASE}/index.html?mock{query}#/{route}")
        # The mock loads after the page: a request a test makes before that
        # would reach the static file server.
        self.page.wait_for_selector("html[data-mock]", state="attached")
        if route == "library":
            self.page.wait_for_selector(".lib", state="attached")

    def tile(self, title: str) -> Locator:
        return self.page.locator(".lib.tile", has_text=title).first

    def open_book(self, title: str) -> None:
        self.tile(title).locator(".tile-link").click()
        self.page.wait_for_selector("#panel:not([hidden]) .panel-files")

    def tile_boxes(self) -> list[Box]:
        return self.page.eval_on_selector_all(
            ".lib.tile",
            "els => els.map(e => { const r = e.getBoundingClientRect();"
            " return {key: e.dataset.key, x: r.x, y: r.y + scrollY, w: r.width}; })",
        )

    def settled_boxes(self, timeout: float = 3000) -> list[Box]:
        """Tile boxes once two consecutive reads agree (layout transitions done)."""
        end = time.monotonic() + timeout / 1000
        prev = self.tile_boxes()
        while time.monotonic() < end:
            # Poll interval of the comparison, not a wait for some event.
            self.page.wait_for_timeout(60)
            cur = self.tile_boxes()
            if cur == prev:
                return cur
            prev = cur
        return prev

    def grid_width(self) -> float:
        # A refresh replaces the grid; until the new one is laid out it
        # measures 0.
        handle = self.page.wait_for_function(
            "() => document.querySelector('.lib-grid')?.getBoundingClientRect().width || 0"
        )
        return handle.json_value()


@pytest.fixture(params=SCHEMES)
def scheme(request: pytest.FixtureRequest) -> str:
    return request.param


@pytest.fixture
def make_ui(browser: Browser, scheme: str) -> Iterator[Callable[[dict[str, int]], Ui]]:
    contexts = []
    uis: list[Ui] = []

    def make(viewport: dict[str, int]) -> Ui:
        ctx = browser.new_context(viewport=viewport, color_scheme=scheme)
        contexts.append(ctx)
        ui = Ui(ctx.new_page())
        uis.append(ui)
        return ui

    yield make
    try:
        errors = [e for ui in uis for e in ui.unexpected_errors()]
        assert errors == [], "page or console errors"
    finally:
        for c in contexts:
            c.close()


@pytest.fixture
def desktop(make_ui: Callable[[dict[str, int]], Ui]) -> Ui:
    return make_ui(DESKTOP)


@pytest.fixture
def phone(make_ui: Callable[[dict[str, int]], Ui]) -> Ui:
    return make_ui(PHONE)
