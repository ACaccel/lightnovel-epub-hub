# Web UI (`web/`)

Static UI in plain JS, no build step. `app.js` is loaded as a module. The folder is served and shipped as is, except `web/dev/`, which the image and the Windows zip leave out; so these notes live outside it.

- Lint: Biome (`biome.json`), run by `scripts/check.sh`. `web/vendor/` (opencc-js, MIT, with Apache-2.0 dictionaries, for the 简体 UI) is not linted or edited.
- `web/dev/mock.js` serves mock data when the page is opened with `?mock`: `python3 -m http.server 8765 -d web`, then `http://127.0.0.1:8765/index.html?mock`. Every API call the UI makes needs a mock response; the browser tests fail on any page or console error, a 404 included.
- The Content-Security-Policy (`lib/web/static_files.dart`; reason in docs/architecture.md, 限制) forbids inline scripts, event-handler attributes and `style` attributes. Set styles through CSSOM.
- The book panel never reflows the page (`body.has-panel` in `web/app.css`; reason in docs/architecture.md, 限制).
- UI text is written in Traditional Chinese; the 简体 UI converts it in the browser.
