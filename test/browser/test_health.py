from playwright.sync_api import expect

from conftest import BASE


def test_no_warning_while_sources_work(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    page.wait_for_function("() => document.querySelector('#badge-jobs') !== null")
    page.wait_for_timeout(800)
    expect(page.locator("#health-banner")).to_be_hidden()
    ui.assert_clean()


def test_a_failing_source_shows_a_warning_until_dismissed(desktop):
    ui, page = desktop, desktop.page
    page.goto(f"{BASE}/index.html?mock&down=wenku8#/library")
    banner = page.locator("#health-banner")
    expect(banner).to_be_visible()
    expect(banner).to_contain_text("輕小說文庫目前可能無法使用")
    expect(banner).to_contain_text("HTTP 503")
    expect(banner).not_to_contain_text("嗶哩輕小說")

    banner.get_by_role("button", name="關閉提示").click()
    expect(banner).to_be_hidden()
    page.reload()
    page.wait_for_timeout(800)
    expect(banner).to_be_hidden()
    ui.assert_clean()
