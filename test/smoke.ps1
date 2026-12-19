# Smoke test for a built bundle: makes 7z archives with every filter the
# plug-in must decode, installs each through a real NSIS installer that uses
# the bundle's makensis, stubs and nsis7z.dll, and compares the files.
# Usage: test/smoke.ps1 -Bundle <dir containing nsis/, the legacy-layout release archive>
param([Parameter(Mandatory = $true)][string]$Bundle)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = Split-Path -Parent $PSScriptRoot
$work = Join-Path ([IO.Path]::GetTempPath()) "nsis7z-smoke-$PID"
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
# Bin\makensis.exe with NSISDIR set: how app-builder-lib runs a legacy-layout customNsisBinary.
$makensis = Join-Path $Bundle 'nsis\Bin\makensis.exe'
$env:NSISDIR = Join-Path $Bundle 'nsis'
$sevenZip = (Get-Command 7z.exe -ErrorAction SilentlyContinue).Source
if (-not $sevenZip) { $sevenZip = 'C:\Program Files\7-Zip\7z.exe' }

# Payload: executables (so branch filters change bytes), nested and Unicode
# names, an empty file, an empty directory, a read-only file and 24 MB of
# incompressible data.
$payload = Join-Path $work 'payload'
New-Item -ItemType Directory -Force "$payload\resources\app", "$payload\empty-dir", "$payload\locales" | Out-Null
Copy-Item "$env:SystemRoot\System32\notepad.exe", "$env:SystemRoot\System32\kernel32.dll" $payload
Copy-Item "$env:SystemRoot\System32\shell32.dll" "$payload\resources\app\"
Set-Content -Encoding utf8 "$payload\locales\$([char]0xD55C)$([char]0xAE00).txt" 'unicode name'
New-Item -ItemType File "$payload\resources\empty.txt" | Out-Null
Set-Content "$payload\readonly.txt" 'read only'
Set-ItemProperty "$payload\readonly.txt" -Name IsReadOnly -Value $true
$bytes = New-Object byte[] (24MB)
(New-Object Random 7).NextBytes($bytes)
[IO.File]::WriteAllBytes("$payload\resources\random.bin", $bytes)

function Get-Tree([string]$dir) {
  Get-ChildItem -Recurse -Force $dir | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($dir.Length + 1)
    if ($_.PSIsContainer) { "D $rel" } else { "F $rel $((Get-FileHash -Algorithm SHA256 $_.FullName).Hash)" }
  }
}
$expected = Get-Tree $payload

$cases = [ordered]@{
  'electron-builder-bcj' = @('-mx=9', '-mtc=off', '-mf=BCJ', '-mtm=off', '-mta=off')
  'bcj2'                 = @('-mx=9', '-mf=BCJ2')
  'arm64'                = @('-mx=9', '-mf=ARM64')
  'lzma-delta'           = @('-m0=Delta:4', '-m1=LZMA')
  'copy'                 = @('-mx=0')
  'non-solid'            = @('-mx=5', '-ms=off')
}
$failures = @()
foreach ($case in $cases.Keys) {
  $arc = Join-Path $work "$case.7z"
  Push-Location $payload
  & $sevenZip a -bd -t7z $arc '*' @($cases[$case]) | Out-Null
  Pop-Location
  if ($LASTEXITCODE -ne 0) { throw "7z failed for $case" }
  foreach ($charset in @('unicode', 'ansi')) {
    $exe = Join-Path $work "$case-$charset.exe"
    $defs = @("-DARCHIVE=$arc", "-DOUTFILE=$exe")
    if ($charset -eq 'ansi') { $defs += '-DANSI' }
    & $makensis -V2 @defs (Join-Path $PSScriptRoot 'smoke.nsi')
    if ($LASTEXITCODE -ne 0) { throw "makensis failed for $case/$charset" }
    $inst = Join-Path $work "inst-$case-$charset"
    Start-Process -Wait -FilePath $exe -ArgumentList "/S", "/D=$inst"
    $result = Get-Content "$inst.result.txt"
    $ok = ($result -contains 'extract-stack=sentinel-1') -and ($result -contains 'details-stack=sentinel-2') -and
          ($result -contains 'callback-stack=sentinel-3') -and -not ($result -contains 'extract-error-flag-set') -and
          (($result | Where-Object { $_ -like 'callback-calls=*' }) -ne 'callback-calls=0')
    foreach ($mode in @('extract', 'details', 'callback')) {
      $actual = Get-Tree (Join-Path $inst $mode)
      if (Compare-Object $expected $actual) { $ok = $false; "DIFF $case/$charset/$mode"; Compare-Object $expected $actual | Out-String }
    }
    if (-not (Get-Item "$inst\extract\readonly.txt").IsReadOnly) { $ok = $false; "readonly attribute lost in $case/$charset" }
    "{0,-24} {1,-8} {2}  [{3}]" -f $case, $charset, ($(if ($ok) { 'PASS' } else { 'FAIL' })), ($result -join '; ')
    if (-not $ok) { $failures += "$case/$charset" }
  }
}

# Adversarial: an archive whose items carry absolute paths must not write
# outside $OUTDIR.
$victim = Join-Path $work 'outside'
New-Item -ItemType Directory -Force $victim | Out-Null
Set-Content "$victim\planted.txt" 'x'
$evil = Join-Path $work 'absolute.7z'
& $sevenZip a -bd -t7z -spf $evil "$victim\planted.txt" | Out-Null
Remove-Item "$victim\planted.txt"
$exe = Join-Path $work 'absolute.exe'
& $makensis -V2 "-DARCHIVE=$evil" "-DOUTFILE=$exe" (Join-Path $PSScriptRoot 'smoke.nsi')
Start-Process -Wait -FilePath $exe -ArgumentList "/S", "/D=$work\inst-absolute"
$escaped = Test-Path "$victim\planted.txt"
$inside = @(Get-ChildItem -Recurse -File "$work\inst-absolute\extract" -ErrorAction SilentlyContinue).Count
"absolute-path-archive    unicode  {0}  [written outside OUTDIR: {1}; files inside: {2}]" -f ($(if (-not $escaped) { 'PASS' } else { 'FAIL' })), $escaped, $inside
if ($escaped) { $failures += 'absolute-path' }

Get-ChildItem -Recurse (Join-Path $Bundle 'nsis\Plugins') -Filter nsis7z.dll | ForEach-Object {
  "{0} {1} {2}" -f $_.Directory.Name, $_.VersionInfo.FileVersion, (Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLowerInvariant()
}
Get-ChildItem -Force "$work\inst-*" -Recurse -ErrorAction SilentlyContinue | ForEach-Object { $_.Attributes = 'Normal' }
Remove-Item -Recurse -Force $work
if ($failures.Count -gt 0) { throw "smoke failures: $($failures -join ', ')" }
'ALL PASS'
