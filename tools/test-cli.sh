#!/bin/bash
# Offline integration checks. Every stateful invocation uses a private test directory.
set -eu -o pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
bin=$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")
reference=
if [[ $# == 2 ]]; then reference=$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2"); fi
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/ssd-cli.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
state="$work/state"
db="$state/history.sqlite3"
"$bin" -h > "$work/help"
"$bin" --help | cmp - "$work/help"
for command in overview events investigate apps health history top doctor devices sample status report processes anomalies incidents inspect watch capture \
    pause resume export import backup prune pilot-health pilot-reset pilot-prepare pilot-trust process-probe trace-summary version; do
    "$bin" "$command" -h --state "$state" > "$work/sub"
    "$bin" help "$command" | cmp - "$work/sub"
    grep -q "writewake $command" "$work/sub"
done
version=$("$bin" --version)
subcommand=$("$bin" version)
[[ $version == "writewake "?* && $version == "$subcommand" ]]
"$bin" capture --version --state "$state" > "$work/out" 2> "$work/error" && exit 1
"$bin" --state "$state" > "$work/empty"
grep -q 'no history' "$work/empty"
id=00000000-0000-4000-8000-000000000001
for topic in setup uninstall; do
    "$bin" "$topic" | grep 'This command'
done
reject_queries() {
    for query in status history report processes top anomalies incidents inspect export health events investigate apps; do
        set -- "$query"
        if [[ $query == inspect ]]; then set -- inspect "$id"; fi
        if "$bin" "$@" --state "$state" --json > "$work/out" 2> "$work/error"; then
            echo "Unexpected success for $query" >&2
            exit 1
        fi
        [[ ! -s $work/out && -s $work/error ]]
    done
}
# Health, like overview, accepts an absent database.
for query in status history report processes top anomalies incidents inspect export events investigate apps; do
    set -- "$query"
    if [[ $query == inspect ]]; then set -- inspect "$id"; fi
    if "$bin" "$@" --state "$state" --json > "$work/out" 2> "$work/error"; then exit 1; fi
    grep -q 'No history found' "$work/error"
done
[[ ! -e $state ]]
if "$bin" overview --bad --state "$state" > "$work/out" 2> "$work/error"; then exit 1; else [[ $? == 1 ]]; fi
[[ ! -s $work/out && ! -e $state ]]
grep -q 'overview --help' "$work/error"
for cmd in sample capture pause resume prune import watch; do
    if "$bin" "$cmd" --bad --state "$state" --json > "$work/out" 2> "$work/error"; then exit 1; fi
    [[ ! -s $work/out && -s $work/error && ! -e $state ]]
done
if "$bin" watch --interval 0 --state "$state" > "$work/out" 2> "$work/error"; then exit 1; fi
[[ ! -e $state ]]
"$bin" import Examples/smartctl-checkpoint.json --device archived-ssd --state "$state" --json > "$work/import"
"$bin" overview --state "$state" | grep 'checkpoint only'
sqlite3 -bail "$db" <<'SQL'
WITH sample(t,u,tick) AS (
  VALUES(unixepoch()-330,'10000',1000000000),(unixepoch()-30,'10400',301000000000))
INSERT INTO measurements(machine,device,source,timestamp,payload)
SELECT 'fixture','example-ssd','live',t,json_object('machine','fixture','device','example-ssd',
  'time',t*1000,'source','live','boot','fake','continuous',tick,'awake',tick,
  'smart',json_object('counters',json_object('data_units_written',u,'percentage_used','3','temperature','34'),
    'model','Synthetic NVMe','passed',json('true'),'exitStatus',4,'warnings',json_array('Optional log unavailable')))
FROM sample;
INSERT INTO native_windows(timestamp,payload) VALUES(unixepoch(),json_object(
  'start',(unixepoch()-60)*1000,'end',unixepoch()*1000,'frames',2,'observedProcessWriteBytes','2500000',
  'qualifiedBlockDevices',json_array('example-ssd'),
  'latestCoverage',json_object('listed',12,'readable',10,'comparable',9,'deniedSystem',2,'deniedOtherUser',0,
  'deniedCurrentUser',0,'deniedUnknownOwner',0,'disappeared',0,'otherFailures',0,'truncated',json('false'),
  'withoutPriorSnapshot',1,'counterResets',0),
  'contributors',json_array(json_object('pid',42,'start',100,'name','Example Editor','observedReadBytes','0',
  'observedWriteBytes','2500000'))));
INSERT INTO anomalies
SELECT '00000000-0000-4000-8000-000000000001',unixepoch(),json_object(
 'id','00000000-0000-4000-8000-000000000001','machine','fixture','reason','block-burst',
 'thresholdBytesPerSecond',1000,'preceding',json_array(),'triggering',json_object(
 'time',unixepoch()*1000,'coverage',json_extract(payload,'$.latestCoverage'),
 'observedProcessWriteBytes','2500000','processes',json_array(),'block',json_array()))
FROM native_windows;
SQL
# Exercise the text renderers without changing the main fixture.
(
    state="$work/periods"
    mkdir "$state"
    cp "$db" "$state/history.sqlite3"
    db="$state/history.sqlite3"
    sqlite3 -bail "$db" <<'SQL'
DELETE FROM anomalies;
DELETE FROM measurements;
UPDATE native_windows SET payload=json_set(payload,'$.activity',json_object(
  'ends',json_array(30,60),'awake',json_array(30,30),'ssd',json_array(0,0),'swap',json_array(0,0),
  'ssdBytes',0,'swapBytes',0,'attributedBytes',1000000,
  'sources',json_array(json_object('name','Editor','kind','app','writtenBytes',1000000,'series',json_array(500,500)))));
SQL
    "$bin" investigate --last 1h --state "$state" > "$work/idle"
    grep -q 'Editor' "$work/idle"
    ! grep -q 'Not matched' "$work/idle" || exit 1
    sqlite3 "$db" "UPDATE native_windows SET payload=json_set(payload,
        '$.activity.sources',json_array(),'$.activity.ssd',json_array(1000,1000),
        '$.activity.swap',json_array(500,500),'$.activity.ssdBytes',2000000,'$.activity.swapBytes',1000000)"
    "$bin" apps --state "$state" > "$work/swap"
    grep -q 'Memory swapping' "$work/swap"
    sqlite3 -bail "$db" <<'SQL'
-- Each real batch retains at most twelve writers. Spread fifteen over three minutes.
WITH batches(n) AS (VALUES(1),(2),(3)), writers(i) AS (VALUES(1),(2),(3),(4),(5))
INSERT INTO native_windows(timestamp,payload)
SELECT timestamp-60*n, json_set(payload,
 '$.start',(timestamp-60*n-60)*1000,'$.end',(timestamp-60*n)*1000,
 '$.activity.swap',json_array(0,0),'$.activity.swapBytes',0,
 '$.activity.ssd',json_array(2500,2500),'$.activity.ssdBytes',5000000,'$.activity.attributedBytes',5000000,
 '$.activity.sources',(SELECT json_group_array(json_object('name','App '||((n-1)*5+i),'kind','app',
 'writtenBytes',1000000,'series',json_array(500,500))) FROM writers))
FROM native_windows CROSS JOIN batches ORDER BY n DESC;
DELETE FROM native_windows WHERE timestamp=(SELECT max(timestamp) FROM native_windows);
SQL
    "$bin" overview --state "$state" > "$work/many"
    grep -q 'Everything else.*9[.]00 MB' "$work/many"
    ! grep -q 'Not matched' "$work/many" || exit 1
    # A bare end time belongs to the start date or its next calendar day.
    sqlite3 -bail "$db" <<'SQL'
DELETE FROM native_windows;
WITH offsets(s) AS (VALUES(-300),(0),(300),(330),(600)), times(t) AS (
    SELECT unixepoch('now','start of day','-7 days')+s FROM offsets)
INSERT INTO measurements(machine,device,source,timestamp,payload)
SELECT 'fixture','ssd','live',t,json_object('machine','fixture','device','ssd','source','live','boot','fixture',
 'time',t*1000,'continuous',t*1000000000,'awake',t*1000000000,
 'smart',json_object('exitStatus',0,'warnings',json_array(),'counters',json_object('data_units_written',CAST(t AS TEXT))))
FROM times ORDER BY t;
SQL
    day=$(sqlite3 "$db" "SELECT date(min(timestamp),'unixepoch') FROM measurements")
    for end in 00:05 00:05:30; do
        "$bin" investigate --utc --state "$state" --from "$day 23:55" --to "$end" --json |
            perl -MJSON::PP -0777 -e '
                my $r=decode_json(<STDIN>);
                my $expected = $ARGV[0] eq "00:05" ? 600000 : 630000;
                die "wrong midnight range for $ARGV[0]" unless $r->{end}-$r->{start} == $expected;
            ' "$end"
    done
)
shasum -a 256 "$db" > "$work/before"
"$bin" overview --details --state "$state" > "$work/human"
cat "$work/human"
grep -q '204.80 MB' "$work/human"
grep -q 'Example Editor' "$work/human"
grep -q 'partial' "$work/human"
grep -q 'block-burst' "$work/human"
# The default page answers in plain words and points to the next command.
"$bin" --state "$state" > "$work/page"
cat "$work/page"
grep -q 'Your SSD is healthy' "$work/page"
grep -q '205 MB' "$work/page"
grep -q 'Example Editor' "$work/page"
grep -q 'Monitoring is off' "$work/page"
grep -q 'writewake apps' "$work/page"
for page in 'overview --details' overview events apps 'investigate --last 1h' status history doctor; do
    # shellcheck disable=SC2086
    COLUMNS=38 NO_COLOR=1 "$bin" $page --state "$state" > "$work/narrow"
    perl -CSD -ne 'die "bad width/style" if /\e/ || length > 39' "$work/narrow"
done
grep -q '205 MB in 5 minutes' <<< "$("$bin" investigate --last 1h --utc --state "$state")"
grep -q '2.50 MB' <<< "$("$bin" apps 'example editor' --state "$state")"
for bad in 'investigate nonsense' 'investigate latest' 'investigate --last 5x' 'investigate --to 10:00' 'apps nobody' 'events --days 0'; do
    # shellcheck disable=SC2086
    if "$bin" $bad --state "$state" > "$work/out" 2> "$work/error"; then exit 1; fi
    [[ ! -s $work/out && -s $work/error ]]
done
"$bin" --json --state "$state" > "$work/overview"
printf 'writewake-pilot-v1\n' > "$state/.pilot-state"
"$bin" pilot-health --state "$state" > "$work/pilot"
"$bin" overview --json --state "$state" > "$work/managed"
[[ ! -e $state/watch.lock && ! -e $state/pilot-health.json ]]
shasum -a 256 -c "$work/before"
for command in status report processes incidents export anomalies events apps summary; do
    "$bin" "$command" --json --state "$state" > "$work/$command"
done
"$bin" investigate --last 1h --json --state "$state" > "$work/investigate"
"$bin" inspect "$id" --state "$state" --json > "$work/inspect"
"$bin" history --state "$state" --json | cmp - "$work/report"
"$bin" top --state "$state" --json | cmp - "$work/processes"
"$bin" health --state "$state" | grep 'Synthetic NVMe'
"$bin" backup "$work/backup.sqlite3" --state "$state"
[[ $(sqlite3 -readonly "$work/backup.sqlite3" 'PRAGMA quick_check; SELECT count(*) FROM measurements') == $'ok\n3' ]]
mkdir "$work/compact" "$work/legacy"
"$bin" backup "$work/compact/history.sqlite3" --compact --state "$state"
"$bin" backup "$work/legacy/history.sqlite3" --legacy --state "$work/compact"
for copy in compact legacy; do
    expected=6
    if [[ $copy == legacy ]]; then expected=5; fi
    [[ $(sqlite3 -readonly "$work/$copy/history.sqlite3" 'PRAGMA user_version') == "$expected" ]]
    for query in report processes incidents export anomalies; do
        "$bin" "$query" --json --state "$work/$copy" | cmp - "$work/$query"
    done
    "$bin" inspect "$id" --state "$work/$copy" --json | cmp - "$work/inspect"
done
if "$bin" backup "$work/conflict" --legacy --compact --state "$state" 2>/dev/null; then exit 1; fi
[[ ! -e $work/conflict ]]
"$bin" export --format csv --state "$state" > "$work/export.csv"
grep -q 'example-ssd' "$work/export.csv"
(umask 022; "$bin" export --state "$state" > "$work/export-shared.json")
[[ $(stat -f %Lp "$work/export-shared.json") == 600 ]]
shasum -a 256 -c "$work/before"
for suffix in -journal -shm -wal; do [[ ! -e $db$suffix ]]; done
"$bin" --help --json > "$work/guide"
"$bin" --version --json > "$work/version"
perl -MJSON::PP - "$work" <<'PERL'
use strict;
use warnings;
my %data;
for my $key (qw(import overview status report processes incidents export anomalies guide version pilot managed events apps summary investigate)) {
    open my $fh, '<', "$ARGV[0]/$key" or die $!;
    local $/;
    $data{$key}=decode_json(scalar <$fh>);
}
die unless $data{import}{inserted} == 1 && $data{overview}{writers}{contributors}[0]{writtenBytes} eq '2500000';
die unless $data{overview}{recentAnomalies}[0]{disposition} eq 'block-burst';
my ($live)=grep { $_->{device} eq 'example-ssd' } @{$data{report}};
die unless $live->{observedWriteBytes} eq '204800000' && $live->{intervals}[0]{wallSeconds} == 300;
die unless ref($data{status}) eq 'ARRAY' && $data{processes}{frames} == 2;
die unless $data{incidents}[0]{id} && $data{export}{version} == 1 && @{$data{export}{measurements}} == 3;
die unless ref($data{events}) eq 'ARRAY' && $data{apps}[0]{writtenBytes} == 2500000;
die unless $data{summary}{version} == 1 && $data{summary}{last24HoursBytes} == 204800000 && $data{summary}{monitor}{state} eq 'stopped';
die unless $data{investigate}{version} == 1 && $data{investigate}{writtenBytes} == 204800000
    && !$data{investigate}{coverage}{completeAttribution};
die unless $data{guide}{report}{description} && $data{version}{version};
die unless $data{pilot}{status} eq 'stopped' && !$data{pilot}{watcherHoldsLock} &&
    $data{pilot}{smartFreshness} eq 'unknown-clock' && $data{pilot}{nativeFreshness} eq 'unknown-clock' &&
    defined $data{pilot}{storageWarning} && $data{pilot}{health}{storageBytes} > 0;
die unless $data{managed}{monitoring} =~ /^pilot stopped/;
PERL
if [[ -n $reference ]]; then
    for command in status report processes incidents export anomalies; do
        "$reference" "$command" --json --state "$state" | cmp - "$work/$command"
    done
    "$reference" pilot-health --state "$state" | cmp - "$work/pilot"
    "$reference" inspect "$id" --state "$state" --json | cmp - "$work/inspect"
    echo 'PASS: eight legacy JSON responses match the supplied reference binary byte for byte'
fi
sqlite3 "$db" "UPDATE measurements SET payload=json_remove(CAST(payload AS TEXT),'$.smart')
  WHERE id=(SELECT max(id) FROM measurements);"
"$bin" --state "$state" > /dev/null
"$bin" overview --details --state "$state" > "$work/missing"
grep -q 'Missing write counters in 1 attempts' "$work/missing"
grep -q 'Lifetime host writes  unavailable' "$work/missing"
sqlite3 "$db" "UPDATE measurements SET timestamp=id,payload=json_set(CAST(payload AS TEXT),'$.time',id*1000,
  '$.smart',json_object('counters',json('{}'),'warnings',json('[]'),'exitStatus',2)) WHERE source='live';"
"$bin" --state "$state" > /dev/null
"$bin" overview --details --state "$state" > "$work/stale"
grep -q 'stale' "$work/stale"
grep -q 'unsupported or unavailable' "$work/stale"
# A live partial row between usable endpoints must change the old, incorrect report.
sqlite3 -bail "$db" <<'SQL'
DELETE FROM measurements;
WITH fixture(tick,units,awake) AS (VALUES(0,100,0),(150,NULL,150),(300,500,300),(600,510,600),(1200,710,610),(1500,3,910))
INSERT INTO measurements(machine,device,source,timestamp,payload)
SELECT 'lab','A','live',tick,json_object('machine','lab','device','A','source','live','boot','b',
 'time',tick*1000,'continuous',tick*1000000000,'awake',awake*1000000000,
 'smart',json_object('exitStatus',4,'warnings',json_array(),'counters',
 json_patch(json_object('host_reads',cast(tick as text)),json_object('data_units_written',cast(units as text)))))
FROM fixture ORDER BY tick;
INSERT INTO measurements(machine,device,source,timestamp,payload)
SELECT 'lab','B','live',timestamp,json_set(payload,'$.device','B') FROM measurements WHERE timestamp=300;
SQL
"$bin" history --json --state "$state" > "$work/bridge"
"$bin" history --state "$state" > "$work/bridge-human"
grep -q '312.32 MB' "$work/bridge-human"
perl -MJSON::PP -0777 -ne '
    my ($a,$b) = @{decode_json($_)};
    die unless $a->{observedWriteBytes} eq "312320000" && @{$a->{intervals}} == 4;
    die if defined $a->{intervals}[0]{writeBytesPerSecond} || defined $a->{intervals}[2]{writeBytesPerSecond};
    die unless abs($a->{qualifiedPeakBytesPerSecond} - 5120000/300) < 0.01;
    die if defined $b->{observedWriteBytes};
' "$work/bridge"
if [[ -n $reference ]]; then
    "$reference" report --json --state "$state" > "$work/old"
    # References predating the partial-counter correction use the historical total.
    expected=${REFERENCE_WRITE_BYTES:-107520000}
    [[ $expected == 107520000 || $expected == 312320000 ]]
    EXPECTED="$expected" perl -MJSON::PP -0777 -ne 'die unless decode_json($_)->[0]{observedWriteBytes} eq $ENV{EXPECTED}' "$work/old"
fi
"$bin" export --state "$state" > "$work/archive"
"$bin" import "$work/archive" --state "$work/imported" >/dev/null
"$bin" history --state "$work/imported" --json | perl -MJSON::PP -0777 -ne '
    my $a = decode_json($_)->[0];
    die unless $a->{importedCheckpoints} == 6 && !defined $a->{observedWriteBytes};
'
sqlite3 "$db" "DELETE FROM measurements; DELETE FROM native_windows; DELETE FROM anomalies;"
for query in status history anomalies incidents health; do
    [[ $("$bin" "$query" --state "$state" --json) == '[]' ]]
done
sqlite3 -bail "$db" <<'SQL'
WITH samples(t,u,session) AS (VALUES
    (100,'1','00000000-0000-4000-8000-000000000001'),
    (242,'5001','00000000-0000-4000-8000-000000000002'))
INSERT INTO measurements(machine,device,source,timestamp,payload)
SELECT 'fixture','ssd','live',t,json_object('machine','fixture','device','ssd',
 'source','live','boot','fixture','collectorSession',session,'time',t*1000,
 'continuous',t*1000000000,'awake',t*1000000000,
 'smart',json_object('exitStatus',0,'warnings',json_array(),'counters',json_object('data_units_written',u)))
FROM samples ORDER BY t;
SQL
"$bin" history --state "$state" --json | perl -MJSON::PP -0777 -ne '
    my $d = decode_json($_)->[0];
    die unless $d->{observedWriteBytes} eq "2560000000" && !defined $d->{qualifiedPeakBytesPerSecond}
      && $d->{intervals}[0]{flags}[0] eq "collector session changed";
'
"$bin" history --state "$state" | grep 'collector session changed'
"$bin" export --state "$state" > "$work/session"
"$bin" import "$work/session" --state "$work/reimport" >/dev/null
"$bin" export --state "$work/reimport" | perl -MJSON::PP -0777 -ne '
    my $rows = decode_json($_)->{measurements};
    die unless @$rows == 2 && $rows->[0]{collectorSession} ne $rows->[1]{collectorSession}
      && !grep { $_->{source} ne "writewake-export" } @$rows;
'
echo 'PASS: session boundary, aggregate volume and archive round trip'
sqlite3 "$db" 'PRAGMA journal_mode=WAL;'
reject_queries
[[ ! -e $db-shm && ! -e $db-wal ]]
sqlite3 "$db" "PRAGMA journal_mode=DELETE; PRAGMA user_version=4;"
reject_queries
if "$bin" --state "$state" --json > "$work/out" 2> "$work/error"; then exit 1; fi
[[ ! -s $work/out && $(sqlite3 -readonly "$db" 'PRAGMA user_version;') == 4 ]]
echo 'PASS: offline help, version, read-only overview, widths, error channels, data states and JSON contracts'

# Exercise the real checkpoint writer with a stopped, isolated fixture only.
pilot="$(cd "$work" && pwd -P)/checkpoint"
"$bin" pilot-prepare --state "$pilot" >/dev/null
checkpoint="$pilot/pilot-health.json"
"$bin" pilot-reset --state "$pilot"
[[ $(stat -f '%Lp' "$checkpoint") == 600 ]]
find "$pilot" -print | LC_ALL=C sort > "$work/files"
for _ in 1 2 3; do
    # Existing schema, with a retained counter and a resettable failure.
    perl -MJSON::PP -0777 -i -pe '
        my $h = decode_json($_);
        $h->{nativeFailures}=7;
        $h->{persistenceFailures}=2;
        $_=encode_json($h)' "$checkpoint"
    cp "$checkpoint" "$work/prior"
    chmod 500 "$pilot"
    result=0
    "$bin" pilot-reset --state "$pilot" > "$work/out" 2> "$work/error" || result=$?
    chmod 700 "$pilot"
    [[ $result == 1 && -s $work/error && ! -s $work/out ]]
    cmp "$work/prior" "$checkpoint"
    find "$pilot" -print | LC_ALL=C sort | cmp - "$work/files"
    "$bin" pilot-reset --state "$pilot"
    perl -MJSON::PP -0777 -ne '
        my $h=decode_json($_);
        die unless $h->{nativeFailures}==7 && defined $h->{persistenceFailures}
            && $h->{persistenceFailures}==0' "$checkpoint"
    [[ $(stat -f '%Lp' "$checkpoint") == 600 ]]
    find "$pilot" -print | LC_ALL=C sort | cmp - "$work/files"
done
echo 'PASS: private checkpoint replacement, failed save, unchanged prior bytes and recovery'

# Homebrew service mode: errors exit 0 (no launchd loop); a replaced executable exits 75 (launchd restarts it).
result=0
"$bin" watch --launchd --interval 0 --state "$work/service" > /dev/null 2>&1 || result=$?
[[ $result == 0 ]]
# Fail both the first write and its final retry while the executable is replaced.
"$bin" pause --state "$work/service" > /dev/null
sqlite3 -bail "$work/service/history.sqlite3" "CREATE TRIGGER full BEFORE INSERT ON native_windows
    BEGIN SELECT RAISE(FAIL,'fixture full'); END;"
cp "$bin" "$work/ww"
"$work/ww" watch --launchd --quiet --interval 15 --state "$work/service" 2> "$work/service.err" &
watcher=$!
(sleep 60; kill "$watcher" 2> /dev/null) &
guard=$!
for ((i=0; i<100; i++)); do
    if grep -q 'fixture full' "$work/service.err"; then break; fi
    sleep 0.1
done
cp "$bin" "$work/ww.new" && mv -f "$work/ww.new" "$work/ww"
result=0
wait "$watcher" || result=$?
kill "$guard" 2> /dev/null || true
[[ $result == 75 ]] || { cat "$work/service.err" >&2; exit 1; }
[[ $(grep -c 'fixture full' "$work/service.err") == 2 ]]
grep -q 'executable replaced' "$work/service.err"
echo 'PASS: service mode exits 0 on errors and 75 after an upgrade'
