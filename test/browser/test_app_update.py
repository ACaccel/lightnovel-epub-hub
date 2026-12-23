from conftest import Ui
from playwright.sync_api import Locator, expect


def open_update(ui: Ui, query: str) -> Locator:
    ui.open("library", query=f"&bundle&update{query}")
    banner = ui.page.locator("#update-banner")
    expect(banner).to_contain_text("v0.2.0", timeout=12000)
    banner.get_by_role("button", name="查看並更新").click()
    dlg = ui.page.locator("#dlg-update")
    expect(dlg).to_be_visible()
    return dlg


def test_download_then_restart(desktop: Ui) -> None:
    ui = desktop
    dlg = open_update(ui, "")
    expect(dlg.locator("#update-title")).to_have_text("更新到 v0.2.0")
    expect(dlg.locator("#update-notes")).to_contain_text("一鍵更新")
    go = dlg.locator("#btn-update-go")
    expect(go).to_have_text("下載更新")
    go.click()
    expect(dlg.locator("#update-msg")).to_contain_text("下載中")
    expect(go).to_have_text("重新啟動並更新", timeout=5000)
    expect(dlg.locator("#update-msg")).to_contain_text("暫停下載")
    go.click()
    expect(dlg.locator("#update-msg")).to_contain_text("程式會自動重新開啟")
    expect(go).to_be_hidden()


def test_read_only_folder_offers_the_download_page(desktop: Ui) -> None:
    ui = desktop
    dlg = open_update(ui, "&readonly")
    expect(dlg.locator("#btn-update-go")).to_be_hidden()
    expect(dlg.locator("#update-msg")).to_contain_text("Program Files")
    expect(dlg.locator("#update-page")).to_have_attribute("href", "https://github.com/ACaccel/lightnovel-epub-hub/releases/tag/v0.2.0")


def test_settings_show_the_version_only_in_the_app_window(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    ui.open("library", query="&bundle")
    page.locator("#btn-settings").click()
    expect(page.locator("#dlg-settings")).to_be_visible()
    expect(page.locator("#app-update-sec")).to_be_hidden()
    page.goto("about:blank")

    ui.open("library", query="&bundle&update")
    page.locator("#btn-settings").click()
    sec = page.locator("#app-update-sec")
    expect(sec).to_be_visible()
    expect(sec.locator("#app-version")).to_have_text("v0.1.0")
    expect(sec.locator("#set-app-auto")).to_be_checked()
    sec.locator("#set-app-auto").uncheck()
    expect(page.locator("#toasts")).to_contain_text("已儲存")


def test_a_finished_update_is_announced_once(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    ui.open("library", query="&bundle&update&updated")
    expect(page.locator("#toasts")).to_contain_text("已更新到 v0.1.0")
