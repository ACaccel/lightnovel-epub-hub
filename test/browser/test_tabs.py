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


def test_first_indexing_is_explained(desktop):
    """While a source builds its catalog for the first time (the mock's
    state), the status line and the search view say why results are missing."""
    ui, page = desktop, desktop.page
    ui.open("search")
    expect(page.locator("#index-line")).to_contain_text("首次建立書目")
    expect(page.locator("#view-search .indexing-note")).to_contain_text("搜尋結果不完整")
    ui.assert_clean()
