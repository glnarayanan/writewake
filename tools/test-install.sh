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
echo "install.sh checks passed"
