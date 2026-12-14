#!/bin/bash
# Build a standalone local candidate. No install or service operations.
set -euo pipefail
umask 077
export LC_ALL=C TZ=UTC COPYFILE_DISABLE=1
unset ZIPOPT UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT
[[ $# == 1 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-alpha\.[0-9]+)?$ && $EUID != 0 && $UID == "$EUID" ]] ||
    { echo "Usage as a regular user: bash tools/package-local.sh X.Y.Z[-alpha.N]" >&2; exit 2; }
version=$1
cd "$(dirname "$0")/.."
root=$(pwd -P)
[[ $(uname -m) == arm64 && ! -L dist && ! -L .build ]]
mkdir -p dist .build
work=$(mktemp -d "$root/.build/package.XXXXXXXX")
output=$(mktemp -d "$root/dist/local.XXXXXXXX")
echo "Scratch: $work"
echo "Output: $output"
stage="$work/package"
mkdir "$stage" "$work/tmp"
inputs() {
    local item
    for item in LICENSE Package.swift tools/package-local.sh Sources/CProcess/process.c \
        Sources/CProcess/include/CProcess.h Sources/CSQLite/{module.modulemap,shim.h} \
        Sources/WritewakeCore/*.swift Sources/WritewakeCLI/*.swift; do
        [[ -f $item && ! -L $item && $item =~ ^[a-zA-Z0-9._/-]+$ ]] || return 1
        shasum -a 256 "$item"
    done
}
inputs > "$work/inputs.sha256"
export TMPDIR="$work/tmp"
cache=${CLANG_MODULE_CACHE_PATH:-"$root/.build/writewake-modules"}
mkdir -p "$cache"
flags=(-O -whole-module-optimization -target arm64-apple-macosx15.0 -swift-version 6
       -module-cache-path "$cache" -I Sources/CSQLite -I "$work"
       -file-prefix-map "$root=." -debug-prefix-map "$root=.")
cp Sources/CProcess/include/CProcess.h "$work/"
printf 'module CProcess { header "CProcess.h" export * }\n' > "$work/module.modulemap"
xcrun clang -target arm64-apple-macosx15.0 -O2 -c Sources/CProcess/process.c -I Sources/CProcess/include -o "$work/process.o"
xcrun swiftc "${flags[@]}" -parse-as-library -module-name WritewakeCore -emit-module \
    -emit-module-path "$work/WritewakeCore.swiftmodule" -emit-object Sources/WritewakeCore/*.swift -o "$work/core.o"
# Keep version injection local to the build.
sed "s/static let version = \"0.1.0-dev\"/static let version = \"$version\"/" Sources/WritewakeCLI/Terminal.swift > "$work/Terminal.swift"
sources=()
for src in Sources/WritewakeCLI/*.swift; do
    if [[ $src != */Terminal.swift ]]; then sources+=("$src"); fi
done
exe="$stage/writewake"
xcrun swiftc "${flags[@]}" -module-name WritewakeCLI "${sources[@]}" "$work/Terminal.swift" \
    "$work/core.o" "$work/process.o" -o "$exe"
xcrun strip -S -x "$exe"
rpaths() { otool -l "$1" | awk '/cmd LC_RPATH/{getline;getline;print $2}'; }
rpaths "$exe" > "$work/rpaths"
while IFS= read -r rp; do
    case "$rp" in
        /usr/lib/swift) ;;
        @loader_path|*/usr/lib/swift*/macosx) xcrun install_name_tool -delete_rpath "$rp" "$exe" ;;
        *) echo "Unexpected rpath: $rp" >&2; exit 1 ;;
    esac
done < "$work/rpaths"
codesign --force --sign - --identifier com.writewake.cli "$exe"
inputs | cmp - "$work/inputs.sha256"
cp "$work/inputs.sha256" "$output/inputs.sha256"
cp LICENSE "$stage/"
cd "$stage"
cat > README.md <<'DOC'
# writewake

Local Apple Silicon macOS test build. Ad-hoc signed, not notarized. Verify the ZIP against a trusted external SHA-256 before extracting into a new directory. Run shasum -a 256 -c SHA256SUMS and codesign --verify --strict ./writewake before use.

Run ./writewake --help or install the executable in a fresh private directory:

    bin=$(mktemp -d "$HOME/writewake-bin.XXXXXXXX")
    install -m 700 ./writewake "$bin/writewake"
    export PATH="$bin:$PATH"
    writewake --version
    writewake setup

Install trusted smartmontools separately and put smartctl on PATH. Check with writewake doctor. See writewake history --help for reporting. Use --state with a private test directory. The default history is in ~/Library/Application Support/writewake. Keep exports private. Process I/O cannot identify physical writes.

No service is included. Never launch a second watcher on existing state. Keep a verified prior binary and history backup. Replace only a verified standalone executable by same-directory rename. Roll back only with compatible data. To uninstall, verify the installed path and remove just the private executable. Preserve history.
DOC
printf '\nVersion %s\n' "$version" >> README.md
chmod 700 writewake
shasum -a 256 LICENSE README.md writewake > SHA256SUMS
chmod 644 LICENSE README.md SHA256SUMS
files=(LICENSE README.md SHA256SUMS writewake)
touch -t 200001010000.00 "${files[@]}"
archive="writewake-$version-macos-arm64.zip"
/usr/bin/zip -X -q "$output/$archive" "${files[@]}"
cd "$output"
printf '%s\n' "${files[@]}" > "$work/expected"
unzip -Z1 "$archive" | cmp - "$work/expected"
mkdir extracted
unzip -q "$archive" -d extracted
cd extracted
for f in "${files[@]}"; do
    [[ -f $f && ! -L $f ]]
    cmp "$stage/$f" "$f"
    perm=644
    if [[ $f == writewake ]]; then perm=700; fi
    [[ $(stat -f %Lp "$f") == "$perm" ]]
done
shasum -a 256 -c SHA256SUMS
codesign --verify --strict writewake
[[ $(lipo -archs writewake) == arm64 ]]
otool -L writewake | awk 'NR>1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {exit 1} END{if(NR<2)exit 1}'
rpaths writewake | awk '$0!="/usr/lib/swift" {exit 1}'
# Check binary bytes too. Never print matching private strings.
if LC_ALL=C grep -aEq '/Users/|/var/folders/|/Library/Developer/|\.private/|\.build/|BEGIN [A-Z ]*PRIVATE KEY|[[:alnum:]_.+-]+@[[:alnum:]_.-]+\.[a-zA-Z]{2,}' "${files[@]}"; then
    echo "Unexpected private or development marker" >&2; exit 1
else
    [[ $? == 1 ]] || exit 1
fi
[[ $(./writewake --version) == "writewake $version" ]]
stat -f '%z %N' "${files[@]}"
stat -f '%z' "${files[@]}" | awk '{n+=$1}END{print "Extracted bytes",n}'
cd ..
stat -f '%z %N' "$archive"
shasum -a 256 "$archive" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
cat SHA256SUMS
shasum -a 256 inputs.sha256 extracted/writewake
