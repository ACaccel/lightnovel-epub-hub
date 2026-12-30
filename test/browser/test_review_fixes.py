"""Panel closed mid-request, malformed links, prompt polling and script labels."""
import pytest
from conftest import BASE, Ui
from playwright.sync_api import expect

# Exists on both mock sources, one volume only on wenku8.
TWO_SOURCES = "#/book/bilinovel/1000"

# Records the writes the page sends and holds their answers until
# window.__release(), so a test can act while the first one is pending.
HOLD_WRITES = """() => {
  const f = window.fetch;
  let release;
  const gate = new Promise((r) => { release = r; });
  window.__release = release;
  window.__writes = [];
  window.fetch = async (input, init = {}) => {
    const url = typeof input === 'string' ? input : input.url;
    const path = new URL(url, location.href).pathname;
    if (/^\\/api\\/(jobs|follows)/.test(path) && ['POST', 'PUT'].includes(init.method)) {
      window.__writes.push({ path, body: JSON.parse(init.body) });
      await gate;
    }
    return f(input, init);
  };
}"""


def open_two_source_book(ui: Ui) -> None:
    ui.open("search")
    ui.page.evaluate(f"location.hash = '{TWO_SOURCES}'")
    ui.page.wait_for_selector("#panel:not([hidden]) .dl-bar")
    ui.wait_idle()


def close_panel_then_answer(ui: Ui) -> None:
    ui.page.wait_for_function("window.__writes.length === 1")
    ui.page.keyboard.press("Escape")
    expect(ui.page.locator("#panel")).to_be_hidden()
    ui.page.evaluate("window.__release()")


def test_closing_the_panel_keeps_every_source_queued(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    open_two_source_book(ui)
    page.locator("#panel").get_by_role("button", name="全選").click()
    # Probing recommends wenku8 wherever both have a volume, so take one from
    # bilinovel by hand to need two jobs.
    page.locator('#panel .cmp-row button.cell[data-src="bilinovel"]').first.click()
    page.evaluate(HOLD_WRITES)
    page.locator("#panel .dl-bar .btn.primary").click()
    close_panel_then_answer(ui)
    expect(page.locator(".toast")).to_contain_text("已加入下載佇列")
    ui.wait_idle()
    sources = page.evaluate("window.__writes.map((w) => w.body.source)")
    assert sorted(sources) == ["bilinovel", "wenku8"]


def test_closing_the_panel_keeps_every_source_followed(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    open_two_source_book(ui)
    page.evaluate(HOLD_WRITES)
    # The book starts followed; this saves it again with auto-download on.
    page.locator("#panel .follow-box .sub input").check()
    close_panel_then_answer(ui)
    page.wait_for_function("window.__writes.length === 2")
    ui.wait_idle()
    writes = page.evaluate("window.__writes")
    assert [w["path"] for w in writes] == ["/api/follows/bilinovel/1000", "/api/follows/wenku8/1005"]
    assert all(w["body"]["autoDownload"] for w in writes)


@pytest.mark.parametrize("route", ["book/bilinovel/%E0%A4%A", "book/%/1"])
def test_malformed_hash_shows_the_default_view(desktop: Ui, route: str) -> None:
    page = desktop.page
    page.goto(f"{BASE}/index.html?mock#/{route}")
    expect(page.locator("#view-search")).to_contain_text("輸入書名或作者")
    expect(page.locator("#panel")).to_be_hidden()
    # The rest of start-up ran too: the job count comes from polling.
    expect(page.locator('a[data-tab="search"]')).to_have_attribute("aria-current", "page")


def test_queued_download_is_polled_promptly(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    # The page's clock only moves when told to, so the idle 10 s timer cannot
    # stand in for the prompt poll.
    page.clock.install()
    ui.open("search")
    page.clock.run_for(2000)
    page.evaluate(f"location.hash = '{TWO_SOURCES}'")
    button = page.locator("#panel .dl-bar .btn.primary")
    for _ in range(10):
        page.clock.run_for(500)
        if button.count():
            break
    page.evaluate(
        """() => {
          window.__jobReads = 0;
          const f = window.fetch;
          window.fetch = (input, init = {}) => {
            const url = typeof input === 'string' ? input : input.url;
            if (new URL(url, location.href).pathname === '/api/jobs' && !init.method?.startsWith('P')) window.__jobReads++;
            return f(input, init);
          };
        }"""
    )
    button.click()
    # Mock answers take under 0.4 s each; the next poll is due 1.5 s after the
    # list is read, far sooner than the idle interval.
    for _ in range(8):
        page.clock.run_for(500)
    assert page.evaluate("window.__jobReads") >= 2


def test_script_labels_keep_their_own_script(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    page.add_init_script("try { localStorage.setItem('lang', 'cn') } catch (e) {}")
    ui.open("library")
    seg = page.locator("#view-library .lib-toolbar .seg").first
    expect(seg.get_by_role("button")).to_have_text(["繁體书库", "简体书库"])
    expect(page.locator('#lang-seg button[aria-pressed="false"]')).to_have_attribute("title", "繁體中文")
    # Text added and changed after the first pass is converted the same way.
    page.evaluate(
        """() => {
          const el = document.body.appendChild(document.createElement('p'));
          el.id = 'probe';
          el.textContent = '下載繁體檔案';
          el.title = '下載繁體檔案';
        }"""
    )
    probe = page.locator("#probe")
    expect(probe).to_have_text("下载繁體文档")
    expect(probe).to_have_attribute("title", "下载繁體文档")
    page.evaluate("document.querySelector('#probe').firstChild.nodeValue = '繁體與簡介'")
    expect(probe).to_have_text("繁體与简介")


def test_traditional_ui_names_the_simplified_script_in_its_own(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    ui.open("library")
    page.locator("#view-library .seg button", has_text="简体书库").click()
    expect(page.locator("#view-library .lib-others h3")).to_have_text("只有繁體版的書")
    expect(page.locator("#view-library .lib-others button").first).to_have_text("產生简体版")
    ui.open("jobs")
    expect(page.locator("#view-jobs .chip", has_text="简")).to_have_count(1)
