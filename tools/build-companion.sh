#!/bin/bash
# Build the optional menu bar companion as a local app. No install, launch or service operations.
set -euo pipefail
umask 077
[[ $# == 1 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $EUID != 0 && $UID == "$EUID" ]] ||
    { echo "Usage as a regular user: bash tools/build-companion.sh X.Y.Z" >&2; exit 2; }
version=$1
cd "$(dirname "$0")/.."
root=$(pwd -P)
[[ $(uname -m) == arm64 && ! -L dist ]]
mkdir -p dist
swift build --package-path companion -c release
exe="$(swift build --package-path companion -c release --show-bin-path)/WritewakeMenu"
output=$(mktemp -d "$root/dist/companion.XXXXXXXX")
app="$output/writewake.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swift companion/icon.swift "$output/icon.iconset"
iconutil -c icns "$output/icon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp LICENSE "$app/Contents/Resources/"
cp companion/Info.plist "$app/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do plutil -replace "$key" -string "$version" "$app/Contents/Info.plist"; done
plutil -lint "$app/Contents/Info.plist"
cp "$exe" "$app/Contents/MacOS/writewake"
xcrun strip -S -x "$app/Contents/MacOS/writewake"
otool -l "$app/Contents/MacOS/writewake" | awk '/cmd LC_RPATH/{getline;getline;print $2}' | sort -u | while IFS= read -r rpath; do
    # Swift ships with macOS. Drop paths into the build machine's toolchain.
    if [[ $rpath != /usr/lib/swift ]]; then xcrun install_name_tool -delete_rpath "$rpath" "$app/Contents/MacOS/writewake"; fi
done
chmod -R u=rwX,go=rX "$app"
# Ad-hoc signature: fine on the Mac that built it, but a download needs a Developer ID and notarization.
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
[[ $(lipo -archs "$app/Contents/MacOS/writewake") == arm64 ]]
otool -L "$app/Contents/MacOS/writewake" | awk 'NR>1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {exit 1}'
if LC_ALL=C grep -aEq '/Users/|\.private/|WRITEWAKE_SNAPSHOTS' "$app/Contents/MacOS/writewake"; then
    echo "Unexpected private or development marker" >&2; exit 1
fi
du -sh "$app"
echo "App: $app"
