import re

import pytest
from playwright.sync_api import expect

BOOK = "魔法禁書目錄"  # two 繁體 files, one 简体 file
BIG = "為美好的世界獻上祝福！"  # five files: the panel folds them


def same_layout(before, after, *, allow_x_shift):
    assert [b["key"] for b in before] == [a["key"] for a in after]
    for b, a in zip(before, after):
        assert a["w"] == pytest.approx(b["w"], abs=0.5), b["key"]
        assert a["y"] == pytest.approx(b["y"], abs=0.5), b["key"]
        if not allow_x_shift:
            assert a["x"] == pytest.approx(b["x"], abs=0.5), b["key"]


def test_desktop_open_keeps_covers_and_back_restores(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    assert len(ui.settled_boxes()) >= 8
    before = ui.settled_boxes()
    grid_w = ui.grid_width()

    ui.open_book(BOOK)
    expect(ui.tile(BOOK)).to_have_class(re.compile(r"\bcurrent\b"))
    opened = ui.settled_boxes()
    same_layout(before, opened, allow_x_shift=True)
    # Content only shifts left.
    assert all(o["x"] <= b["x"] + 0.5 for b, o in zip(before, opened))
    assert ui.grid_width() == pytest.approx(grid_w, abs=0.5)

    page.go_back()
    page.wait_for_selector("#panel", state="hidden")
    same_layout(before, ui.settled_boxes(), allow_x_shift=False)
    assert ui.grid_width() == pytest.approx(grid_w, abs=0.5)
    expect(page.locator(".lib.tile.current")).to_have_count(0)
    ui.assert_clean()


def test_panel_files_card_and_fold(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    ui.open_book(BIG)
    expect(ui.tile(BIG)).to_have_class(re.compile(r"\bcurrent\b"))
    rows = page.locator("#panel .panel-files .file")
    expect(rows).to_have_count(3)
    more = page.locator("#panel .panel-files .more-files")
    expect(more).to_have_text("顯示其餘 2 個檔案")
    more.click()
    expect(rows).to_have_count(5)
    expect(more).to_have_count(0)
    ui.assert_clean()


def test_panel_without_fold(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    ui.open_book(BOOK)
    expect(page.locator("#panel .panel-files .file")).to_have_count(3)
    expect(page.locator("#panel .panel-files .more-files")).to_have_count(0)
    ui.assert_clean()


def test_tile_checkbox_selects_without_navigating(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    hash_before = page.evaluate("location.hash")
    ui.tile(BOOK).locator("input[type=checkbox]").check()
    expect(page.locator(".sel-bar .sel-count")).to_contain_text("已選 2 個檔案")
    assert page.evaluate("location.hash") == hash_before
    expect(page.locator("#panel")).to_be_hidden()
    ui.assert_clean()


def test_list_view_expand_and_select(desktop):
    ui, page = desktop, desktop.page
    ui.open(view="list")
    expect(page.locator(".lib.tile")).to_have_count(0)
    book = page.locator("details.lib", has_text=BOOK).first
    book.locator("summary").locator(".lib-size").click()
    expect(book).to_have_attribute("open", "")
    files = book.locator(".file")
    expect(files).to_have_count(2)
    files.nth(0).locator("input[type=checkbox]").check()
    expect(page.locator(".sel-bar .sel-count")).to_contain_text("已選 1 個檔案")
    files.nth(1).locator("input[type=checkbox]").check()
    expect(page.locator(".sel-bar .sel-count")).to_contain_text("已選 2 個檔案")
    ui.assert_clean()


def test_phone_panel_is_full_screen_and_closes(phone):
    ui, page = phone, phone.page
    ui.open()
    ui.open_book(BOOK)
    box = page.locator("#panel").bounding_box()
    assert box["x"] == pytest.approx(0, abs=1)
    assert box["width"] == pytest.approx(390, abs=1)
    assert box["height"] >= 844 - 1
    page.locator("#panel [aria-label='關閉書籍面板']").click()
    page.wait_for_selector("#panel", state="hidden")
    assert page.evaluate("location.hash") == "#/library"
    expect(page.locator(".lib.tile").first).to_be_visible()
    ui.assert_clean()


def test_phone_cover_layout_stable(phone):
    ui, page = phone, phone.page
    ui.open()
    before = ui.settled_boxes()
    ui.open_book(BOOK)
    page.go_back()
    page.wait_for_selector("#panel", state="hidden")
    same_layout(before, ui.settled_boxes(), allow_x_shift=False)
    ui.assert_clean()


def test_delete_asks_in_the_page(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    ui.open_book(BOOK)
    rows = page.locator("#panel .file")
    before = rows.count()
    rows.first.get_by_role("button", name="刪除").click()
    ui.confirm("刪除", accept=False)
    expect(rows).to_have_count(before)

    rows.first.get_by_role("button", name="刪除").click()
    expect(page.locator("#btn-confirm-ok")).to_have_text("刪除")
    ui.confirm("刪除")
    expect(rows).not_to_have_count(before)
    ui.assert_clean()


def test_edition_chip_marks_mixed_editions(desktop):
    ui = desktop
    ui.open()
    mixed = ui.tile(BOOK).locator(".tile-ed")
    expect(mixed).to_have_text("台版+")
    expect(mixed).to_have_attribute(
        "title", "譯本不一：台版 1 個檔案、網譯 1 個檔案；其中 1 個檔案的譯本是推定"
    )
    single = ui.tile("關於我轉生變成史萊姆這檔事").locator(".tile-ed")
    expect(single).to_have_text("台版")
    expect(single).to_have_attribute("title", "所有檔案的譯本")
    ui.assert_clean()


def test_inferred_edition_is_marked_on_the_file(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    ui.open_book(BOOK)
    chip = page.locator(".panel-files .chip.inferred")
    expect(chip).to_have_count(1)
    expect(chip).to_have_text("網譯")
    expect(chip).to_have_attribute("title", re.compile(r"^推定："))
    ui.assert_clean()


def test_inferred_edition_is_marked_on_a_probed_volume(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    page.evaluate("location.hash = '#/book/bilinovel/1000'")
    page.click(".seg button[data-src='wenku8']")
    # Mock probes finish one volume every 1.5 s; wenku8's 網譯 ones are
    # inferred from a translator credit, unlike those copied from other volumes.
    chip = page.locator('.vols .chip.inferred[title^="推定："]').first
    expect(chip).to_be_visible(timeout=15000)
    expect(chip).to_have_text("網譯")
    ui.assert_clean()
