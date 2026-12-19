# nsis7z

`nsis7z.dll`, the NSIS plug-in that electron-builder's installers use to unpack
the application payload (`Nsis7z::Extract`), rebuilt from current 7-Zip source.

electron-builder's NSIS bundles (up to `nsis@2.0.4`, NSIS 3.13) still ship the
nsis7z.dll built in 2019 from 7-Zip 19.00 (x86-unicode sha256
`b393f05e8ff919ef071181050e1873c9a776e1a0ae8329aefff7007d0cadf592`). That build is
no longer maintained upstream. This repository builds the same plug-in interface
from a pinned 7-Zip release and republishes electron-builder's bundle with only
`nsis7z.dll` replaced, so security scanners stop flagging a seven-year-old 7-Zip.

Practical exposure of the old DLL is low: an installer only unpacks the payload
embedded in its own executable. This is maintenance, not a response to a known
exploit.

## What is built

- 7-Zip source: the version, URL and sha256 pinned in [`source.json`](source.json),
  verified before every build.
- Code compiled in: the 7z archive handler and the decoders installers need
  (LZMA, LZMA2, the BCJ/BCJ2/ARM64/ARM/ARMT/PPC/SPARC/IA64/RISC-V branch filters,
  Delta, Copy, ByteSwap). This is 7-Zip's own `Format7zExtractR` object set;
  no encryption, no other archive formats, no compression.
- Plug-in front end: [`src/Nsis7zPlugin.cpp`](src/Nsis7zPlugin.cpp) and
  [`src/Nsis7zExtract.cpp`](src/Nsis7zExtract.cpp). Exports `Extract`, `ExtractWithDetails` and
  `ExtractWithCallback` with the stack behaviour of the original plug-in: the
  arguments are popped, nothing is pushed back, and the NSIS error flag is left
  untouched (electron-builder's `extractAppPackage.nsh` relies on both).
- Hardening against the archive: items whose path is absolute, carries a drive
  or stream name (`:`) or a `..` component are skipped; links, reparse points
  and POSIX mode bits are never created or restored.
- The version resource reports the 7-Zip version (`FileVersion 26.6.0.0`,
  `ProductVersion 26.06`).
- Variants: `x86-unicode` (loaded by electron-builder installers), `x86-ansi` and
  `x64-unicode`, the same set as electron-builder's bundle.

## Release assets

Each `v*` tag publishes, from the workflow run that built and tested it:

- `nsis-bundle-<nsis>-nsis7z-<7zip>.tar.gz`: electron-builder's NSIS bundle
  (pinned in `source.json`) with the three `nsis7z.dll` files replaced and
  `LICENSES/nsis7z` updated. Same layout as upstream, so it works as
  `nsis.customNsisBinary` and `nsis.customNsisResources`.
- `nsis7z-<variant>.dll`, `build-info.txt` (compiler and runner image) and
  `SHA256SUMS`.

- `nsis-<nsis>-nsis7z-<7zip>.tar.gz` and `nsis-resources-<nsis>-nsis7z-<7zip>.tar.gz`: the
  same files in app-builder-lib's legacy layout (`Bin/makensis.exe`, `linux/makensis`,
  `mac/makensis`, `elevate.exe`; `plugins/<variant>/`).

electron-builder configuration (app-builder-lib 26.x), with `toolsets.nsis` left unset:

```json
{
  "nsis": {
    "customNsisBinary": { "url": "<nsis-... url>", "version": "<release>", "checksum": "<sha256>" },
    "customNsisResources": { "url": "<nsis-resources-... url>", "version": "<release>", "checksum": "<sha256>" }
  }
}
```

Use the legacy-layout pair rather than the unified bundle with `toolsets.nsis: "1.2.1"`: on a
Windows build host that toolset runs the bundle's `makensis.cmd`, and cmd.exe re-splits the quoted
`-X` arguments app-builder-lib passes (`-XOutFile "..."`), so makensis fails with
`unterminated string parsing line at <command line>`. The legacy layout runs `Bin/makensis.exe`
directly. Both keys are needed: without `customNsisResources` the plug-ins come from
electron-builder's stock resources, which carry the 2019 nsis7z.dll.

## Build and test

CI (`.github/workflows/build.yml`) runs `scripts/build.ps1` on a hosted
`windows-2025` runner with MSVC, `scripts/bundle.sh` on Ubuntu, then
`test/smoke.ps1` on Windows. The smoke test packs a payload (executables,
Unicode names, an empty file and directory, a read-only file, 24 MB of random
data) with the electron-builder filter (`-mf=BCJ`) and with BCJ2, ARM64,
Delta+LZMA, Copy and non-solid settings. It then builds real Unicode and ANSI
installers with the bundle's own makensis, runs them silently, and compares
every extracted file by sha256. It also checks the stack and error-flag
contract and that an archive with absolute item paths cannot write outside
`$OUTDIR`.

Reproducibility: objects and the DLL are compiled and linked with `/Brepro`, so
two runs at the same commit on the same runner image produce identical DLLs.
A different runner image (compiler update) can change the bytes; `build-info.txt`
records the compiler used for each release.

## Licence

The DLLs contain 7-Zip code, licensed under the GNU LGPL 2.1 or later
([licenses/License.txt](licenses/License.txt), [licenses/copying.txt](licenses/copying.txt)).
The plug-in front end in `src/` is released under the same licence. The NSIS
plug-in ABI structures mirrored in `src/Nsis7zPlugin.cpp` come from NSIS (zlib licence).
