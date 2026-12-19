#!/usr/bin/env bash
# Repackages electron-builder's NSIS bundle with the nsis7z.dll files from
# out/<variant>/ and writes dist/<bundle>.tar.gz plus dist/SHA256SUMS.
# Usage: scripts/bundle.sh <release-version>
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version=${1:?release version, e.g. 1.0.0}
url=$(jq -r .nsisBundle.url "$root/source.json")
sha=$(jq -r .nsisBundle.sha256 "$root/source.json")
sevenzip=$(jq -r '."7zip".version' "$root/source.json")
nsis=$(jq -r .nsisBundle.version "$root/source.json")
name="nsis-bundle-$nsis-nsis7z-$sevenzip"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL "$url" -o "$work/upstream.tar.gz"
echo "$sha  $work/upstream.tar.gz" | sha256sum -c -
tar -xzf "$work/upstream.tar.gz" -C "$work"
bundle="$work/nsis-bundle"

for variant in x86-unicode x86-ansi x64-unicode; do
  target="$bundle/windows/Plugins/$variant/nsis7z.dll"
  test -f "$target"
  cp "$root/out/$variant/nsis7z.dll" "$target"
done

rm -rf "$bundle/LICENSES/nsis7z"
mkdir -p "$bundle/LICENSES/nsis7z"
cp "$root"/licenses/* "$bundle/LICENSES/nsis7z/"
cat > "$bundle/LICENSES/nsis7z/README.md" <<EOF
nsis7z.dll in this bundle is built by https://github.com/sisyphuslabs/nsis7z
release v$version from the 7-Zip $sevenzip source code (GNU LGPL 2.1 or later,
see License.txt and copying.txt). Source: https://github.com/sisyphuslabs/nsis7z/tree/v$version
EOF
printf '\nnsis7z.dll: 7-Zip %s, sisyphuslabs/nsis7z v%s\n' "$sevenzip" "$version" >> "$bundle/VERSION.txt"

# electron-builder runs a unified bundle through its makensis.cmd wrapper on Windows hosts, and cmd.exe
# re-splits the quoted -X arguments app-builder-lib passes (-XOutFile "..."). The legacy layout below is
# what app-builder-lib uses when toolsets.nsis is unset: <dir>/Bin/makensis.exe run directly with
# NSISDIR=<dir> (<dir>/linux/makensis and <dir>/mac/makensis elsewhere), and plugins from
# <resources>/plugins/<variant>.
legacy="$work/legacy/nsis"
mkdir -p "$legacy/Bin" "$legacy/linux" "$legacy/mac"
cp -a "$bundle/windows/." "$legacy/"
cp "$bundle/windows/makensis.exe" "$legacy/Bin/makensis.exe"
cp "$bundle/elevate.exe" "$legacy/elevate.exe"
cp -a "$bundle/LICENSES" "$legacy/LICENSES"
cp -a "$bundle/linux/." "$legacy/linux/"
cp -a "$bundle/mac/." "$legacy/mac/"
for os in linux mac; do
  cat > "$legacy/$os/makensis" <<'EOF'
#!/bin/sh
# Runs this host's makensis build (x64 or arm64) from the directory beside this script.
dir=$(cd "$(dirname "$0")" && pwd)
case "$(uname -m)" in
  x86_64|amd64) arch=x64 ;;
  arm64|aarch64) arch=arm64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac
exec "$dir/$arch/makensis" "$@"
EOF
  chmod +x "$legacy/$os/makensis"
done
resources="$work/legacy/nsis-resources"
mkdir -p "$resources"
cp -a "$bundle/windows/Plugins" "$resources/plugins"
cp -a "$bundle/LICENSES" "$resources/LICENSES"

mkdir -p "$root/dist"
pack() { tar --sort=name --mtime='2000-01-01 00:00:00Z' --owner=0 --group=0 --numeric-owner -C "$1" -cf - "$2" | gzip -9n > "$3"; }
pack "$work/legacy" nsis "$root/dist/nsis-$nsis-nsis7z-$sevenzip.tar.gz"
pack "$work/legacy" nsis-resources "$root/dist/nsis-resources-$nsis-nsis7z-$sevenzip.tar.gz"
tar --sort=name --mtime='2000-01-01 00:00:00Z' --owner=0 --group=0 --numeric-owner \
  -C "$work" -cf - nsis-bundle | gzip -9n > "$root/dist/$name.tar.gz"
for variant in x86-unicode x86-ansi x64-unicode; do
  cp "$root/out/$variant/nsis7z.dll" "$root/dist/nsis7z-$variant.dll"
done
cp "$root/out/build-info.txt" "$root/dist/build-info.txt"
(cd "$root/dist" && sha256sum -- *.tar.gz *.dll | sort -k2 > SHA256SUMS && cat SHA256SUMS)
