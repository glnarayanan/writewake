#!/bin/bash
# Release gate for a maintainer's Apple silicon Mac. Isolated state, native enumeration and synthetic SMART data. No install or service operations.
# Optional: WRITEWAKE_PREVIOUS=PATH/writewake runs the upgrade test. WRITEWAKE_RESOURCE_TEST=1 runs the resource replay.
set -euo pipefail
umask 077
[[ $(uname -s) == Darwin && $(uname -m) == arm64 && $EUID != 0 && $UID == "$EUID" ]] ||
    { echo 'Run as a regular user on an Apple silicon Mac.' >&2; exit 2; }
version=${WRITEWAKE_VERSION:-0.1.0-alpha.5}
cd "$(dirname "$0")/.."
skipped=()
step() { printf '\n==> %s\n' "$*"; }

step 'Environment'
echo "Commit: $(git rev-parse HEAD 2>/dev/null || echo unknown)"
[[ -z $(git status --porcelain 2>/dev/null) ]] || echo 'Working tree has uncommitted changes.'
sw_vers -productVersion
swift --version

# Command Line Tools ship the Testing macro plugin here, but the default Swift Build engine does not search it.
swift_test=(swift test)
plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
[[ -d $plugins ]] && swift_test+=(-Xswiftc -plugin-path -Xswiftc "$plugins")

step 'Swift tests'
# The replay measures whole-process writes, so it runs alone in its own step below.
env -u WRITEWAKE_RESOURCE_TEST "${swift_test[@]}"

step 'Companion tests'
"${swift_test[@]}" --package-path companion

step 'Release build'
swift build -c release
bin="$(swift build -c release --show-bin-path)"

step 'Shell syntax'
# Tracked scripts only: local untracked helpers in tools/ are not part of the gate.
scripts=()
while IFS= read -r script; do scripts+=("${script#tools/}"); done < <(git ls-files 'tools/*.sh')
for script in "${scripts[@]}"; do bash -n "tools/$script"; done
bash tools/test-install.sh
bash tools/test-coalition.sh
if command -v shellcheck > /dev/null; then (cd tools && shellcheck -x -s bash -S warning "${scripts[@]}"); else skipped+=('ShellCheck (not installed)'); fi

step 'CLI integration'
bash tools/test-cli.sh "$bin/writewake"

step 'First run'
bash tools/test-first-run.sh "$bin/writewake"

step "Standalone archive $version"
log=$(mktemp "${TMPDIR:-/tmp}/writewake-package.XXXXXXXX")
trap 'rm -f "$log"' EXIT
bash tools/package-local.sh "$version" | tee "$log"
output=$(sed -n 's/^Output: //p' "$log")
shasum -a 256 -c "$output/inputs.sha256"
bash tools/test-cli.sh "$output/extracted/writewake"

if [[ -n ${WRITEWAKE_PREVIOUS:-} ]]; then
    step 'Upgrade from previous build'
    bash tools/test-standalone.sh "$WRITEWAKE_PREVIOUS" "$output/extracted/writewake"
else
    skipped+=('Upgrade test (set WRITEWAKE_PREVIOUS)')
fi

if [[ ${WRITEWAKE_RESOURCE_TEST:-} == 1 ]]; then
    step 'Resource replay'
    WRITEWAKE_RESOURCE_TEST=1 "${swift_test[@]}" --filter boundedResourceExperiment
else
    skipped+=('Resource replay (set WRITEWAKE_RESOURCE_TEST=1)')
fi

step 'Passed'
echo "Archive: $output"
for item in ${skipped[@]+"${skipped[@]}"}; do echo "Skipped: $item"; done
