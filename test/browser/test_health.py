from conftest import BASE, Ui
from playwright.sync_api import Page, expect


def wait_for_status(page: Page) -> None:
    """Waits until the first status answer is drawn; the health banner is
    drawn from the same answer."""
    expect(page.locator("#index-line")).to_contain_text("首次建立書目")


def test_no_warning_while_sources_work(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    ui.open()
    wait_for_status(page)
    expect(page.locator("#health-banner")).to_be_hidden()


def test_a_failing_source_shows_a_warning_until_dismissed(desktop: Ui) -> None:
    page = desktop.page
    page.goto(f"{BASE}/index.html?mock&down=wenku8#/library")
    banner = page.locator("#health-banner")
    expect(banner).to_be_visible()
    expect(banner).to_contain_text("輕小說文庫目前可能無法使用")
    expect(banner).to_contain_text("HTTP 503")
    expect(banner).not_to_contain_text("嗶哩輕小說")

    banner.get_by_role("button", name="關閉提示").click()
    expect(banner).to_be_hidden()
    page.reload()
    wait_for_status(page)
    expect(banner).to_be_hidden()
