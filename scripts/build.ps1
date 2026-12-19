# Builds nsis7z.dll for every variant electron-builder's NSIS bundle carries.
# Run on Windows with Visual Studio Build Tools (C++ x86/x64). Output:
#   out/x86-unicode/nsis7z.dll, out/x86-ansi/nsis7z.dll, out/x64-unicode/nsis7z.dll
#   out/build-info.txt (compiler and source versions)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = Split-Path -Parent $PSScriptRoot
$source = (Get-Content (Join-Path $root 'source.json') -Raw | ConvertFrom-Json).'7zip'
$work = Join-Path $root 'build'
$out = Join-Path $root 'out'
Remove-Item -Recurse -Force $work, $out -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work, $out | Out-Null

$archive = Join-Path $work '7zip-src.tar.xz'
Invoke-WebRequest -Uri $source.url -OutFile $archive -UseBasicParsing
$hash = (Get-FileHash -Algorithm SHA256 $archive).Hash.ToLowerInvariant()
if ($hash -ne $source.sha256) { throw "7-Zip source sha256 mismatch: got $hash, pinned $($source.sha256)" }

$tree = Join-Path $work '7zip'
New-Item -ItemType Directory -Force $tree | Out-Null
tar -xf $archive -C $tree
if ($LASTEXITCODE -ne 0) { throw 'tar failed' }

$bundleDir = Join-Path $tree 'CPP\7zip\Bundles\Nsis7z'
New-Item -ItemType Directory -Force $bundleDir | Out-Null
Copy-Item (Join-Path $root 'src\*') $bundleDir

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvarsall.bat'

$variants = @(
  @{ Name = 'x86-unicode'; Arch = 'x86';   Extra = '' },
  @{ Name = 'x86-ansi';    Arch = 'x86';   Extra = 'NSIS7Z_ANSI=1' },
  @{ Name = 'x64-unicode'; Arch = 'amd64'; Extra = '' }
)
foreach ($v in $variants) {
  $obj = "o-$($v.Name)"
  cmd /c "call `"$vcvars`" $($v.Arch) >nul && cd /d `"$bundleDir`" && nmake /nologo O=$obj $($v.Extra)"
  if ($LASTEXITCODE -ne 0) { throw "nmake failed for $($v.Name)" }
  $dest = Join-Path $out $v.Name
  New-Item -ItemType Directory -Force $dest | Out-Null
  Copy-Item (Join-Path $bundleDir "$obj\nsis7z.dll") $dest
}

$cl = cmd /c "call `"$vcvars`" x86 >nul && cl 2>&1" | Select-Object -First 1
@(
  "7-Zip source: $($source.version) $($source.url) sha256=$($source.sha256)",
  "Compiler: $cl",
  "Visual Studio: $vs",
  "Runner image: $env:ImageOS $env:ImageVersion"
) | Set-Content -Encoding utf8 (Join-Path $out 'build-info.txt')
Get-ChildItem -Recurse $out -Filter nsis7z.dll | ForEach-Object {
  "{0}  {1}" -f (Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLowerInvariant(), $_.FullName.Substring($out.Length + 1).Replace('\', '/')
}
