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


def test_engine_updates_are_listed_per_engine(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    ui.open()
    wait_for_status(page)
    expect(page.locator("#banner")).to_be_hidden()

    ui.open(query="&behind=wenku8")
    banner = page.locator("#banner")
    expect(banner).to_contain_text("mojimoon/wenku8 有新版本 e4f5a6b（目前 a1b2c3d）")
    expect(banner).to_contain_text("scripts/update.sh wenku8 e4f5a6b")
    expect(banner).not_to_contain_text("bili_novel_packer")

    banner.get_by_role("button", name="關閉提示").click()
    expect(banner).to_be_hidden()
    # Another engine falling behind brings the notice back.
    ui.open(query="&behind=wenku8,bilinovel")
    expect(banner).to_contain_text("scripts/update.sh bilinovel 1.4.3")
    expect(banner).to_contain_text("scripts/update.sh wenku8 e4f5a6b")


def test_simplified_ui_uses_mainland_terms(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    page.add_init_script("try { localStorage.setItem('lang', 'cn') } catch (e) {}")
    ui.open()
    expect(page.locator("#dlg-settings h2").first).to_have_text("默认选项")
    expect(page.locator("#lang-seg")).to_have_attribute("aria-label", "界面文本")
    expect(page.locator("body")).not_to_contain_text("缺省")
