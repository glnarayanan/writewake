# Experimental user LaunchAgent

Most users should run the Homebrew service instead. See [install.md](install.md). Never run both: stop one before starting the other.

The optional agent runs as `com.writewake.monitor`. Keep only one watcher per state directory. The standalone CLI needs no service. Review [security and privacy](../SECURITY.md) before staging.

These are proposed operator commands for review. Wait for explicit approval before any `launchctl bootstrap` or activation. Use a regular account. The pilot has an explicit state directory and SMART executable, 30-second native sampling, batched history commits every 15 minutes or when a rule fires, five-minute SMART sampling, 30-day diagnostic retention and a 100 MB state budget. Automatic diagnostics are disabled. The agent uses the login user's authority and starts no privileged subprocess.

## Stage and inspect

Build from the reviewed repository and specify an approved absolute smartctl path. Package-manager symlinks may be resolved only when every hop and its parents meet the trust checks. In particular, a group-writable Homebrew bin directory will fail. Review and explicitly supply the versioned executable under a trusted directory, such as the approved package's `Cellar/.../bin/smartctl` path. A provider upgrade that removes this path requires a newly reviewed stage. An ad-hoc signature verifies binary integrity and does not establish provenance.

```sh
swift build -c release
writewake="$(swift build -c release --show-bin-path)/writewake"
base="$HOME/Library/Application Support"
stage="$base/writewake Pilot Service"
state="$base/writewake Pilot"
printf 'Approved absolute smartctl executable path: '
IFS= read -r smartctl
tools/stage-launch-agent.sh "$writewake" "$smartctl" "$state" "$stage"
stage="$(cd "$stage" && pwd -P)"
state="$(cd "$state" && pwd -P)"
label=com.writewake.monitor
domain="gui/$(id -u)"
IFS= read -r selected < "$stage/current"
plist="$stage/releases/$selected/$label.plist"
program="$stage/releases/$selected/writewake"
plutil -lint "$plist"
plutil -p "$plist"
"$program" pilot-health --state "$state"
```

The staged generation is a complete binary/plist pair. The plist names its own executable. The stage publishes a new generation only after both files pass validation, using a rename of the `current` selection. Interrupted drafts can remain unpublished. Keep previous generations for rollback. A stage is bound to one pilot state. Preparation rejects any nonempty existing directory without a pilot marker, which protects historical and validation databases. Inspect user-owned paths and ACLs before approval. The trust policy rejects granting ACLs and group/other-writable paths, allows deny-only ACLs and root-owned sticky ancestors with protected descendants, and checks symlink target chains. These checks cover the pilot user's authority. Use a separate trust model for any elevated executable.

Group-writable executable paths or ancestors can fail trust checks. If necessary, use a reviewed, version-pinned copy in a private login-user directory. Review the source package, verify the copy and inspect linked libraries before staging. Keep the copy outside pilot state and refresh it through the same review when upgrading.

```sh
# Proposed only. Prepare a copy after approving its source package.
source_smartctl="$(command -v smartctl)"
provider_dir="$(mktemp -d "$HOME/Library/Application Support/writewake SMART.XXXXXXXX")"
/usr/bin/install -m 700 "$source_smartctl" "$provider_dir/smartctl"
/usr/bin/codesign --verify "$provider_dir/smartctl"
/usr/bin/otool -L "$provider_dir/smartctl"
"$writewake" pilot-trust --smartctl "$provider_dir/smartctl"
```

Supply the printed path at the staging prompt. Do not use this user-owned copy for privileged execution.

## Activate and inspect after approval

```sh
launchctl bootstrap "$domain" "$plist"
launchctl print "$domain/$label"
"$program" pilot-health --state "$state"
```

The health command reads a small atomic checkpoint, checks the state lock, and independently scans current state size. A held lock confirms a watcher is active. A healthy result additionally requires fresh, committed native and SMART measurements, no current error streaks, and storage below the warning threshold. Inspect the last heartbeat, collection errors and separate persistence errors. Exit-bit 4 SMART output still counts if usable NVMe write counters were committed.

Native and SMART limits are both 1,800 seconds of awake time, which allows one missed 15-minute commit. An observed sleep gap grants a post-wake window for fresh measurements. An unavailable boot identity reports clock freshness as unknown. A SMART capability limitation is reported as collection degradation and does not itself stop native monitoring.

There is no second monitoring service. The collector keeps native windows and SMART polls in memory and commits them every 15 minutes, after a wake and at a clean exit. It also commits the first measured interval and any interval that triggers a rule. It writes a health checkpoint with each commit and on health transitions. A crash loses at most the last 15 minutes of uncommitted samples. SMART counters are cumulative, so the next commit still covers the lost bytes, without the per-poll rates. It counts unexpected in-progress stops when a watcher next starts and latches at three within 15 minutes. Launchd may restart abnormal exits with 60-second throttling. Known unsafe startup errors and latched stops exit cleanly under the staged launchd mode to avoid restart loops. A failure before the binary starts cannot write a checkpoint and still needs operator inspection of launchd.

Storage accounting recursively counts the greater of logical and allocated size for each entry, including hidden files, journals, locks and diagnostics, and does not follow symlinks. The scan is bounded to 4,096 entries and fails closed on errors. The watcher warns at 80 MB and stops at 100 MB or after three consecutive persistence-failure attempts. The scan checks before and after collection. This is a stop-on-observation threshold, so external writes, an in-flight SQLite transaction and the final checkpoint may briefly exceed it. SQLite retains its separate main-file page budget. The watcher still prunes expired diagnostics in bounded batches and preserves SMART history. Put exports and backups outside the watched state directory. Review health at start and after the first SMART interval. Stop for an unresolved stale or unknown-clock state, a storage warning that keeps growing, a pause latch or repeated launch failures.

## Stop, recover, and roll back after approval

Before stopping, confirm `launchctl print` names the exact reviewed plist and program. Use the label for an intentional stop.

```sh
launchctl print "$domain/$label"
launchctl bootout "$domain/$label"
"$program" pilot-health --state "$state"
```

## Backup and recovery

Review [history formats](architecture.md#storage-and-continuity) before changing a selected generation. A fresh watcher creates schema 6. Existing schema 5 states stay on schema 5. An executable rollback cannot reverse a data-format change. Stop the exact service, preserve the complete original directory including sidecars, and verify a separate legacy snapshot with the earlier executable and its storage allowance before switching. Never overlay a snapshot on a live database or its sidecars.

Use the SQLite backup command while stopped if a backup is needed. The destination must be new. Store the verified backup in a private durable location outside the pilot state.

```sh
backup="$(mktemp -d "${TMPDIR:-/tmp}/writewake-pilot-backup.XXXXXXXX")"
"$program" backup "$backup/history.sqlite3" --state "$state"
sqlite3 -readonly "$backup/history.sqlite3" 'PRAGMA quick_check;'
```

Only after resolving a diagnosed safety condition, use `pilot-reset --state DIRECTORY` on a stopped pilot to clear the latch. This also clears failure and restart evidence. Never reset during a routine upgrade or backup.

## Upgrade and removal

Keep a known-good binary and plist together. A staged generation must be stopped before changing the selection. For upgrades inspect the loaded target, capture online and stopped baselines, compare configuration, then verify new commits and baseline retention against the stopped baseline. Do not point an unreviewed development binary at production state.

For rollback, stop the active release first. Choose a previously reviewed generation from this stage. Selection verifies its pair and state binding and preserves the existing database.

```sh
ls "$stage/releases"
printf 'Previously reviewed release name: '
IFS= read -r previous
plist="$(tools/select-pilot-release.sh "$stage" "$previous")"
program="$stage/releases/$previous/writewake"
plutil -lint "$plist"
plutil -p "$plist"
# After rollback approval
launchctl bootstrap "$domain" "$plist"
"$program" pilot-health --state "$state"
```

An older executable can reject a newer schema. Preserve the database and inspect a separate pre-upgrade backup if this happens. To unload and deselect the staged pilot, run `tools/uninstall-user-agent.sh "$stage"`. It refuses an ambiguous or mismatched loaded target and retains all release pairs and collected data. The explicit `pause` and `resume` commands control automatic diagnostics and do not stop measurement collection. In this pilot automatic diagnostics are already disabled.
