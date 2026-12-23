"""Link safety, hidden-tab polling, persistent error toasts and mock coverage."""
from conftest import BASE, Ui
from playwright.sync_api import expect

# Counts requests to /api/jobs and lets a test flip document.hidden.
HOOK = """
window.__jobCalls = 0;
window.__setHidden = (v) => {
  Object.defineProperty(document, 'hidden', { configurable: true, get: () => v });
  document.dispatchEvent(new Event('visibilitychange'));
};
const wrap = () => {
  const f = window.fetch;
  if (f.__wrapped) return;
  const w = (input, init) => {
    const url = typeof input === 'string' ? input : input.url;
    if (new URL(url, location.href).pathname === '/api/jobs') window.__jobCalls++;
    return f(input, init);
  };
  w.__wrapped = true;
  window.fetch = w;
};
window.__wrap = wrap;
"""


def test_unsafe_urls_do_not_become_links(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    ui.open("library")
    # Swap source URLs in the book payload for a javascript: one and a web one.
    page.evaluate(
        """() => {
          const f = window.fetch;
          window.fetch = async (input, init) => {
            const res = await f(input, init);
            const url = typeof input === 'string' ? input : input.url;
            if (!/^\\/api\\/books\\/[a-z0-9]+\\/\\d+$/.test(new URL(url, location.href).pathname)) return res;
            const data = await res.json();
            data.sources[0].url = 'javascript:alert(1)';
            if (data.sources[1]) data.sources[1].url = 'https://example.com/book';
            return new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } });
          };
        }"""
    )
    page.evaluate("location.hash = '#/book/bilinovel/1000'")
    page.wait_for_selector("#panel:not([hidden]) .src-item")
    hrefs = page.eval_on_selector_all("#panel a.ext", "els => els.map(a => a.href)")
    assert hrefs == ["https://example.com/book"]


def test_missing_mock_script_falls_back(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    page.route("**/dev/mock.js", lambda route: route.fulfill(status=404, body="not found"))
    # Without the mock the real API does not exist either; the page must still render.
    page.route("**/api/**", lambda route: route.fulfill(status=503, body="{}", content_type="application/json"))
    # The browser reports both refused loads on the console.
    ui.allow_errors("Failed to load resource")
    with page.expect_console_message(
        lambda m: m.type == "warning" and "mock data is not available" in m.text
    ):
        page.goto(f"{BASE}/index.html?mock#/search")
    expect(page.locator("#search-form")).to_be_visible()


def test_polling_pauses_while_hidden(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    page.add_init_script(HOOK)
    ui.open("jobs")
    page.wait_for_selector("#view-jobs")
    page.evaluate("window.__wrap()")
    page.evaluate("window.__setHidden(true)")
    # A poll started before the tab was hidden may still be running; count
    # from when it has finished.
    ui.wait_idle()
    page.evaluate("window.__jobCalls = 0")
    # Asserts that no call happens, so there is no event to wait for.
    page.wait_for_timeout(3500)
    assert page.evaluate("window.__jobCalls") == 0
    page.evaluate("window.__setHidden(false)")
    page.wait_for_function("window.__jobCalls >= 1")


def test_error_toast_stays_until_dismissed(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    ui.open("follows")
    page.wait_for_selector("#view-follows")
    page.evaluate(
        """() => {
          const f = window.fetch;
          window.fetch = (input, init = {}) => {
            const url = typeof input === 'string' ? input : input.url;
            if (url.includes('/api/follows/check')) {
              return Promise.resolve(new Response(JSON.stringify({ error: 'boom' }), { status: 500, headers: { 'Content-Type': 'application/json' } }));
            }
            return f(input, init);
          };
        }"""
    )
    page.get_by_role("button", name="立即檢查").click()
    toast = page.locator(".toast.error")
    expect(toast).to_contain_text("boom")
    # Asserts that the toast is not dismissed on its own: longer than the 4 s
    # an ordinary toast stays.
    page.wait_for_timeout(7000)
    expect(toast).to_be_visible()
    toast.get_by_role("button", name="關閉訊息").focus()
    page.keyboard.press("Enter")
    expect(toast).to_have_count(0)


def test_mock_answers_every_route_the_ui_calls(desktop: Ui) -> None:
    """A 404 from the mock means the UI calls a route the mock lacks."""
    ui, page = desktop, desktop.page
    page.add_init_script(
        """
        window.__bad = [];
        window.__watch = () => {
          const f = window.fetch;
          if (f.__watched) return;
          const w = async (input, init) => {
            const res = await f(input, init);
            const url = typeof input === 'string' ? input : input.url;
            const path = new URL(url, location.href).pathname;
            if (path.startsWith('/api/') && res.status === 404) window.__bad.push((init?.method || 'GET') + ' ' + path);
            return res;
          };
          w.__watched = true;
          window.fetch = w;
        };
        """
    )
    ui.open("library", query="&bundle&update")
    page.evaluate("window.__watch()")
    for tab in ("search", "jobs", "follows", "library"):
        page.evaluate(f"location.hash = '#/{tab}'")
        page.wait_for_function(
            "t => document.querySelector('#view-' + t)?.textContent.trim().length > 0", arg=tab
        )
        ui.wait_idle()
    page.evaluate("location.hash = '#/book/bilinovel/1000'")
    page.wait_for_selector("#panel:not([hidden]) .src-item")
    # Only probe findings mark a volume's edition as inferred.
    expect(page.locator("#panel .vols-box .chip.inferred").first).to_be_visible()
    ui.wait_idle()
    page.evaluate("location.hash = '#/jobs'")
    page.locator("#btn-settings").click()
    expect(page.locator("#export-size")).to_contain_text("個檔案")
    expect(page.locator("#app-version")).to_have_text("v0.1.0")
    ui.wait_idle()
    assert page.evaluate("window.__bad") == []
