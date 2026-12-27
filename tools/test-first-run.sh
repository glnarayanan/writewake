#!/bin/bash
# Native enumeration, synthetic histories and a private fixture provider only.
set -euo pipefail
umask 077
[[ $# == 1 && $UID == "$EUID" && $EUID != 0 ]] || exit 2
bin=$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/writewake-first.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
mkdir "$HOME" "$work/providers"
state="$work/absent"
db="$state/history.sqlite3"
query() {
    PATH="$work/providers" "$bin" "$@" --state "$state"
}
reject_discovery() {
    for name in doctor devices; do
        if query "$name" --json > "$work/out" 2> "$work/error"; then exit 1; fi
        [[ ! -s $work/out && -s $work/error ]]
    done
}
"$bin" setup > "$work/setup"
query overview --json > "$work/overview"
query doctor > "$work/missing"
grep -q 'Install' "$work/missing"
grep -q 'smartmontools' "$work/missing"
[[ $(query health --json) == '[]' ]]
for name in doctor devices; do
    if query "$name" --bad > "$work/out" 2> "$work/error"; then exit 1; fi
    query "$name" --json > "$work/$name"
    query "$name" > "$work/human"
    grep -q 'No history yet' "$work/human"
done
[[ ! -e $state ]]
perl -MJSON::PP -e '
    sub readjson { open my $f, "<", shift or die; local $/; decode_json(<$f>) }
    my ($doc,$devices) = map { readjson($_) } @ARGV;
    die unless $doc->{historyStatus} eq "absent" && !exists $doc->{sqliteIntegrity}
        && !$doc->{smartctlFound} && ref($devices) eq "ARRAY";
    die if grep { exists $_->{id} } (@$devices,@{$doc->{devices}});
    print "PASS absent history, ",scalar(@$devices)," physical devices, no persistent IDs\n";
' "$work/doctor" "$work/devices"
mkdir "$state"
cp Examples/smartctl-checkpoint.json "$work/providers/sample"
cat > "$work/providers/smartctl" <<'SMART'
#!/bin/sh
/bin/cat "${0%/*}/sample" || exit 1
exit 4
SMART
chmod 700 "$work/providers/smartctl"
query doctor --json > "$work/first"
[[ -z $(ls -A "$state") ]]
query import Examples/smartctl-checkpoint.json --device fixture >/dev/null
shasum -a 256 "$db" > "$work/digest"
query doctor --json > "$work/stored"
query devices --json > "$work/disks"
query devices --json > "$work/repeated"
perl -MJSON::PP -e '
    sub readjson { open my $f, "<", shift or die; local $/; decode_json(<$f>) }
    sub identities {
        my %by_name = map { $_->{bsdName} => $_->{id} } @{$_[0]};
        return JSON::PP->new->canonical->encode(\%by_name);
    }
    my ($first,$doc,$a,$b) = map { readjson($_) } @ARGV;
    die unless $first->{smartctlFound} && $first->{historyStatus} eq "absent";
    die if grep { exists $_->{id} } @{$first->{devices}};
    die unless $doc->{sqliteIntegrity} && !exists $doc->{historyStatus};
    die "SSD identities changed between queries\n" unless identities($a) eq identities($b)
        && identities($a) eq identities($doc->{devices});
    for my $result ($first,$doc) {
        die if grep { $_->{model} ne "Synthetic SSD" || $_->{exitStatus} != 4 } values %{$result->{smart}};
    }
    my @internal = grep { $_->{internalDrive} && $_->{solidState} } @$a;
    my @eligible = grep { length($_->{id}) } @internal;
    if ($ENV{WRITEWAKE_REQUIRE_SSD} eq "1") {
        my %ids = map { $_->{id} => 1 } @eligible;
        die "expected a distinct stable ID for every internal SSD\n" unless @internal && keys(%ids) == @internal;
    }
    for my $disk (@eligible) {
        die "missing fixture reading" unless $first->{smart}{$disk->{bsdName}} && $doc->{smart}{$disk->{bsdName}};
    }
    if (!@eligible) {
        print "SKIP positive identity and SMART checks (no eligible device)\n";
        exit 0;
    }
    print "PASS stable IDs ",scalar(grep { defined $_->{id} } @$a),
        ", synthetic SMART readings ", scalar(keys %{$doc->{smart}}),"\n";
' "$work/first" "$work/stored" "$work/disks" "$work/repeated"
shasum -a 256 -c "$work/digest" >/dev/null
[[ $(ls -A "$state") == history.sqlite3 ]]
sqlite3 "$db" 'PRAGMA user_version=4'
reject_discovery
[[ $(sqlite3 -readonly "$db" 'PRAGMA user_version') == 4 ]]
sqlite3 "$db" 'PRAGMA user_version=5; PRAGMA journal_mode=WAL;' >/dev/null
reject_discovery
[[ ! -e $db-wal && ! -e $db-shm ]]
sqlite3 "$db" "PRAGMA journal_mode=DELETE; DELETE FROM metadata WHERE key='salt';" >/dev/null
reject_discovery
[[ $(sqlite3 -readonly "$db" "SELECT count(*) FROM metadata WHERE key='salt'") == 0 ]]
echo 'PASS no initialization, no migration, WAL refused and no identity repair'
