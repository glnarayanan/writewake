# writewake command reference

Run `writewake` with no arguments for the overview. It leads to busy periods, and each busy period leads to its evidence. Use `writewake --help`, `writewake help history` or `writewake history -h` for usage. Help and version exit before database access or live collection. The setup and uninstall topics describe manual operations. They cannot install or remove software.

## Daily commands

| Task | Command | Effect |
| --- | --- | --- |
| Overview | `writewake` | SSD health, today against your usual day, top writers, busy periods and monitoring status. `--details` shows the raw counters and coverage of the previous overview. |
| Busy periods | `writewake events --days 14` | Overlapping rule hits merged into periods, newest first, each with a short ID such as `1224-1508`. |
| Investigate | `writewake investigate latest` | Explains one period: when, who, evidence, what to do and how complete it is. Also takes a busy-period ID, a time such as `14:05`, an anomaly UUID, `--last 2h`, or `--from` and `--to`. |
| Apps | `writewake apps --days 7`, `writewake apps Safari` | Ranks apps, system services and memory swapping. With a name, shows its days and busy periods. |
| Setup | `writewake setup` | Prerequisites and links, no system changes. |
| Troubleshoot | `writewake doctor` | Checks the SSD, smartctl, the watcher and the history, and names a fix for each problem. Runs SQLite quick_check only for existing history. |
| Storage | `writewake devices --json` | Enumerates physical devices and available counters without initializing history. |
| One sample | `writewake sample` | Persists a collection attempt. Can store partial results or failures. |
| Status | `writewake status` | Whether monitoring works, then the latest stored SMART and writes since local midnight. |
| SSD health | `writewake health` | Latest stored device evidence, timestamp and source. No SMART poll. |
| Service health | `writewake pilot-health --state DIRECTORY` | JSON lock, heartbeat, fresh commits, error streaks and storage for a prepared pilot. |
| Raw process rows | `writewake top --days 1 --group application` | Latest native window if no options. Group by process, application, bundle or ownership for 1–30 days. Summaries cover at most 10,080 recent windows. |
| Historical activity | `writewake history --days 7 --device ID` | Choose one of --today, --days N, --lifetime. Default is all retained history. Obtain the opaque ID from devices or overview JSON. |
| Raw rule hits | `writewake anomalies`, `writewake incidents`, `writewake inspect ID` | List recent rules or linked captures, then inspect a UUID. Separate trigger evidence from later observations. |
| Export | `writewake export --format json` | Measurement archive, optionally filtered by --device. CSV is a field subset. A file on stdout is set to mode 0600. |
| Import | `writewake import FILE` | Import a writewake archive or supply --device ID for timestamped smartctl JSON. Imports stay outside live totals. |
| Backup | `writewake backup NEW_FILE [--compact or --legacy]` | Create a consistent SQLite snapshot in a new file. Keep it outside active state. |
| Removal | `writewake uninstall` | Manual CLI and pilot removal guidance. |

### How an investigation is built

- A stretch counts as busy at 20 GB an hour or more, with at least 250 MB. Stretches up to 15 minutes apart merge, and a busy period needs 2 GB. After a sleep the Mac may have been awake for under two minutes, so the size alone decides then.
- Baselines use the median of your other complete days with at least ten minutes of use, and need five of them. The period you examine never counts towards its own baseline.
- Each finding is **measured** or **inferred**. Text output marks the second kind, and JSON carries `basis` and `confidence`. Timing near a wake, for example, suggests a cause and does not prove one.
- Every investigation states how much is unexplained, how exact the timing is and whether the Mac slept or monitoring stopped.
- Periods recorded before 0.2 have detail only around rule hits. writewake shows what those records hold and says what cannot be recovered.

### State and interpretation

Backup defaults to the current schema. To test a copy in a new private directory, use `writewake backup COPY/history.sqlite3 --compact --state SOURCE`. To recover a schema 5 copy containing all committed observations use `writewake backup LEGACY/history.sqlite3 --legacy --state COPY`. Supply one conversion flag at most. Neither command changes the source schema. Allow room for a database copy, the conversion journal and vacuum workspace. Check integrity, data and old reader compatibility before any switch. The old main-file allowance may be too small for the expanded history.

Use a new file in a directory you own for backups. The directory must exclude group and public writes. If SQLite recovery files exist at the destination, choose another name. If a database has lost its identity, preserve the entire state directory and inspect a verified backup before attempting recovery.

Watcher measurements and native windows can include an optional `collectorSession` UUID. A `collector session changed` flag retains valid cumulative changes but withholds the interval rate. Imported archive v1 records retain the tag as checkpoint evidence. Manual and older samples can omit it. Older readers can ignore new fields and may report a peak across a restart, so use the current reader when auditing continuity.

Pilot health records can include `lastNativeFailure`, `lastSMARTFailure` and `lastPersistenceFailure` in epoch milliseconds. A later success resets the streak and preserves the most recent failure time. A failed checkpoint write may prevent this evidence from reaching disk. SMART freshness advances only when every selected device has a distinct, persisted sample with a usable write counter.

The default is `~/Library/Application Support/writewake`. writewake moves an existing `Writewake` or `SSD Sentinel` folder there once, while no watcher holds it. The pilot uses a separately approved directory. Supply `--state DIRECTORY` after the command, or use `writewake --state DIRECTORY` for an overview. It does not search other users' homes or automatically switch databases.

The overview, events, investigate and apps use a read-only SQLite transaction on schemas 5 and 6, with existing private file and link checks. An absent database produces a first-run message. An incompatible schema produces an error without migration. The pilot health sidecar and lock are inspected separately. Monitoring status asks macOS who holds the watcher lock, without taking it, and checks how long the Mac has been awake since the last save. Sleep never counts as a delay. Status, health, history, top, anomalies, incidents, inspect, export and backup now open the same read-only snapshot. The older report and processes names are aliases for history and top. Missing state yields an empty overview or health response. Other queries exit 1 with guidance. Export writes stdout and backup stages privately beside its requested destination. Doctor and devices read an existing identity from the same read-only opener. They release the database snapshot before querying hardware. A missing directory or empty private state is allowed. Unsafe files, orphaned SQLite sidecars, invalid identity and incompatible schemas produce errors. No history is repaired or initialized by discovery.

Until the first explicit collection or import creates state, both commands omit device IDs. The temporary discovery key used internally for device selection never appears in output. Use the same --state directory for all subsequent commands. A device without a usable hardware identifier can remain unidentified even after setup. Doctor may invoke an installed smartctl as the regular user. Devices uses registry and topology queries only.

The reader uses READONLY, NOFOLLOW and query_only. For active schema 6 WAL databases it requires both private sidecars. SQLite may coordinate locks through the shared-memory index. Avoid removing any database component. A hot journal can require recovery by a trusted writer. Never delete a sidecar to force a read. File checks, locks, temporary sort files, metadata access and concurrent collector writes preclude a general filesystem immutability guarantee. Use a consistent private SQLite backup for an audit.

- For `investigate --from`, an end time without a date means the next occurrence of that clock time after the start, on the same day or the following day. Both `HH:mm` and `HH:mm:ss` work. Give both dates to specify a longer span.
- Human-readable times are local. Add `--utc` for UTC. JSON always uses epoch milliseconds. Byte units are decimal. A GB/h figure expresses a rate over a measured interval. It is not a prediction. SMART percentage used is device-reported wear.
- The detailed overview uses a rolling 24-hour window. Samples outside it can still supply an inactive device's last stored reading. An imported-only device shows a checkpoint. Stale means stored wall-clock age reached three expected periods, using a five-minute period when absent. Pilot health independently evaluates awake time. The two states can differ after sleep.
- A partial reading may include usable fields, even with SMART exit status 4. Missing fields remain unavailable. Missing write counters are counted separately from the latest status. Qualified rates exclude flagged intervals. Cumulative totals can include sleep gaps. Short collection interruptions can still qualify. Missing SMART write counters interrupt rate eligibility.
- The detailed overview lists up to three recent anomalies and five processes ranked by stored write deltas from native batches ending within an hour. The displayed process counts describe the latest frame. Contributor totals are lower bounds and have no device assignment. Process bytes, logical paging, driver activity and SMART host bytes cannot be added together.
- Headings use ANSI on capable terminals. Set NO_COLOR to disable styling. Redirected and JSON output never use color. Width uses the terminal or COLUMNS, falling back to 80. Some wide Unicode glyphs can wrap differently across terminals.

### Detailed overview excerpt

From `writewake overview --details` on synthetic data:

```text
writewake  •  Last 24 hours
Monitoring  unverified • stopped

Synthetic NVMe  •  example-ssd  •  host fixture
2026-01-02T12:05:00Z  •  recent  •  partial
SMART passed    Percentage used 3%    Temperature 34 °C
Lifetime host writes  5.32 GB
Notice  Optional log unavailable
2 collection attempts since 2026-01-02T12:00:00Z
Observed host writes  204.80 MB
Qualified peak  2.46 GB/h    Rates available for 1/1 intervals
Last interval ending 2026-01-02T12:05:00Z  2.46 GB/h

Recent anomalies  •  Last 24 hours
2026-01-02T12:05:30Z  block-burst

Process writers  •  Batches ending in the last hour
2026-01-02T12:05:30Z  •  9/12 comparable processes
2.50 MB  Example Editor (PID 42)
Observed process totals are lower bounds across devices.
```

## Monitoring and engineering

- `watch` is a foreground collector. See `watch --help` for cadence, bounds, detection and diagnostic options. Ctrl-C stops a foreground session. Do not start a second watcher for a running pilot.
- `pause` and `resume` persist automatic diagnostic suppression. They neither stop sampling nor authorize tracing. The service lifecycle is separate. See [service operations](service.md).
- `capture` can invoke a separately authorized, bounded system trace. Read [diagnostic permissions](architecture.md#privilege-boundary) before attempting it. The CLI itself stays unprivileged. `--trace-stdin` uses external evidence with unverified timing. `prune` removes an expired batch of diagnostics and rolls up expired SMART samples to hourly endpoints.
- `process-probe` and `trace-summary` are engineering JSON tools. The latter reads stdin. `pilot-prepare`, `pilot-trust`, `pilot-reset` and managed launch arguments are operator interfaces. Reset only after diagnosing a stopped pilot. Setup and removal never happen implicitly.

## Machine output and exits

Use --json where shown by help. Standard output contains the requested JSON value or, for watch, a stream of values. Watch metrics and diagnostics use stderr. Export defaults to JSON. Existing JSON responses keep their fields.

| New output | Shape |
| --- | --- |
| `summary --json` | Object with version 1: asOf, monitor, health, last24HoursBytes, todayBytes, usualByNowBytes, usualDayBytes, level, verdict, days, apps, optional hiddenWriterBytes (total beyond the first twelve apps), explainedShare, includesOtherDisks, undatedBytes, undatedSince, swapBytes and events. |
| `events --json` | Array of busy periods: id, start, end, awakeSeconds, writtenBytes, swapBytes, topSources, afterWake and ongoing. |
| `investigate --json` | Object with version 1: headline, summary, contributors, timeline, findings, similar, nextSteps and coverage. Timeline points can include `containsOverage` when app and swap bytes exceed SSD writes before grouping or truncation. Findings carry topic, text, basis and confidence. |
| `apps --json` | Array: name, kind, category, writtenBytes, typicalDayBytes, daysSeen, firstSeen and lastSeen. |
| `--json` or `overview --json` | Object with asOf, since, monitoring, devices and recentAnomalies. Optional writers, lastNative and coverage reuse existing models. Each device includes machine, device, source, freshness, quality, attempts, missingWriteCounters, intervalCount and qualifiedCount. Optional fields include firstAttempt, sampleTime, smart, issue, lifetimeHostWriteBytes, observedHostWriteBytes, qualifiedPeakBytesPerSecond and latestInterval. |
| `doctor --json` | Without history, historyStatus is "absent" and sqliteIntegrity is omitted because no check ran. Existing histories retain the boolean sqliteIntegrity field and omit historyStatus. |
| `devices --json` | Same array shape as before. The optional id field is absent until persistent identity is available. |
| `health --json` | Array using the overview device shape. Human status adds monitoring context. Status JSON retains its historical report shape. Use pilot-health for automated freshness checks. |
| `--version --json` | Object containing version. Plain --version and version print the same version string. |
| `--help --json` | Map of command names to usage, description and example. Subcommand help selects one entry. Operator topics use topic and guide. |

Dates encode as Unix epoch milliseconds. Large SMART counters and byte totals in the older responses use decimal strings. The four new responses use numbers. Optional fields can be absent. Do not convert missing values to zero. Keep raw output private.

Successful commands normally exit 0. Usage and storage errors exit 1. Sample exits 2 after a stored attempt with no NVMe counters. Capture exits 2 for an unusable outcome, 3 for partial evidence and 130 on cancellation. `watch --launchd` exits 0 on any failure to prevent a launchd restart loop. Always inspect pilot health for that case. Outside `--pilot`, it exits 75 after its executable is replaced, so launchd starts the new version. Seeing 75 in `launchctl` or `brew services` after an upgrade is expected.
