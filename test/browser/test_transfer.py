from playwright.sync_api import expect


def open_settings(page):
    page.locator("#btn-settings").click()
    expect(page.locator("#dlg-settings")).to_be_visible()
    expect(page.locator("#export-size")).to_contain_text("個檔案")


def upload(page, name):
    page.locator("#import-file").set_input_files(
        {"name": name, "mimeType": "application/zip", "buffer": b"PK"}
    )


def test_export_link_follows_the_library_switch(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    open_settings(page)
    link = page.locator("#btn-export")
    expect(link).to_have_attribute("href", "/api/export")
    page.locator("#export-files").check()
    expect(link).to_have_attribute("href", "/api/export?files=1")
    ui.assert_clean()


def test_import_shows_a_summary_before_applying(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    open_settings(page)
    upload(page, "export.zip")
    dlg = page.locator("#dlg-import")
    expect(dlg).to_be_visible()
    expect(page.locator("#import-rows tr")).to_have_count(4)
    expect(page.locator("#import-rows tr").first).to_contain_text("12")
    expect(page.locator("#import-notes")).to_contain_text("已經存在")

    # Cancelling drops the upload; nothing waits for review afterwards.
    page.locator("#btn-import-cancel").click()
    expect(dlg).to_be_hidden()
    # The mock answers after a random delay; let the cancel land first.
    page.wait_for_timeout(500)
    open_settings(page)
    expect(page.locator("#import-pending")).to_be_hidden()
    ui.assert_clean()


def test_applying_an_import_reports_it(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    open_settings(page)
    upload(page, "export.zip")
    page.locator("#btn-import-apply").click()
    expect(page.locator(".toast", has_text="已匯入")).to_be_visible()
    ui.assert_clean()


def test_a_wrong_file_is_refused(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    open_settings(page)
    upload(page, "notes.txt")
    expect(page.locator(".toast.error")).to_contain_text("不是匯出的 ZIP")
    expect(page.locator("#dlg-import")).to_be_hidden()
    ui.assert_clean()


def test_settings_show_the_opds_address(desktop):
    ui, page = desktop, desktop.page
    ui.open()
    open_settings(page)
    expect(page.locator("#opds-url")).to_have_text("http://127.0.0.1:8765/opds/tw")
    expect(page.locator("#opds-lan")).to_be_hidden()
    ui.assert_clean()


def test_settings_show_the_read_only_port(desktop):
    ui, page = desktop, desktop.page
    ui.open(query="&readerport")
    open_settings(page)
    expect(page.locator("#opds-lan-url")).to_have_text("http://主機位址:8446/opds/tw")
    # Nothing to copy until the deployment states the server's address.
    expect(page.locator("#btn-opds-lan-copy")).to_be_hidden()
    ui.assert_clean()


def test_settings_copy_the_read_only_address(desktop):
    ui, page = desktop, desktop.page
    page.context.grant_permissions(["clipboard-read", "clipboard-write"])
    ui.open(query="&readerurl")
    open_settings(page)
    expect(page.locator("#opds-lan-url")).to_have_text("http://192.168.1.10:8446/opds/tw")
    page.locator("#btn-opds-lan-copy").click()
    expect(page.locator(".toast")).to_contain_text("已複製")
    assert page.evaluate("navigator.clipboard.readText()") == "http://192.168.1.10:8446/opds/tw"
    ui.assert_clean()
