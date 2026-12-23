# Runs the Windows checks, in the order the CI windows job runs them: builds
# the portable folder and zip (scripts\build-windows.ps1), runs dart test with
# the bundled OpenCC, the offline smoke test of the built folder, and the
# updater's swap and rollback test (scripts\test-windows-update.ps1). Run on
# Windows from the repository root with the tools build-windows.ps1 lists:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-windows.ps1
# -Version: passed on to build-windows.ps1 (CI passes a release tag's version).
param(
  [string]$Version = ''
)
$ErrorActionPreference = 'Stop'

function Invoke-Checked([string]$File, [string[]]$Arguments) {
  & $File @Arguments
  if ($LASTEXITCODE -ne 0) { throw "$File $($Arguments -join ' ') exited with $LASTEXITCODE" }
}

function Invoke-Script([string]$Name, [string[]]$Arguments = @()) {
  Invoke-Checked powershell (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot $Name)) + $Arguments)
}

$Root = (Resolve-Path "$PSScriptRoot\..").Path
$Out = Join-Path $Root 'dist\lightnovel-epub-hub'

Push-Location $Root
try {
  Write-Host '== Build the portable folder and zip'
  # Windows PowerShell drops an empty argument, so -Version goes only with a
  # value.
  Invoke-Script 'build-windows.ps1' $(if ($Version) { @('-Version', $Version) } else { @() })

  Write-Host '== Dart tests'
  $env:OPENCC_BIN = Join-Path $Out 'opencc\bin\opencc.exe'
  Invoke-Checked dart @('test')

  # Offline: hosted runner addresses are likely blocked by the sites'
  # anti-bot checks, as on Linux.
  Write-Host '== Offline smoke test of the built folder'
  Invoke-Checked (Join-Path $Out 'bin\smoke.exe') @('--offline')

  # A release's updater installs every later release, so its swap and
  # rollback run against fabricated folders before it ships.
  Write-Host '== Update swap and rollback'
  Invoke-Script 'test-windows-update.ps1'

  Write-Host 'All Windows checks passed.'
}
finally {
  Pop-Location
}
