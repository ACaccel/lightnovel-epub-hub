from conftest import Ui
from playwright.sync_api import expect

ADD_JOB = """async (n) => {
  for (let i = 0; i < n; i++) {
    await fetch('/api/jobs', { method: 'POST', body: JSON.stringify({
      source: 'bilinovel', bookId: 1001, volumes: ['第1卷'], merge: false, traditional: true }) });
  }
}"""


def add_jobs(ui: Ui, n: int) -> None:
    """Queues [n] jobs and opens the downloads tab; the list shows them at its
    next poll (up to 10 s while it had nothing active)."""
    ui.open("search")
    ui.page.evaluate(ADD_JOB, n)
    ui.page.click('a[data-tab="jobs"]')


def test_pause_and_resume_one_job(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    # A mock job lasts a few seconds and the list can be that stale, so the
    # running job may be the second by the time it is paused: a third one
    # leaves a job to take its turn either way.
    add_jobs(ui, 3)
    running = page.locator("#view-jobs li.running")
    expect(running).to_have_count(1, timeout=15000)
    running.locator(".js-pause").click()
    paused = page.locator("#view-jobs li.paused")
    expect(paused).to_have_count(1)
    expect(paused).to_contain_text("已暫停")
    # The other job takes its turn.
    expect(running).to_have_count(1, timeout=5000)
    paused.locator(".js-resume").click()
    expect(paused).to_have_count(0)


def test_pause_and_resume_all(desktop: Ui) -> None:
    ui, page = desktop, desktop.page
    add_jobs(ui, 2)
    expect(page.locator("#view-jobs li.running")).to_have_count(1, timeout=15000)
    page.get_by_role("button", name="全部暫停").click()
    expect(page.locator(".queue-paused")).to_be_visible()
    expect(page.locator("#view-jobs li.running")).to_have_count(0)
    # Nothing starts while the queue is paused; no event marks that, so the
    # check waits longer than the mock's 1.5 s queue delay.
    page.wait_for_timeout(2000)
    expect(page.locator("#view-jobs li.running")).to_have_count(0)
    page.get_by_role("button", name="全部繼續").click()
    expect(page.locator(".queue-paused")).to_have_count(0)
    expect(page.locator("#view-jobs li.running")).to_have_count(1, timeout=5000)
