# Builds the portable Windows folder and zip (docs/operations.md,
# "Windows 版建置"). Run on Windows from the repository root with the Dart SDK, the
# .NET SDK (8 or later), Python 3.13 and git on PATH:
#   powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1
# Output: dist\lightnovel-epub-hub\ and
# dist\lightnovel-epub-hub-<version>-windows-x64.zip.
# -VcRuntimeDir: a folder holding the Visual C++ runtime DLLs, for build
# machines without Visual Studio or the VC++ Redistributable installed.
# -Version: MAJOR.MINOR.PATCH stamped into the app window's exe; CI passes the
# release tag's version, other builds keep the project's 0.0.0.
param(
  [string]$Dist = 'dist',
  [string]$VcRuntimeDir = '',
  [string]$Version = ''
)
$ErrorActionPreference = 'Stop'
if ($Version -and $Version -notmatch '^\d+\.\d+\.\d+$') {
  throw "-Version must be MAJOR.MINOR.PATCH, got '$Version'"
}
$ProgressPreference = 'SilentlyContinue'

# Third-party runtimes bundled into the zip, pinned by version and hash.
$Python = @{
  Version = '3.13.17'
  Sha256  = '9e35319bffedab8b36ad44d8f377cb4f1733bcec257a0b6d04d94f01486ddb38'
}
$OpenCC = @{
  Version = '1.4.2'
  Sha256  = 'dab0142ff6401219a5e556cee215323753eeac38752dde4cfddf8035746605f1'
}

$Root = (Resolve-Path "$PSScriptRoot\..").Path
$Out = Join-Path $Root "$Dist\lightnovel-epub-hub"
$Cache = Join-Path $Root "$Dist\cache"
$Zip = Join-Path $Root ("$Dist\lightnovel-epub-hub-{0}-windows-x64.zip" -f $(if ($Version) { $Version } else { '0.0.0' }))

# Zips $From as a top-level folder of the same name. Entry names use '/' as
# the ZIP format requires: ZipFile.CreateFromDirectory and Compress-Archive
# under Windows PowerShell 5.1 write '\', which other unzip tools keep as part
# of the file name. Names must be ASCII so every unzip tool and code page
# shows them the same.
function New-Zip([string]$From, [string]$To) {
  Add-Type -AssemblyName System.IO.Compression
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $base = Split-Path $From -Parent
  $entries = Get-ChildItem $From -Recurse -File -Force | ForEach-Object {
    @{ Path = $_.FullName; Name = $_.FullName.Substring($base.Length + 1).Replace('\', '/') }
  }
  $nonAscii = @($entries | Where-Object { $_.Name -match '[^\x20-\x7e]' } | ForEach-Object { $_.Name })
  if ($nonAscii.Count -gt 0) { throw "Non-ASCII file names in the zip: $($nonAscii -join ', ')" }
  $zip = [IO.Compression.ZipFile]::Open($To, [IO.Compression.ZipArchiveMode]::Create)
  try {
    foreach ($e in $entries) {
      [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $e.Path, $e.Name, [IO.Compression.CompressionLevel]::Optimal)
    }
  } finally {
    $zip.Dispose()
  }
}

function Invoke-Checked([string]$File, [string[]]$Arguments) {
  & $File @Arguments
  if ($LASTEXITCODE -ne 0) { throw "$File $($Arguments -join ' ') exited with $LASTEXITCODE" }
}

# Downloads $Url once into the cache and checks its SHA-256.
function Get-Pinned([string]$Url, [string]$Sha256) {
  $file = Join-Path $Cache ([IO.Path]::GetFileName($Url))
  if (-not (Test-Path $file)) {
    New-Item -ItemType Directory -Force $Cache | Out-Null
    Invoke-WebRequest -Uri $Url -OutFile "$file.part" -UseBasicParsing
    Move-Item "$file.part" $file
  }
  $actual = (Get-FileHash -Algorithm SHA256 $file).Hash.ToLowerInvariant()
  if ($actual -ne $Sha256) { throw "hash mismatch for ${Url}: $actual" }
  return $file
}

# Compiles bin\<name>.dart and copies its bundle (bin\*.exe, lib\*.dll).
function Build-Dart([string]$Name, [string]$Into) {
  $tmp = Join-Path $Cache "build-$Name"
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  Invoke-Checked dart @('build', 'cli', '--verbosity=error', '-t', "bin\$Name.dart", '-o', $tmp)
  foreach ($sub in 'bin', 'lib') {
    $from = Join-Path $tmp "bundle\$sub"
    if (Test-Path $from) {
      New-Item -ItemType Directory -Force (Join-Path $Into $sub) | Out-Null
      Copy-Item "$from\*" (Join-Path $Into $sub) -Recurse -Force
    }
  }
}

# Builds the app window (packaging\windows\app): its exe goes to the folder's
# top level, the WebView2 libraries to bin\ where the exe looks for them.
function Build-App([string]$Into) {
  $tmp = Join-Path $Cache 'build-app'
  if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
  $project = 'packaging\windows\app\LightNovelHub.csproj'
  Invoke-Checked dotnet @('restore', $project, '--locked-mode', '--verbosity', 'quiet')
  $build = @('build', $project, '--no-restore', '-c', 'Release', '-o', $tmp, '--verbosity', 'quiet', '-nologo')
  if ($Version) { $build += "-p:Version=$Version" }
  Invoke-Checked dotnet $build
  Copy-Item (Get-ChildItem $tmp -Filter '*.exe').FullName $Into
  Copy-Item "$tmp\Microsoft.Web.WebView2.Core.dll", "$tmp\Microsoft.Web.WebView2.WinForms.dll", "$tmp\WebView2-*.txt" (Join-Path $Into 'bin')
  $loader = @("$tmp\WebView2Loader.dll", "$tmp\runtimes\win-x64\native\WebView2Loader.dll") | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $loader) { throw 'WebView2Loader.dll (x64) not found in the app build' }
  Copy-Item $loader (Join-Path $Into 'bin')
}

# The Visual C++ runtime DLLs that opencc.exe imports.
$VcRuntime = 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll'

# Version of the linker that built a PE file. A program needs a Visual C++
# runtime at least as new as its toolset: OpenCC built with 14.4x crashes
# (access violation in std::mutex) on a 14.3x or older msvcp140.dll.
function Get-LinkerVersion([string]$Path) {
  $bytes = [IO.File]::ReadAllBytes($Path)
  $pe = [BitConverter]::ToInt32($bytes, 0x3c)
  return [version]::new($bytes[$pe + 26], $bytes[$pe + 27])
}

function Get-DllVersion([string]$Path) {
  $info = (Get-Item $Path).VersionInfo
  return [version]::new($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart)
}

# Folder holding $VcRuntime, at least $Minimum: -VcRuntimeDir if given, else
# the newest of Visual Studio's redistributable folders (CI runners; one
# install can hold several toolsets, oldest first) and the system copies
# installed by the VC++ Redistributable.
# Either way every DLL must carry a valid Microsoft signature.
function Find-VcRuntime([version]$Minimum) {
  if ($VcRuntimeDir) {
    $dirs = @($VcRuntimeDir)
  } else {
    $dirs = @()
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
      $dirs += & $vswhere -latest -products * -find 'VC\Redist\MSVC\*\x64\Microsoft.VC14*.CRT'
    }
    $dirs += "$env:SystemRoot\System32"
  }
  $best = $null
  $bestVersion = $null
  foreach ($dir in $dirs) {
    $files = $VcRuntime | ForEach-Object { Join-Path $dir $_ }
    if (@($files | Where-Object { -not (Test-Path $_) }).Count -gt 0) { continue }
    # The oldest of the three decides, in case a folder mixes versions.
    $version = $files | ForEach-Object { Get-DllVersion $_ } | Sort-Object | Select-Object -First 1
    if (-not $bestVersion -or $version -gt $bestVersion) {
      $best = $dir
      $bestVersion = $version
    }
  }
  if (-not $best) {
    throw "Visual C++ runtime not found; install Visual Studio Build Tools or the VC++ Redistributable"
  }
  if ($bestVersion -lt $Minimum) {
    throw "Visual C++ runtime $bestVersion in $best is older than $Minimum, which OpenCC needs; install a newer VC++ Redistributable or pass -VcRuntimeDir"
  }
  foreach ($f in $VcRuntime | ForEach-Object { Join-Path $best $_ }) {
    $sig = Get-AuthenticodeSignature $f
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
      throw "$f is not signed by Microsoft"
    }
  }
  Write-Host "Visual C++ runtime $bestVersion from $best"
  return $best
}

Push-Location $Root
try {
  if (Test-Path $Out) { Remove-Item -Recurse -Force $Out }
  New-Item -ItemType Directory -Force $Out | Out-Null

  Invoke-Checked dart @('pub', 'get', '--enforce-lockfile')
  foreach ($t in 'server', 'job', 'smoke') { Build-Dart $t $Out }
  Build-App $Out

  # bilinovel: the compiled engine; the sh launcher is Linux only.
  $bili = Join-Path $Out 'engines\bilinovel'
  New-Item -ItemType Directory -Force $bili | Out-Null
  Copy-Item engines\bilinovel\engine.json $bili
  Copy-Item engines\bilinovel\fixtures $bili -Recurse
  Build-Dart 'engine_bilinovel' $bili

  # wenku8: adapter, upstream at the pinned ref, embeddable Python with the
  # adapter's requirements installed as Windows wheels.
  $wenku = Join-Path $Out 'engines\wenku8'
  New-Item -ItemType Directory -Force $wenku | Out-Null
  Copy-Item engines\wenku8\engine.json, engines\wenku8\adapter.py, engines\wenku8\requirements.txt $wenku
  Copy-Item engines\wenku8\fixtures $wenku -Recurse
  $manifest = Get-Content engines\wenku8\engine.json -Raw -Encoding UTF8 | ConvertFrom-Json
  $upstream = Join-Path $wenku 'upstream'
  Invoke-Checked git @('init', '-q', $upstream)
  Invoke-Checked git @('-C', $upstream, 'fetch', '-q', '--depth', '1', $manifest.upstream.repo, $manifest.upstream.ref)
  Invoke-Checked git @('-C', $upstream, 'checkout', '-q', 'FETCH_HEAD')
  Remove-Item -Recurse -Force (Join-Path $upstream '.git')

  $pyZip = Get-Pinned "https://www.python.org/ftp/python/$($Python.Version)/python-$($Python.Version)-embed-amd64.zip" $Python.Sha256
  $py = Join-Path $wenku 'python'
  Expand-Archive $pyZip $py
  $site = Join-Path $py 'Lib\site-packages'
  Invoke-Checked python @('-m', 'pip', 'install', '--disable-pip-version-check', '--no-cache-dir', '-q',
    '--require-hashes', '--only-binary=:all:', '--platform', 'win_amd64', '--implementation', 'cp',
    '--python-version', '3.13', '--target', $site, '-r', 'engines\wenku8\requirements.txt')
  # The embeddable build ignores PYTHONPATH and site-packages unless its
  # ._pth file lists them.
  $pth = Get-ChildItem $py -Filter 'python*._pth' | Select-Object -First 1
  Set-Content -Encoding ASCII $pth.FullName @((Get-Content $pth.FullName | Where-Object { $_ -notmatch 'import site' }) + 'Lib\site-packages' + 'import site')

  $occZip = Get-Pinned "https://github.com/BYVoid/OpenCC/releases/download/ver.$($OpenCC.Version)/OpenCC-$($OpenCC.Version)-windows-x64-portable.zip" $OpenCC.Sha256
  Expand-Archive $occZip (Join-Path $Out 'opencc')
  # OpenCC's portable build links the Visual C++ runtime, which a clean
  # Windows lacks; Microsoft allows shipping these DLLs beside the program.
  $vcDir = Find-VcRuntime (Get-LinkerVersion (Join-Path $Out 'opencc\bin\opencc.exe'))
  foreach ($dll in $VcRuntime) {
    Copy-Item (Join-Path $vcDir $dll) (Join-Path $Out 'opencc\bin')
  }

  Copy-Item web $Out -Recurse
  # The mock backend for UI development; the Docker image leaves it out too.
  $webDev = Join-Path $Out 'web\dev'
  if (Test-Path $webDev) { Remove-Item -Recurse -Force $webDev }
  Copy-Item seed $Out -Recurse
  Copy-Item packaging\windows\README.txt, packaging\windows\README.zh-CN.txt $Out
  Copy-Item LICENSE, THIRD_PARTY_NOTICES $Out
  # Read by the server and the window to compare with the latest release;
  # 0.0.0 marks a development build, which checks only when asked.
  Set-Content -Encoding ASCII (Join-Path $Out 'VERSION') $(if ($Version) { $Version } else { '0.0.0' })

  $lock = Get-Content pubspec.lock -Raw
  $ref = [regex]::Match($lock, '(?s)  bili_novel_packer:.*?ref: "([^"]+)"').Groups[1].Value
  if (-not $ref) { throw 'bili_novel_packer ref not found in pubspec.lock' }
  Set-Content -Encoding ASCII (Join-Path $Out 'UPSTREAM_VERSION') $ref

  Get-ChildItem (Join-Path $Root $Dist) -Filter 'lightnovel-epub-hub-*.zip' | Remove-Item -Force
  New-Zip $Out $Zip
  Write-Host "Built $Zip"
}
finally {
  Pop-Location
}
