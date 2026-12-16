# packaging/windows/

The Windows zip: `scripts/build-windows.ps1` builds it from here. `app/` is the C# WebView2 app window, which starts `bin\server.exe --shell`.

- Build in a Windows VM or in CI (job `windows`), never on the Linux host.
- `scripts/test-windows-update.ps1` runs the updater's swap and rollback against fabricated folders (CI job `windows`, or the test VM).
- `app/Updater.cs` of an installed release applies every later release: keep the `--apply-update` arguments, the ready event and the `VERSION` file compatible across versions. A fix to the updater reaches users one release late.
- `README.txt` ships in the zip for end users, in Traditional Chinese.
