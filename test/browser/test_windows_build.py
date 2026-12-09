"""The Windows build's differences: no OPDS, a movable library folder, and,
inside the app window, files opened in place instead of downloaded."""
from playwright.sync_api import expect

# WebView2's window.chrome.webview as the Windows app answers it: window
# settings on shell:get, a chosen folder on shell:pickFolder.
FAKE_HOST = r"""
(() => {
  const listeners = [];
  const sent = [];
  window.__sent = sent;
  const reply = (shell) => setTimeout(() => listeners.forEach((fn) => fn({ data: { shell } })), 0);
  window.chrome = window.chrome || {};
  window.chrome.webview = {
    addEventListener: (type, fn) => { if (type === 'message') listeners.push(fn); },
    postMessage: (msg) => {
      sent.push(msg);
      if (msg === 'shell:get') reply({ closeExits: false });
      if (msg === 'shell:pickFolder') reply({ pickedFolder: 'D:\\輕小說' });
    },
  };
})();
"""


def first_file_row(ui):
    ui.open_book("我的青春")
    return ui.page.locator("#panel .file").first


def test_service_shows_opds_and_downloads(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    page.locator("#btn-settings").click()
    expect(page.locator("#opds-sec")).to_be_visible()
    expect(page.locator("#library-sec")).to_be_hidden()
    page.keyboard.press("Escape")
    row = first_file_row(ui)
    expect(row.locator("a.f-dl")).to_have_text("下載")
    ui.assert_clean()


def test_bundle_in_a_browser_moves_by_typed_path(desktop):
    ui, page = desktop, desktop.page
    ui.open(query="&bundle")
    page.locator("#btn-settings").click()
    expect(page.locator("#opds-sec")).to_be_hidden()
    sec = page.locator("#library-sec")
    expect(sec).to_be_visible()
    expect(page.locator("#library-dir")).to_have_text("C:\\輕小說 EPUB 匯流站\\data\\library")
    expect(page.locator("#btn-library-pick")).to_be_hidden()
    expect(page.locator("#btn-library-default")).to_be_hidden()

    page.on("dialog", lambda d: d.accept())
    page.locator("#library-input").fill("E:\\書")
    page.locator("#btn-library-move").click()
    expect(page.locator("#library-dir")).to_have_text("E:\\書", timeout=10000)
    expect(page.locator("#toasts")).to_contain_text("書庫已搬到新位置")
    expect(page.locator("#btn-library-default")).to_be_visible()
    page.keyboard.press("Escape")
    # No app window: files still download.
    row = first_file_row(ui)
    expect(row.locator("a.f-dl")).to_have_text("下載")
    ui.assert_clean()


def test_bundle_rejects_a_relative_path(desktop):
    ui, page = desktop, desktop.page
    ui.open(query="&bundle")
    page.locator("#btn-settings").click()
    page.on("dialog", lambda d: d.accept())
    page.locator("#library-input").fill("書")
    page.locator("#library-input").press("Enter")
    expect(page.locator("#toasts")).to_contain_text("完整的資料夾路徑")
    ui.errors = [e for e in ui.errors if "400" not in e]
    ui.assert_clean()


def test_app_window_opens_files_in_place(desktop):
    ui, page = desktop, desktop.page
    page.add_init_script(FAKE_HOST)
    ui.open(query="&bundle")
    row = first_file_row(ui)
    expect(row.locator("a.f-dl")).to_have_count(0)
    row.get_by_role("button", name="開啟").click()
    row.get_by_role("button", name="資料夾").click()
    sent = page.evaluate("window.__sent")
    opened = [m for m in sent if m.startswith("shell:open:")]
    revealed = [m for m in sent if m.startswith("shell:reveal:")]
    assert len(opened) == 1 and len(revealed) == 1
    assert opened[0].startswith("shell:open:C:\\輕小說 EPUB 匯流站\\data\\library\\繁體\\")
    assert opened[0].endswith(".epub") and "/" not in opened[0]
    assert revealed[0][len("shell:reveal:"):] == opened[0][len("shell:open:"):]
    ui.assert_clean()


def test_app_window_picks_a_folder(desktop):
    ui, page = desktop, desktop.page
    page.add_init_script(FAKE_HOST)
    ui.open(query="&bundle")
    page.locator("#btn-settings").click()
    expect(page.locator("#library-input")).to_be_hidden()
    questions = []
    page.on("dialog", lambda d: (questions.append(d.message), d.accept()))
    page.locator("#btn-library-pick").click()
    expect(page.locator("#library-dir")).to_have_text("D:\\輕小說", timeout=10000)
    assert "D:\\輕小說" in questions[0]
    assert "shell:pickFolder" in page.evaluate("window.__sent")
    ui.assert_clean()


def test_unavailable_library_warns_and_keeps_files_closed(desktop):
    ui, page = desktop, desktop.page
    page.add_init_script(FAKE_HOST)
    ui.open(query="&bundle&away")
    expect(page.locator("#library-banner")).to_be_visible()
    expect(page.locator("#library-banner")).to_contain_text("無法使用")
    row = first_file_row(ui)
    row.get_by_role("button", name="開啟").click()
    expect(page.locator("#toasts")).to_contain_text("書庫位置無法使用")
    assert not [m for m in page.evaluate("window.__sent") if m.startswith("shell:open:")]
    ui.assert_clean()
