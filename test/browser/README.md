# Browser tests

Playwright (pytest) tests for the static web UI in `web/`. They load
`index.html?mock`, which runs the UI against `web/dev/mock.js`, so they need no
server build and no network.

Covered, in dark and light, at 1440x900 and 390x844 where noted:

- Library cover grid: opening a book keeps every cover's width and vertical
  position, keeps the grid width at 1440 (content only shifts left), and Back
  restores positions.
- The opened cover gets `current`; the panel's `.panel-files` card shows at
  most 3 rows and a "顯示其餘" button that reveals the rest.
- Tile checkbox selects files without navigating; list view expands a book and
  its file checkboxes update the selection bar.
- Phone: the panel is full screen and closing returns to the library.
- Search, jobs and follows tabs render; every case fails on page or console errors.
- Jobs: pausing and resuming one job and the whole queue.
- Source health: the warning banner appears for a failing source and stays dismissed.
- Import and export: the export link, the import summary, applying, refusing a wrong file,
  and the OPDS address in settings.
- App update and app window (`&bundle`, `&update`): download then restart, the read-only
  fallback, the one-time "updated" notice, and the window settings.
- Windows build: the bundle's library move by typed path, relative paths refused, files
  opened in place, folder picker, and an unavailable library.
- Links from server data allow only http(s); polling stops while the tab is hidden;
  error toasts stay until closed; a missing `dev/mock.js` does not blank the page;
  the mock answers every API route the UI calls during a walkthrough (no 404).

## Run

```bash
scripts/test-web.sh
```

Needs only Docker. The script runs the pinned
`mcr.microsoft.com/playwright/python` image, installs `requirements.txt` inside
the container, serves `web/` read-only and exits non-zero on failure (about 25 s).
Keep the image tag and the `playwright` pin in `requirements.txt` in sync.
