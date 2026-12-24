# Changelog

## 0.2.1 · Matching minutes

- `writewake investigate --last 2h`, or any period that starts partway through a five-minute reading, now compares apps with the same minutes as the total. 0.2.0 could show too many writes as "not matched to an app". Recorded data was not affected, so earlier periods show correctly after the update.

Upgrade with `brew update && brew upgrade writewake`. The service restarts itself.

## 0.2.0 · From monitoring to diagnosis

- `writewake` now answers first: is the SSD healthy, is today normal, who wrote most, when were the busy periods.
- New `writewake events` lists busy periods, with overlapping rule hits merged. `writewake investigate` explains one of them or any period: when, who, how much was memory swapping, similar periods, what stays unexplained and what to do. `writewake apps` ranks apps and shows one app's days.
- Writes are attributed to apps with their helpers, system services and memory swapping. In a test burst, 99.99% of the SSD's writes were matched. 0.1 missed services of other users and helpers that quit between samples.
- Incidents carry the time they happened. 0.1 ran SMART rules at the 15-minute save, so it could report a burst up to 19 minutes late beside unrelated processes.
- Sleep no longer causes smartctl timeouts, and two polls moments apart no longer raise a false alert.
- Monitoring status now works for the Homebrew service. 0.1 always said "unverified".
- A new watcher saves its first numbers after about five minutes instead of 15.
- Times are local and sizes readable. Add `--utc` for UTC. `writewake doctor` names a fix for each problem.
- `overview --json` now says `on` in its `monitoring` field while a watcher runs. It still starts with `unverified` otherwise.
- The previous overview is now `writewake overview --details`. JSON output of existing commands keeps its fields.
- The history format is unchanged. Older periods open in the new views with the detail they hold.
- An optional menu bar companion can be built from source. It is not part of this release.

Upgrade with `brew update && brew upgrade writewake`. The service restarts itself.

## 0.1.4 · Upgrade check fix

- The upgrade check compares the executable's device and inode as signed values. 0.1.3 converted the device number to an unsigned value, which would crash on a negative device ID. macOS internal disks use positive IDs, so 0.1.3 works in practice.

Upgrade with `brew update && brew upgrade writewake`. From 0.1.3 on, the service restarts itself after an upgrade.

## 0.1.3 · Restart the service on upgrade

- The Homebrew service now restarts itself after `brew upgrade`. The watcher checks its executable every sampling interval. When the file changes, it commits its samples and exits with status 75, and launchd starts the new version.
- `watch --launchd` now works without `--pilot`. Under it, failures exit 0, so launchd does not restart a watcher that refused to run.

Upgrade with `brew update && brew upgrade writewake`, then run `brew services restart writewake` once to load the new service definition. Later upgrades need no restart.

## 0.1.2 · Lowercase history folder

- Default history is now `~/Library/Application Support/writewake`. The first run renames an existing `Writewake` folder, unless a watcher still holds it. Until then, case-insensitive volumes (the macOS default) keep using the old folder.

Upgrade with `brew upgrade writewake` then `brew services restart writewake`, or rerun the install script and restart any watcher.

## 0.1.1 · Lower watcher writes

- The watcher commits native windows and SMART polls every 15 minutes, after a wake and at exit, instead of every minute. Replay projects its own writes fell from about 97 MB/day to about 3 MB/day, under the 5 MB/day target. A seven-day field run is still pending. A crash can lose up to 15 minutes of uncommitted samples.
- Pilot native and SMART freshness limits are now 1,800 seconds.
- Pruning rolls live SMART samples past retention up to the first and last sample of each UTC hour, where intervals are clean. Hour-aligned totals stay exact.
- When the main file reaches 75% of its allowance, pruning uses one-day retention until usage falls.
- `boundedResourceExperiment` now fails when a replayed watcher would write 5 MB/day or more.
- When the watcher cannot lock its history, the error now names the lock failure.
- Split a lock test that could fail on a busy Mac.

Upgrade with `brew upgrade writewake` then `brew services restart writewake`, or rerun the install script.

## 0.1.0 · First public release

Apple silicon, macOS 15 or later. Ad-hoc signed, not notarized.

- Install with Homebrew: `brew install glnarayanan/harbor/writewake`. The formula pulls in smartmontools.
- Run the watcher in the background with `brew services start writewake`. It restarts only after a crash and uses the default history.
- Or install only the CLI with the [install script](docs/install.md#install-script). It verifies the SHA-256 and code signature and installs into `~/.local/bin` without sudo. `--uninstall` removes it.
- Upgrading or uninstalling keeps history in `~/Library/Application Support/Writewake`.
- Known limit: continuous monitoring still exceeds the 5 MB/day write target. See the [README](README.md).

### Rename cleanup

- Removed the `ssd-sentinel` executable. Use `writewake`.
- Moved default history to `~/Library/Application Support/Writewake`. The first run moves an existing `SSD Sentinel` folder there, unless a watcher still holds it or the new folder exists.
- Renamed the pilot service to `com.writewake.monitor`, its staged executable to `writewake` and its state marker to `writewake-pilot-v1`. Stop an old pilot with `launchctl bootout gui/$(id -u)/org.ssd-sentinel.monitor`, then stage a fresh pilot state.
- Archive imports now tag checkpoints `writewake-export`. Rows imported earlier keep `sentinel-export`.
- Renamed the Swift modules to `WritewakeCore` and `WritewakeCLI`.

### Security

- `export` now sets a regular file on standard output to mode 0600. Shell redirects otherwise follow the shell umask, often 0644.
- SECURITY.md links straight to GitHub private vulnerability reporting and gives a fallback contact path.

### 0.1.0-alpha.5 · Local storage preview

- Use compact SQLite history for a watcher starting with no database. Retain FULL synchronization and the sampling, health and retention schedules.
- Preserve existing schema 5 histories in place. Add explicit forward and reverse conversions on backup copies. Read [storage guidance](docs/architecture.md#storage-and-continuity) before trying the preview.
- Allow stable concurrent snapshots in compact mode. Fail early on conflicting local rollback handles and apply backpressure when a reader blocks WAL recycling.
- Extend quota, recovery, snapshot and JSON compatibility checks. Sustained validation remains pending.

### 0.1.0-alpha.4 · Local candidate

- Exclude detected watcher boundaries from SMART rates, peaks and anomaly decisions. Preserve cumulative device evidence and session tags on export and reimport.
- Require complete multi-device SMART polling for pilot freshness. Retain recent failure times after recovery.
- Use smaller pages for new SQLite histories. Keep existing history layout, journal policy, synchronization, cadence and retention. Refuse missing history identity, occupied unversioned databases and orphan recovery files at new destinations.
- Validate command arguments earlier. Report partial standalone measurements and explain uncertain historical coverage.
- Record package input checksums alongside each local archive. Extend offline tests for session changes, quota failures, retention, backups and first use.

### Earlier development

- Made doctor and devices safe before history exists. Discovery reuses an existing identity read-only and withholds IDs on first use. Added isolated discovery checks.

- Introduced writewake with a temporary `ssd-sentinel` compatibility executable and unchanged storage and service identifiers.
- Preserved SMART volume across partial rows, suppressed interrupted rates and isolated storage inventory allocations. Added read-only reporting, health, top and history commands.

- Added Swift CLI, native device and system discovery, smartctl integration and SQLite history.
- Added SMART interval reporting and synthetic checkpoint import, plus JSON and CSV export.
- Added experimental short-interval process and physical block monitoring, compact historical process summaries and separate SMART and block anomaly evidence.
- Added deterministic anomaly rules, durable capture safeguards, incident inspection and bounded authorized filesystem trace capture.
- Added historical process grouping, a staged user LaunchAgent, SQLite backups and standalone lifecycle tests.

- Added a read-only 24-hour overview, command help, terminal-aware presentation and JSON compatibility checks.

writewake uses the macOS system interfaces and SQLite. [smartctl](https://github.com/smartmontools/smartmontools/blob/main/src/smartctl.cpp) is invoked separately under GPL-2.0-or-later. No third-party source or binary is bundled.
