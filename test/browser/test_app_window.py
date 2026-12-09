from playwright.sync_api import expect

from conftest import BASE

# Stands in for WebView2's window.chrome.webview: records what the page posts
# and answers shell:get the way the Windows app does.
FAKE_HOST = """
(() => {
  const listeners = [];
  const sent = [];
  let closeExits = false;
  let startAtLogin = false;
  window.__sent = sent;
  window.chrome = window.chrome || {};
  window.chrome.webview = {
    addEventListener: (type, fn) => { if (type === 'message') listeners.push(fn); },
    postMessage: (msg) => {
      sent.push(msg);
      if (msg.startsWith('shell:closeExits:')) closeExits = msg.endsWith('1');
      if (msg.startsWith('shell:startAtLogin:')) startAtLogin = msg.endsWith('1');
      const data = { shell: { closeExits, startAtLogin } };
      setTimeout(() => listeners.forEach((fn) => fn({ data })), 0);
    },
  };
})();
"""


def test_window_section_is_hidden_in_a_browser(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    page.locator("#btn-settings").click()
    expect(page.locator("#dlg-settings")).to_be_visible()
    expect(page.locator("#app-window")).to_be_hidden()
    ui.assert_clean()


def test_app_window_toggles_close_behavior(desktop):
    ui, page = desktop, desktop.page
    page.add_init_script(FAKE_HOST)
    ui.open()
    page.locator("#btn-settings").click()
    section = page.locator("#app-window")
    expect(section).to_be_visible()
    box = page.locator("#set-close-to-tray")
    expect(box).to_be_checked()

    section.get_by_text("關閉視窗時縮到通知區域").click()
    expect(box).not_to_be_checked()
    assert page.evaluate("window.__sent") == ["shell:get", "shell:closeExits:1"]

    section.get_by_text("關閉視窗時縮到通知區域").click()
    expect(box).to_be_checked()
    assert page.evaluate("window.__sent")[-1] == "shell:closeExits:0"
    ui.assert_clean()


def test_app_window_toggles_start_at_login(desktop):
    ui, page = desktop, desktop.page
    page.add_init_script(FAKE_HOST)
    ui.open()
    page.locator("#btn-settings").click()
    box = page.locator("#set-start-at-login")
    expect(box).to_be_visible()
    expect(box).not_to_be_checked()

    page.get_by_text("登入 Windows 時自動啟動").click()
    expect(box).to_be_checked()
    assert page.evaluate("window.__sent")[-1] == "shell:startAtLogin:1"

    page.get_by_text("登入 Windows 時自動啟動").click()
    expect(box).not_to_be_checked()
    assert page.evaluate("window.__sent")[-1] == "shell:startAtLogin:0"
    ui.assert_clean()
