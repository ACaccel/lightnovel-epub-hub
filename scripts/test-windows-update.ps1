# Tests the app window's updater (packaging/windows/app/Updater.cs) on
# fabricated program folders: a swap the new version confirms, and the
# rollbacks: the new version exits without confirming, never confirms, has no
# database backup to return to, or cannot be read at all. The built exe runs as
# the updater with the argument layout every release must keep; a small stub
# stands in for the old and the new program. Run on Windows from the
# repository root after scripts\build-windows.ps1 (the CI windows job does):
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\test-windows-update.ps1
# -App: the app window exe to test as the updater.
param(
  [string]$App = 'dist\lightnovel-epub-hub\lightnovel-epub-hub.exe'
)
$ErrorActionPreference = 'Stop'
$App = (Resolve-Path $App).Path

# Started by the updater as the old or the new program. It records its
# version and arguments in data\stub.log, then does what stub-mode.txt beside
# it says: 'signal' sets the event a new version sets once its server is
# ready; 'exit' quits without it, like a version that fails to start; 'hang'
# stays without it, like a version whose server never answers.
# C# 5: Add-Type compiles with the .NET Framework's own compiler.
$StubSource = @'
using System;
using System.IO;
using System.Threading;

public static class Stub
{
    public static int Main(string[] args)
    {
        var dir = AppDomain.CurrentDomain.BaseDirectory;
        var version = File.ReadAllText(Path.Combine(dir, "VERSION")).Trim();
        var mode = File.ReadAllText(Path.Combine(dir, "stub-mode.txt")).Trim();
        var line = (version + " " + string.Join(" ", args)).Trim();
        File.AppendAllText(Path.Combine(dir, "data", "stub.log"), line + Environment.NewLine);
        if (args.Length == 0 && mode == "signal")
        {
            using (var updated = EventWaitHandle.OpenExisting(@"Local\lightnovel-epub-hub-updated"))
            {
                updated.Set();
            }
        }
        if (args.Length == 0 && mode == "hang") Thread.Sleep(TimeSpan.FromMinutes(10));
        return mode == "exit" ? 3 : 0;
    }
}
'@

# A space and Chinese characters (built from code points, since Windows
# PowerShell reads this file in the system code page) in every path, as in
# real installs.
$Work = Join-Path ([IO.Path]::GetTempPath()) ('update test ' + [char]0x66F4 + [char]0x65B0 + ' ' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $Work | Out-Null
$Stub = Join-Path $Work 'stub.exe'
Add-Type -TypeDefinition $StubSource -OutputAssembly $Stub -OutputType ConsoleApplication

$Failures = New-Object 'Collections.Generic.List[string]'

function Test-That([bool]$Ok, [string]$What) {
  if ($Ok) {
    Write-Host "ok   $What"
  } else {
    Write-Host "FAIL $What"
    $Failures.Add($What)
  }
}

function Write-Text([string]$Path, [string]$Text) {
  New-Item -ItemType Directory -Force (Split-Path $Path -Parent) | Out-Null
  [IO.File]::WriteAllText($Path, $Text)
}

function Read-Text([string]$Path) {
  if (Test-Path -LiteralPath $Path) { return [IO.File]::ReadAllText($Path).Trim() }
  return $null
}

function Read-Lines([string]$Path) {
  if (Test-Path -LiteralPath $Path) { return @([IO.File]::ReadAllLines($Path)) }
  return @()
}

function New-Bundle([string]$Dir, [string]$Version, [string]$Mode) {
  New-Item -ItemType Directory -Force $Dir | Out-Null
  Copy-Item $Stub (Join-Path $Dir 'lightnovel-epub-hub.exe')
  Write-Text (Join-Path $Dir 'VERSION') $Version
  Write-Text (Join-Path $Dir 'stub-mode.txt') $Mode
  Write-Text (Join-Path $Dir 'bin\server.exe') "server $Version"
  Write-Text (Join-Path $Dir 'web\index.html') "web $Version"
}

# A 0.1.0 folder with a staged 0.2.0 and the database backup, as the server
# leaves them before printing update-ready.
function New-Case([string]$Name, [string]$Mode) {
  $root = Join-Path $Work $Name
  New-Bundle $root '0.1.0' 'old'
  Write-Text (Join-Path $root 'old-only.txt') 'old'
  $data = Join-Path $root 'data'
  Write-Text (Join-Path $data 'app.db') 'database after the update'
  Write-Text (Join-Path $data 'app.db-wal') 'journal of the new version'
  Write-Text (Join-Path $data 'app.db-shm') 'journal index of the new version'
  Write-Text (Join-Path $data 'update\app.db.bak') 'database before the update'
  Write-Text (Join-Path $data 'library\book.epub') 'book'
  $staged = Join-Path $data 'update\staged\lightnovel-epub-hub'
  New-Bundle $staged '0.2.0' $Mode
  Write-Text (Join-Path $staged 'new-only.txt') 'new'
  # As Updater.Prepare does: the updater runs from a copy in data\update.
  $updater = Join-Path $data 'update\updater\lightnovel-epub-hub.exe'
  New-Item -ItemType Directory -Force (Split-Path $updater -Parent) | Out-Null
  Copy-Item $App $updater
  return @{ Root = $root; Data = $data; Staged = $staged; Updater = $updater }
}

# Runs the updater as the window starts it:
# --apply-update <root> <data> <staged> <pid> <from> <to>
function Invoke-Updater($Case) {
  # An ended process stands for the window that hands over and quits.
  $window = Start-Process cmd.exe -ArgumentList '/c', 'exit' -WindowStyle Hidden -PassThru
  $window.WaitForExit()
  $arguments = '--apply-update "{0}" "{1}" "{2}" {3} 0.1.0 0.2.0' -f $Case.Root, $Case.Data, $Case.Staged, $window.Id
  $info = New-Object Diagnostics.ProcessStartInfo $Case.Updater, $arguments
  $info.UseShellExecute = $false
  $info.WorkingDirectory = Split-Path $Case.Updater -Parent
  $process = [Diagnostics.Process]::Start($info)
  if (-not $process.WaitForExit(240000)) {
    $process.Kill()
    throw 'the updater did not finish within 4 minutes'
  }
  return $process.ExitCode
}

# The rolled-back version is started last, without waiting for it.
function Wait-Lines([string]$Path, [int]$Count) {
  for ($i = 0; $i -lt 100 -and (Read-Lines $Path).Count -lt $Count; $i++) { Start-Sleep -Milliseconds 100 }
  return Read-Lines $Path
}

function Test-Log([string]$Log, [string[]]$Expected, [string]$Case) {
  foreach ($text in $Expected) {
    Test-That ($Log.Contains($text)) "${Case}: update.log has '$text'"
  }
}

Write-Host "Updater: $App"
Write-Host "Folders: $Work"

$c = New-Case 'swap' 'signal'
$code = Invoke-Updater $c
$log = [string](Read-Text (Join-Path $c.Data 'logs\update.log'))
Test-That ($code -eq 0) "swap: updater exits with 0 (got $code)"
Test-That ((Read-Text (Join-Path $c.Root 'VERSION')) -eq '0.2.0') 'swap: VERSION is the new one'
Test-That ((Read-Text (Join-Path $c.Root 'bin\server.exe')) -eq 'server 0.2.0') 'swap: bin\ is the new one'
Test-That ((Read-Text (Join-Path $c.Root 'web\index.html')) -eq 'web 0.2.0') 'swap: web\ is the new one'
Test-That (Test-Path (Join-Path $c.Root 'new-only.txt')) 'swap: a new entry is installed'
Test-That (Test-Path (Join-Path $c.Root 'old-only.txt')) 'swap: an entry the release lacks stays'
Test-That (-not (Test-Path (Join-Path $c.Data 'update\previous'))) 'swap: data\update\previous is removed'
Test-That ((Read-Text (Join-Path $c.Data 'app.db')) -eq 'database after the update') 'swap: the database is kept'
Test-That (Test-Path (Join-Path $c.Data 'library\book.epub')) 'swap: the library is kept'
$started = Read-Lines (Join-Path $c.Data 'stub.log')
Test-That (($started -join '|') -eq '0.2.0') "swap: only the new version started (got '$($started -join '|')')"
Test-Log $log @('update 0.1.0 -> 0.2.0 in', 'installed ', 'v0.2.0 started') 'swap'

$c = New-Case 'rollback' 'exit'
$code = Invoke-Updater $c
$started = Wait-Lines (Join-Path $c.Data 'stub.log') 2
$log = [string](Read-Text (Join-Path $c.Data 'logs\update.log'))
Test-That ($code -eq 1) "rollback: updater exits with 1 (got $code)"
Test-That ((Read-Text (Join-Path $c.Root 'VERSION')) -eq '0.1.0') 'rollback: VERSION is the old one'
Test-That ((Read-Text (Join-Path $c.Root 'bin\server.exe')) -eq 'server 0.1.0') 'rollback: bin\ is the old one'
Test-That (-not (Test-Path (Join-Path $c.Root 'new-only.txt'))) 'rollback: the new entry is gone'
Test-That ((Read-Text (Join-Path $c.Staged 'VERSION')) -eq '0.2.0') 'rollback: the new files are back in staged\'
Test-That ((Read-Text (Join-Path $c.Data 'app.db')) -eq 'database before the update') 'rollback: the database backup is restored'
Test-That (-not (Test-Path (Join-Path $c.Data 'app.db-wal'))) "rollback: the new version's -wal is removed"
Test-That (-not (Test-Path (Join-Path $c.Data 'app.db-shm'))) "rollback: the new version's -shm is removed"
Test-That (Test-Path (Join-Path $c.Data 'library\book.epub')) 'rollback: the library is kept'
Test-That (($started -join '|') -eq '0.2.0|0.1.0 --update-failed 0.2.0') "rollback: the old version starts with --update-failed (got '$($started -join '|')')"
Test-Log $log @('v0.2.0 exited with code 3', 'restoring v0.1.0', 'previous files restored', 'database restored') 'rollback'

# Without the backup the database stays as the new version left it, journal
# included: only the program files go back.
$c = New-Case 'no backup' 'exit'
Remove-Item -LiteralPath (Join-Path $c.Data 'update\app.db.bak')
$code = Invoke-Updater $c
$started = Wait-Lines (Join-Path $c.Data 'stub.log') 2
$log = [string](Read-Text (Join-Path $c.Data 'logs\update.log'))
Test-That ($code -eq 1) "no backup: updater exits with 1 (got $code)"
Test-That ((Read-Text (Join-Path $c.Root 'VERSION')) -eq '0.1.0') 'no backup: VERSION is the old one'
Test-That ((Read-Text (Join-Path $c.Data 'app.db')) -eq 'database after the update') 'no backup: the database is left as it is'
Test-That (Test-Path (Join-Path $c.Data 'app.db-wal')) 'no backup: the -wal of that database stays'
Test-That (($started -join '|') -eq '0.2.0|0.1.0 --update-failed 0.2.0') "no backup: the old version starts with --update-failed (got '$($started -join '|')')"
Test-Log $log @('previous files restored', 'no database backup') 'no backup'

# Nothing has moved when the staged version cannot be listed.
$c = New-Case 'unreadable' 'signal'
Remove-Item -LiteralPath $c.Staged -Recurse -Force
$code = Invoke-Updater $c
$started = Wait-Lines (Join-Path $c.Data 'stub.log') 1
$log = [string](Read-Text (Join-Path $c.Data 'logs\update.log'))
Test-That ($code -eq 1) "unreadable: updater exits with 1 (got $code)"
Test-That ((Read-Text (Join-Path $c.Root 'VERSION')) -eq '0.1.0') 'unreadable: VERSION is the old one'
Test-That (Test-Path (Join-Path $c.Root 'old-only.txt')) 'unreadable: the old files stay'
Test-That (-not (Test-Path (Join-Path $c.Data 'update\previous'))) 'unreadable: nothing was moved aside'
Test-That ((Read-Text (Join-Path $c.Data 'app.db')) -eq 'database after the update') 'unreadable: the database is left as it is'
Test-That (($started -join '|') -eq '0.1.0 --update-failed 0.2.0') "unreadable: only the old version starts, with --update-failed (got '$($started -join '|')')"
Test-Log $log @('cannot read ') 'unreadable'

# Last, since it takes the updater's whole two-minute wait: a new version
# that keeps running without confirming is stopped before the files go back.
$c = New-Case 'timeout' 'hang'
$code = Invoke-Updater $c
$started = Wait-Lines (Join-Path $c.Data 'stub.log') 2
$log = [string](Read-Text (Join-Path $c.Data 'logs\update.log'))
Test-That ($code -eq 1) "timeout: updater exits with 1 (got $code)"
Test-That ((Read-Text (Join-Path $c.Root 'VERSION')) -eq '0.1.0') 'timeout: VERSION is the old one'
Test-That (-not (Test-Path (Join-Path $c.Root 'new-only.txt'))) 'timeout: the new entry is gone'
Test-That ((Read-Text (Join-Path $c.Data 'app.db')) -eq 'database before the update') 'timeout: the database backup is restored'
Test-That (($started -join '|') -eq '0.2.0|0.1.0 --update-failed 0.2.0') "timeout: the old version starts with --update-failed (got '$($started -join '|')')"
Test-Log $log @('v0.2.0 did not start within 120 s', 'v0.2.0 was stopped', 'previous files restored', 'database restored') 'timeout'

if ($Failures.Count -gt 0) {
  Write-Host "update.log of the last case:`n$log"
  Write-Host "$($Failures.Count) check(s) failed; folders kept in $Work"
  exit 1
}
Remove-Item -Recurse -Force $Work
Write-Host 'All update checks passed'
