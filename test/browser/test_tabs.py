import pytest
from playwright.sync_api import expect


@pytest.mark.parametrize("tab", ["search", "jobs", "follows"])
def test_tab_renders(desktop, tab):
    ui, page = desktop, desktop.page
    ui.open(tab)
    expect(page.locator(f"#view-{tab}")).to_be_visible()
    page.wait_for_function(
        "t => document.querySelector('#view-' + t).textContent.trim().length > 0", arg=tab
    )
    ui.assert_clean()
