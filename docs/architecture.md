# Collector and diagnostic architecture

The user-owned Swift executable holds a sleeping foreground or LaunchAgent watcher. Native libproc and I/O Registry sampling run together every 30 seconds by default. VM snapshots accompany those samples. The smartctl adapter runs every five minutes by default. Both settings are provisional and configurable. Each process delta uses the same PID and native start token within a watcher session. Durable sessions include the boot identifier when macOS provides it. A process first seen or first readable supplies a baseline. A missing process, ambiguous PID reuse, inaccessible counters and counter decreases cannot establish the writes in the missing interval.

One watcher collects. Everything else reads:

| Part | Job |
| --- | --- |
| `WritewakeCore` | Collection, storage, rules and the investigation engine. A library with no interface of its own. |
| `writewake` | The command. Also the only collector, as `writewake watch`. |
| `companion/` | An optional menu bar app in its own package. It reads the same history through `WritewakeCore`, collects nothing and adds no service. |

Conclusions such as busy periods, baselines, findings and next steps are computed in `WritewakeCore` when someone asks, never stored. Both interfaces therefore give the same answer, and a better rule also improves old periods.

writewake keeps one collector implementation for both binary names. Historical CLI queries use a schema-checked read transaction. State inventory and atomic checkpoint replacement each drain temporary Foundation objects in a narrow scope.

## Storage and continuity

A watcher creating its own database starts schema 6 on local storage. Other initializers such as manual sample and import start schema 5. Both use the system SQLite with 1 KiB pages on creation and FULL synchronous commits. Existing schema 5 databases keep their page size, rollback journal and schema even when opened by a watcher. Initial identity creation commits with the schema. Missing identity in a versioned database stops the writer.

Schema 6 retains the tables and indexes. Native windows, anomalies and follow-ups may hold a versioned JSON envelope with compressed original bytes, a SHA-256 checksum and small query fields. Unprofitable inputs remain raw. Decoding checks size, digest and projections. This detects accidental corruption and does not authenticate a database. SMART and incident records stay in their existing formats. Outside tools should read through the CLI or use a legacy backup for full JSON payload access.

An active compact database uses a write-ahead log (WAL). Keep the database and recovery files together. A main file copied on its own may be stale. Use a private local filesystem with working shared memory and locking. A stopped standalone snapshot starts in DELETE mode until the first compact writer opens it. Avoid network or synced storage. Read-only commands cannot repair a hot journal.

Readers hold a consistent snapshot. Local rollback-mode readers and mutations on the same path exclude each other to avoid Darwin lock errors. Release the reader before retrying. Compact readers can overlap commits but can delay log recycling. SQLite checkpoints passively at up to 1,024 pages. At 6% of the budget a new mutation first requires a successful truncating checkpoint. Close long queries before retrying. Large measurement batches can require splitting. Keep read transactions short.

SQLite limits the main file to 84% of the budget for compact history and 48% for rollback history. The watcher checks the full directory separately. In-flight transactions, sidecars and unrelated files can still exhaust storage. Hourly pruning removes at most 64 expired rows per diagnostic table and cascades linked follow-ups. Live SMART samples older than the retention period are rolled up: within each UTC hour, a sample between two clean intervals is removed and the next sample takes the merged interval. Totals over any hour-aligned window stay exact. Flagged intervals, such as gaps, sleep, reboots or counter resets, keep both endpoints. Imported checkpoints are never rolled up. When used pages reach 75% of the main file allowance, pruning drops to one-day retention until usage falls, so the watcher recovers space without a manual reset. Free pages are reused without shrinking the main file. Diagnostics newer than one day that still fill the allowance stop writes as before. Back up before changing retention.

A watcher attaches a random observation identifier to new SMART attempts and native windows. A restart, change in the unambiguous monitored device set or failed SMART batch commit starts another observation period. Comparable cumulative counters still contribute once across boundaries. A changed identifier, missing write attempt, inconsistent clocks or observed sleep prevents the affected rate from contributing to peaks or detection. Legacy and manual pairs without tags retain endpoint rates under the previous clock checks. Matching tags alone cannot establish full observation or process coverage.

## Evidence

| Source | Meaning | Use |
| --- | --- | --- |
| libproc | Kernel-accounted I/O for process lifetimes, machine-wide | Rank observed contributors. Confirm identity before naming a row. Keep lifetime and interval values separate. |
| Coalition counters | Write totals macOS keeps per app or service, including everything it launched and helpers that already quit | Attribute writes to apps, system services and swapping. Machine-wide, so external disks and disk images count too. The kernel's own group carries swap and file-system work. |
| I/O Registry block driver | Bytes and operations seen by a specific driver instance | Detect short physical-driver bursts. Compare by stable opaque hardware ID and driver instance. Preserve gaps and reset boundaries. |
| SMART | NVMe lifetime host counters and device health | Qualified long-interval detection and cumulative history. Preserve exact counters and partial smartctl results. |
| fs_usage | Events emitted by a bounded system trace during capture | Diagnose activity in the capture interval. Disk selectors, operation types and redacted path categories can be observed. Trace attribution and time coverage can be incomplete. |

Physical media come from whole I/O Registry media immediately downstream of a physical block driver. The I/O Registry relationship is augmented by a bounded DiskManagement APFS inventory for discovery reports and captures. Logical APFS selectors can map to several backing stores and are never added as independent physical drives. Trace summaries retain the observed selector and do not assign a multi-store logical selector's bytes to individual backing devices.

Coalition counters need no privileges, but Apple does not publish the interface. The collector looks it up at run time. If a macOS release removes it, writewake falls back to per-process counters and reports a larger unmatched share. Totals from the SSD do not depend on it.

Native frames stay in a monotonic ring of up to 240 frames and fifteen minutes by default. Each frame retains twenty privacy-filtered process contributions, coverage, device deltas and VM deltas. The watcher commits top-contributor windows and buffered SMART polls together every 15 minutes. It also saves the first measured interval after it starts, and saves early when a rule fires. Each window carries a compact timeline: SSD writes, swap and the leading sources for each sample. Parent PID is supplementary metadata. Bundle grouping uses the outer macOS application bundle and validated process identity. Group totals contain sums of the observed rows and exclude any inferred child addition. Entries from different boots stay separate in individual-process reports. Per-frame and persisted top limits mean group totals are lower bounds.

Anomaly records preserve preceding frames, the triggering interval and available SMART checkpoints. The next regular observation is linked separately. Capture snapshots bracket tracing, with cumulative process leaders clearly separate from the paired interval deltas. The structured incident includes trace failure or suppression, observed disk events, summary categories, SMART deltas and boot-qualified VM counter changes. Capture measurements do not enter periodic SMART history.

## Deterministic rules

- The provisional short block burst rule requires both 40 decimal GB/hour-equivalent and 64 MB in a qualified interval. The sustained block rule requires three consecutive qualified intervals at 20 GB/hour-equivalent. Three burst-qualified intervals in a rolling five also flag repeated activity. Missing, disconnected, unqualified and sleeping intervals cannot extend a consecutive run.
- SMART rules run when the poll happens, beside the native frames from the same minutes. Time asleep is excluded from a poll's deadline, and polls moments apart yield no rate.
- SMART absolute detection uses 20 decimal GB/hour-equivalent with boot and timing qualification. Command frequency and size shifts require 24 qualified observations of that metric and a value at least three times the rolling median. A daily baseline requires seven near-complete observed UTC days, each with at least 95% qualified coverage and no allocation across interval boundaries. Baselines are isolated by device and live in the current watcher session.
- VM detection flags three qualified samples with at least 256 swap-out pages each. Process detection flags an individually observed top contributor above the sustained-rate threshold across consecutive intervals. These observations are machine-wide and have no inferred SSD assignment.
- Active rule edges deduplicate continuous high intervals. Each new detected rule is stored before a capture is considered. Only one rule from a native frame requests automatic capture. The others retain a suppression record. Automatic attempts reserve their durable cooldown and UTC-day quota before tracing. Failed attempts count toward the quota so permission failures cannot cause rapid retries.

The absolute thresholds are engineering heuristics. Capture timing and SMART qualification depend on measured clocks, with clock-step and sleep gaps treated as incomplete timing. An automatic trace runs synchronously in the current foreground watcher and can delay the next native sample. The history records the resulting gap.

## Investigation

- Rule hits overlap, so one burst can raise many. The engine works from measured activity instead: stretches at 20 GB an hour or more merge across gaps of up to 15 minutes into one busy period of at least 2 GB.
- Bytes for a period come from the finest evidence available: native samples first, SMART intervals for the rest. Overlapping records count once.
- Attribution adds coalition or process deltas for the period. The rest stays visible as "not matched to an app". It is never spread over the known apps.
- A baseline needs five other complete days with at least ten minutes awake. It uses their median, so one heavy day does not move it. Fewer complete days fall back to partly monitored ones.
- Findings are measured or inferred, with a confidence. The engine does not name a cause from timing alone.
- Writes from a stretch without monitoring that crosses midnight belong to no day. They are reported apart.
- Coalition counters cover every disk. When apps wrote clearly more than the SSD, shares are withheld and the text says other disks took part.
- Readings older than the retention period are hourly totals. Claims such as "nothing of this size before" cover only the time kept in full detail.
- Limits: activity between two samples has no finer timing. Writes during sleep have a total and no minute. Windows saved before 0.2 have detail only beside rule hits, so older periods can be mostly unmatched.

## Cost

Measured on a MacBook Pro with an M3 Pro and macOS 27, on 24 December 2026:

| What | Target | Measured |
| --- | --- | --- |
| Watcher CPU, with smartctl | 0.5% of awake time | 0.06% over 90 minutes of heavy use |
| Watcher memory | none set | 8 MB footprint, 14 MB peak resident |
| Own writes, Mac always awake and quiet | 5 MB a day | 3.3 MB a day in a replay |
| Own writes for each rule hit | none set | about 50 KB |
| Companion in the background | none set | under 0.1% CPU, 19 MB footprint, no writes |

Version 0.1.4 ran beside 0.2.0 for seven minutes with the same settings. CPU was 0.054% and 0.064% of the time, and writes were 90 KB and 106 KB. The difference is the cost of naming services and keeping the timeline.

Every rule hit stores its evidence, so own writes grow with bursts. Around 30 hits in a day, on a Mac that never sleeps, would pass the 5 MB target. The hourly rate on a machine that builds software all day can be several times the quiet rate. These figures come from hours, not weeks.

## Privilege boundary

Model A is the deployable default. Continuous collection, SMART, imports and SQLite run as the login user. Model B is available as an explicit foreground diagnostic capability. A manual `capture` or a foreground `watch --auto-capture` uses the local sudo policy to call only Apple's fixed root-owned `fs_usage` executable. The argument vector is restricted to disk I/O and a validated duration of 1–300 seconds. Sudo runs noninteractively with a minimal environment and relies on credentials already authorized in the Terminal. No package-manager binary, user-selected executable, diagnostic input file or database crosses the privilege boundary.

Trace output flows through a pipe with fixed line, group, byte and duration limits. Live trace process names and raw paths are withheld. Regular process summaries expose individual identities only for the invoking UID. The trace controller forwards termination to sudo and reaps it, with an independent duration limit on the system trace. The lock is shared across operations using the same state directory. Apple tracing admission still controls competing system-wide clients.

The experimental agent runs as the login user. Automatic tracing is disabled in pilot mode. Use ordinary monitoring without elevated access. For manual tracing, authorize only a short capture from a trusted local terminal and keep the resulting evidence private.

## Diagnostic outcomes

Disk operations may have bracketed flags. writewake counts supported operations, excluded events, missing byte fields and parsing errors separately. A successful subprocess exit can still yield unusable evidence. A later capture cannot establish the cause of an earlier write burst. See the [CLI reference](cli.md) for outcomes and exit codes.
