#!/bin/bash
# Offline checks for tools/install.sh option handling and --uninstall safeguards.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/install.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
export WRITEWAKE_INSTALL_DIR="$dir/bin"
fail() { echo "FAIL: $*" >&2; exit 1; }
fake() { mkdir -p "$dir/bin"; printf '#!/bin/sh\necho "%s"\n' "$1" > "$dir/bin/writewake"; chmod 755 "$dir/bin/writewake"; }

! bash "$script" --bogus 2>/dev/null || fail "unknown option accepted"
grep -q "Nothing to remove" <<< "$(bash "$script" --uninstall)" || fail "empty uninstall"
fake "something else 1.0"
! bash "$script" --uninstall 2>/dev/null || fail "removed a non-writewake file"
[[ -f $dir/bin/writewake ]] || fail "non-writewake file deleted"
mv "$dir/bin/writewake" "$dir/real"; ln -s "$dir/real" "$dir/bin/writewake"
! bash "$script" --uninstall 2>/dev/null || fail "removed a symlink"
rm "$dir/bin/writewake"
fake "writewake 0.1.0"
grep -q "Removed" <<< "$(bash "$script" --uninstall)" || fail "uninstall"
[[ ! -e $dir/bin/writewake ]] || fail "file still present"

# Serve a local fixture archive through a mock downloader.
mkdir "$dir/mock" "$dir/archive" "$dir/bin/writewake"
export WRITEWAKE_VERSION=1.2.3 FIXTURE="$dir/archive" PATH="$dir/mock:$PATH"
cat > "$dir/mock/curl" <<'MOCK'
#!/bin/bash
set -eu
while [[ $1 != -o ]]; do shift; done
cp "$FIXTURE/${3##*/}" "$2"
MOCK
printf '#!/bin/sh\nexit 0\n' > "$dir/mock/codesign"
printf '#!/bin/sh\necho 1\n' > "$dir/mock/sysctl"
chmod 755 "$dir/mock/"*
(
    cd "$FIXTURE"
    cat > writewake <<'BIN'
#!/bin/sh
echo "writewake 1.2.3"
case $0 in
    "$WRITEWAKE_INSTALL_DIR/writewake") [ "${FAIL_CHECK:-}" != installed ] ;;
    *) [ "${FAIL_CHECK:-}" != archive ] ;;
esac
BIN
    chmod 755 writewake
    shasum -a 256 writewake > SHA256SUMS
    zip -q writewake-1.2.3-macos-arm64.zip writewake SHA256SUMS
    shasum -a 256 writewake-1.2.3-macos-arm64.zip > SHA256SUMS
)
if bash "$script" > "$dir/log" 2>&1; then fail "claimed installation over a directory"; fi
[[ ! -e $dir/bin/writewake/.writewake.new ]] || fail "moved executable into a directory"
rmdir "$dir/bin/writewake"
failures=0
for phase in archive installed upgrade; do
    if [[ $phase == upgrade ]]; then
        fake "writewake 0.1.0"
        cp "$dir/bin/writewake" "$dir/previous"
    fi
    if FAIL_CHECK=${phase/upgrade/installed} bash "$script" > "$dir/log" 2>&1; then fail "accepted failed $phase version probe"; fi
    grep -q 'version check failed' "$dir/log" || fail "wrong failure for $phase"
    if [[ $phase == upgrade ]]; then
        cmp -s "$dir/previous" "$dir/bin/writewake" || { echo 'FAIL: upgrade lost previous binary'; failures=1; }
    elif [[ -e $dir/bin/writewake ]]; then
        echo "FAIL: $phase left a broken binary"
        failures=1
    fi
done
[[ $failures == 0 ]] || exit 1
bash "$script" > "$dir/log"
if FAIL_CHECK=installed bash "$script" --uninstall > "$dir/log" 2>&1; then fail "removed after failed version probe"; fi
[[ -f $dir/bin/writewake ]] || fail "removed after failed version probe"
version=$("$dir/bin/writewake" --version)
[[ $version == 'writewake 1.2.3' ]] || fail "install"
echo "install.sh checks passed"
