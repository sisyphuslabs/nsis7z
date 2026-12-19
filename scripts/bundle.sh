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

mkdir -p "$root/dist"
tar --sort=name --mtime='2000-01-01 00:00:00Z' --owner=0 --group=0 --numeric-owner \
  -C "$work" -cf - nsis-bundle | gzip -9n > "$root/dist/$name.tar.gz"
for variant in x86-unicode x86-ansi x64-unicode; do
  cp "$root/out/$variant/nsis7z.dll" "$root/dist/nsis7z-$variant.dll"
done
cp "$root/out/build-info.txt" "$root/dist/build-info.txt"
(cd "$root/dist" && sha256sum -- *.tar.gz *.dll | sort -k2 > SHA256SUMS && cat SHA256SUMS)
