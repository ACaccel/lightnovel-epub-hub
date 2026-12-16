# test/

- Dart tests mirror `lib/` (`test/<component>/<file>_test.dart`).
- `support/`: shared helpers. `dartProgram` compiles fake engines and jobs that run on both platforms; no shell scripts in tests.
- `jobs/job_test.dart` runs `bin/job.dart` against a stand-in engine.
- `browser/`: Playwright (pytest) tests of `web/` on mock data (`index.html?mock`), run by `scripts/test-web.sh` in a pinned image (about 4 minutes). Each case runs in dark and light mode at 1440x900; marked cases also at 390x844. Any page or console error fails the case. Keep the image tag in `scripts/test-web.sh` and the `playwright` version in `browser/requirements.txt` equal.
