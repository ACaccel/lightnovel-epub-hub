# Web UI (`web/`)

Static UI in plain JS, no build step. `app.js` is loaded as a module. The whole folder is served and shipped as is, so these notes live outside it.

- Lint: Biome (`biome.json`), run by `scripts/check.sh`. `web/vendor/` (opencc-js, MIT, for the 简体 UI) is not linted or edited.
- `web/dev/mock.js` serves mock data when the page is opened with `?mock`: `python3 -m http.server 8765 -d web`, then `http://127.0.0.1:8765/index.html?mock`. Every API call the UI makes needs a mock response; the browser tests fail on a 404.
- The Content-Security-Policy (`lib/web/static_files.dart`) allows same-origin scripts, styles and requests only: no inline scripts, event-handler attributes or `style` attributes. Set styles through CSSOM.
- The book panel never reflows the page (`body.has-panel` in `web/app.css`).
- UI text is written in Traditional Chinese; the 简体 UI converts it in the browser.
