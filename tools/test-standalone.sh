#!/bin/bash
# Validation only. No install destination argument. Use two reviewed local builds.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[[ $# == 2 && $EUID != 0 && $EUID == "$UID" ]] || {
    echo 'Usage as regular user: bash tools/test-standalone.sh PREVIOUS_WRITEWAKE CURRENT_WRITEWAKE' >&2
    exit 2
}
resolve_binary() {
    [[ $1 == */writewake && -f $1 && -x $1 && ! -L $1 ]] || return 1
    (cd "$(dirname "$1")" && printf '%s/writewake\n' "$(pwd -P)")
}
previous=$(resolve_binary "$1")
candidate=$(resolve_binary "$2")
cd "$(dirname "$0")/.."
root=$PWD
for source in "$previous" "$candidate"; do
    codesign --verify --strict "$source"
    [[ $(stat -f %u "$source") == "$UID" ]]
done
if cmp -s "$previous" "$candidate"; then
    echo 'Use two different builds for the upgrade test.' >&2
    exit 2
fi
mkdir -p "$root/.build"
work=$(mktemp -d "$root/.build/standalone.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
home="$work/Fixture Home"
bin="$home/Private Tools"
state="$home/Library/Application Support/SSD Sentinel"
db="$state/history.sqlite3"
target="$bin/writewake"
legacy="$bin/ssd-sentinel"
mkdir -p "$bin" "$work/temp"
cd "$home"
clean() {
    /usr/bin/env -i HOME="$home" TMPDIR="$work/temp" LC_ALL=C NO_COLOR=1 PATH="$bin:$PATH" "$@"
}
# A new noninteractive shell avoids inherited aliases, functions and command caching.
locate() { clean /bin/bash --noprofile --norc -c 'command -v "$1"' bash "$1"; }
check_install() {
    [[ $(locate writewake) == "$target" && $(locate ssd-sentinel) == "$legacy" ]]
    [[ $(stat -f '%u:%Lp' "$target") == "$UID:700" && ! -L $target ]]
    [[ -L $legacy && $(readlink "$legacy") == writewake ]]
    cmp "$1" "$target"
    codesign --verify --strict "$target"
    clean writewake --version --json > "$work/version"
    clean "$1" --version --json | cmp - "$work/version"
    clean writewake --version
    clean ssd-sentinel --version --json | cmp - "$work/version"
    clean writewake --help > "$work/help"
    clean writewake doctor --help > "$work/installed-doctor"
    clean "$1" doctor --help | cmp - "$work/installed-doctor"
    clean writewake setup > "$work/setup"
}
# Fail closed on an unexpected target. Copy and verify beside the live filename.
replace_fixture() {
    [[ -L $legacy && $(readlink "$legacy") == writewake ]] || return 1
    [[ -f $target && ! -L $target && $(stat -f '%u:%Lp' "$target") == "$UID:700" ]] || return 1
    cmp -s "$1" "$target" || return 1
    local staged
    staged=$(mktemp "$bin/.next.XXXXXXXX") || return 1
    install -m 700 "$2" "$staged" || return 1
    cmp -s "$2" "$staged" && codesign --verify --strict "$staged" || return 1
    mv -f "$staged" "$target"
}
check_data() {
    cmp "$work/baseline" "$db"
    [[ $(sqlite3 -bail -readonly "$db" 'PRAGMA quick_check;') == ok ]]
    [[ $(sqlite3 -bail -readonly "$db" "SELECT value FROM metadata WHERE key='diagnostics_paused'") == 1 ]]
    [[ $(ls -A "$state") == history.sqlite3 ]]
    [[ ! -e "$home/Library/LaunchAgents" && ! -e "$home/Library/Application Support/SSD Sentinel Pilot" ]]
    cmp "$work/unrelated" "$bin/unrelated"
}
check_queries() {
    clean writewake export --state "$state" | cmp - "$work/export"
    clean ssd-sentinel history --state "$state" --json | cmp - "$work/report"
    clean writewake incidents --state "$state" --json | cmp - "$work/incidents"
    clean ssd-sentinel top --state "$state" --json | cmp - "$work/top"
    clean writewake anomalies --state "$state" --json | cmp - "$work/anomalies"
    clean writewake inspect 00000000-0000-4000-8000-000000000002 --state "$state" --json | cmp - "$work/incident"
    check_data
}

# No user installation path or persistent shell configuration is used.
printf 'untouched\n' > "$work/unrelated"
cp "$work/unrelated" "$bin/unrelated"
install -m 700 "$previous" "$target"
ln -s writewake "$legacy"
check_install "$previous"
clean writewake --state "$state" --json > "$work/empty"
[[ ! -e $state ]]
clean writewake import "$root/Examples/smartctl-checkpoint.json" --device synthetic --state "$state" >/dev/null
clean writewake pause --state "$state" >/dev/null
sqlite3 -bail "$db" <<'SQL'
WITH samples(t,u) AS (VALUES(300,'1000'),(600,'1200'))
INSERT INTO measurements(machine,device,source,timestamp,payload)
SELECT value,'synthetic','live',t,json_object('machine',value,'device','synthetic','source','live',
  'time',t*1000,'boot','fixture','continuous',t*1000000000,'awake',t*1000000000,
  'smart',json_object('exitStatus',0,'warnings',json_array(),'counters',json_object('data_units_written',u)))
FROM samples,metadata WHERE key='machine' ORDER BY t;
INSERT INTO native_windows(timestamp,payload) VALUES(600,json_object(
  'start',540000,'end',600000,'frames',2,'observedProcessWriteBytes','0',
  'latestCoverage',json_object('listed',1,'readable',1,'comparable',1,'deniedSystem',0,'deniedOtherUser',0,
  'deniedCurrentUser',0,'deniedUnknownOwner',0,'disappeared',0,'otherFailures',0,'truncated',json('false'),
  'withoutPriorSnapshot',0,'counterResets',0),'contributors',json_array()));
INSERT INTO anomalies
SELECT '00000000-0000-4000-8000-000000000001',600,json_object('id','00000000-0000-4000-8000-000000000001',
  'machine',value,'reason','fixture','thresholdBytesPerSecond',1,'preceding',json_array(),
  'triggering',json_object('time',600000,'coverage',json_extract(payload,'$.latestCoverage'),
  'observedProcessWriteBytes','0','processes',json_array(),'block',json_array()))
FROM metadata,native_windows WHERE key='machine';
INSERT INTO incidents VALUES('00000000-0000-4000-8000-000000000002',NULL,620,
'{"id":"00000000-0000-4000-8000-000000000002","time":620000,"disposition":"fixture","hostIntervals":{},"limitations":["synthetic"]}');
SQL
cp "$db" "$work/baseline"
clean writewake anomalies --state "$state" --json > "$work/anomalies"
clean writewake inspect 00000000-0000-4000-8000-000000000002 --state "$state" --json > "$work/incident"
grep -q synthetic "$work/incident"
clean writewake export --state "$state" > "$work/export"
clean writewake history --state "$state" --json > "$work/report"
clean writewake incidents --state "$state" --json > "$work/incidents"
clean writewake top --state "$state" --json > "$work/top"
grep -q '"frames":2' "$work/top"
grep -q '"observedWriteBytes":"102400000"' "$work/report"
grep -q '00000000-0000-4000-8000-000000000001' "$work/incidents"
check_queries
echo 'PASS private PATH install, both command names and synthetic history'
if replace_fixture "$candidate" "$previous"; then exit 1; fi
unlink "$legacy"
ln -s unrelated "$legacy"
if replace_fixture "$previous" "$candidate"; then exit 1; fi
[[ $(readlink "$legacy") == unrelated ]]
unlink "$legacy"
ln -s writewake "$legacy"
mv "$target" "$work/verified"
ln -s "$work/verified" "$target"
if replace_fixture "$previous" "$candidate"; then exit 1; fi
[[ -L $target ]]
unlink "$target"
mv "$work/verified" "$target"
install -m 700 "$candidate" "$bin/.interrupted"
check_install "$previous"
check_queries
unlink "$bin/.interrupted"
replace_fixture "$previous" "$candidate"
check_install "$candidate"
check_queries
clean writewake uninstall > "$work/removal-help"
check_install "$candidate"
echo 'PASS unexpected target refusal, interrupted staging, upgrade and guidance'
replace_fixture "$candidate" "$previous"
check_install "$previous"
check_queries
replace_fixture "$previous" "$candidate"
check_install "$candidate"
check_queries
echo 'PASS rollback and repeat upgrade'
# Remove only files the fixture installed. An unrelated command must survive.
[[ $(readlink "$legacy") == writewake ]]
cmp "$candidate" "$target"
unlink "$legacy"
unlink "$target"
[[ $(ls -A "$bin") == unrelated ]]
for name in writewake ssd-sentinel; do
    if location=$(locate "$name"); then [[ $location != "$bin/"* ]]; fi
done
check_data
echo 'PASS removal, preserved database bytes, configuration and unrelated files'
install -m 700 "$candidate" "$target"
ln -s writewake "$legacy"
check_install "$candidate"
check_queries
echo 'PASS reinstall and read-only recovery'
