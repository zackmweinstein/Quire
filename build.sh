#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/Library/TeX/texbin:/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p work/build outputs
scratch="$PWD/work/build"
stage="$(mktemp -d /tmp/quire-build.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/Quire.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res/Example"
cp Resources/Info.plist "$app/Contents/"
cp Resources/{Note.tex,APS.tex,latex.hsnips} "$res/"
cp LICENSE "$res/"
cp Resources/Example/WavePacket.tex "$res/Example/"
echo "Compiling Quire…"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -O -whole-module-optimization \
    -module-cache-path "$PWD/work/swift-cache" Sources/*.swift -o "$app/Contents/MacOS/Quire"
if test -f Scripts/Icon.swift; then
    mkdir -p "$scratch/Quire.iconset"
    swiftc -module-cache-path "$PWD/work/swift-cache" Scripts/Icon.swift -o "$scratch/Icon"
    "$scratch/Icon" "$scratch/Quire.iconset" "$res/Quire.icns"
fi
echo "Typesetting the example…"
mkdir -p "$scratch/Example"
cp Resources/Example/WavePacket.tex "$scratch/Example/"
(cd "$scratch/Example"; latexmk -norc -pdf -synctex=1 -no-shell-escape -interaction=nonstopmode -halt-on-error WavePacket.tex > example-build.log)
cp "$scratch/Example/"WavePacket.{pdf,synctex.gz} "$res/Example/"
# Render a relocatable SyncTeX map for the bundled sample.
gzip -dc "$scratch/Example/WavePacket.synctex.gz" | sed -E 's@^(Input:[0-9]+:).*/(WavePacket\.(tex|aux))$@\1./\2@' | gzip -n >"$res/Example/WavePacket.synctex.gz"
/usr/bin/xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/ditto --norsrc "$app" "$PWD/outputs/Quire.app"
/usr/bin/codesign --verify "$PWD/outputs/Quire.app"
echo "Ready at $PWD/outputs/Quire.app"
