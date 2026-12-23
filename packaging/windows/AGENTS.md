# packaging/windows/

The Windows zip: `scripts/build-windows.ps1` builds it from here. `app/` is the C# WebView2 app window, which starts `bin\server.exe --shell`.

- Build and check in a Windows VM or in CI with `scripts/check-windows.ps1` (build, `dart test`, offline smoke test, updater test), the CI job's entry point; never on the Linux host.
- `scripts/test-windows-update.ps1` runs the updater's swap and rollback against fabricated folders (CI job `windows`, or the test VM).
- `app/Updater.cs` of an installed release applies every later release: keep the `--apply-update` arguments, the ready event and the `VERSION` file compatible across versions. A fix to the updater reaches users one release late.
- `README.txt` (Traditional Chinese) and `README.zh-CN.txt` (its Simplified translation, UI labels as the 简体 UI shows them) ship in the zip for end users; change both together.
- The zip leaves out `web\dev\` (mock data), like the image.
