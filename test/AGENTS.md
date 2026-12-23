# test/

- Dart tests follow `lib/` components (`test/<component>/<file>_test.dart`); some files are covered by scenario tests instead (for example `epub/epub_test.dart` for `lib/epub/`). Run one with `scripts/dart.sh test test/<file>`; `check.sh` runs them all without network, as the caller's uid (tests that rely on file permissions fail as root).
- `support/`: shared helpers. `dartProgram` compiles fake engines and jobs that run on both platforms; no shell scripts in tests. `permissionTestSkip` skips permission-bit tests as root.
- `jobs/job_test.dart` runs `bin/job.dart` against a stand-in engine.
- `browser/`: Playwright (pytest) tests of `web/` on mock data (`index.html?mock`), run by `scripts/test-web.sh` in a pinned image (about 4 minutes).
  - Each case runs in dark and light mode at 1440x900 (`desktop` fixture); cases using the `phone` fixture run at 390x844.
  - Any page or console error fails the case at teardown. Allow an expected one with `ui.allow_errors("<substring>")`.
  - Wait with `ui.wait_idle()` (every fetch answered) or `expect(...)`, not fixed delays; a fixed wait only where a test asserts that nothing happens, with a comment.
  - `test-web.sh` fails when the image tag's version differs from `playwright==` in `browser/requirements.txt`; change both together.
