# Collector and diagnostic architecture

The user-owned Swift executable holds a sleeping foreground or LaunchAgent watcher. Native libproc and I/O Registry sampling run together every 30 seconds by default. VM snapshots accompany those samples. The smartctl adapter runs every five minutes by default. Both settings are provisional and configurable. Each process delta uses the same PID and native start token within a watcher session. Durable sessions include the boot identifier when macOS provides it. A process first seen or first readable supplies a baseline. A missing process, ambiguous PID reuse, inaccessible counters and counter decreases cannot establish the writes in the missing interval.

Writewake keeps one collector implementation for both binary names. Historical CLI queries use a schema-checked read transaction. State inventory and atomic checkpoint replacement each drain temporary Foundation objects in a narrow scope.

## Storage and continuity

New histories use 1 KiB SQLite pages. Existing files retain their original page size. Both use schema 5, rollback journals in DELETE mode and FULL synchronous commits. Initial identity creation commits with the schema. A missing identity on a versioned database stops the writer. Keep orphaned recovery files with the original database for inspection. Never delete a journal to force a read. A read-only query cannot recover an interrupted writer.

Run queries and the writer in separate processes. Long reads can delay commits. Within one process, mixing read-only and writable connections on the same file has also caused a lock error in testing. Keep read transactions short. The main file has a separate 48% share of the state budget. A full file can stop new commits before the total directory warning. Each hourly prune removes up to 64 expired rows per diagnostic table and can cascade to linked follow-ups. It preserves SMART measurements. Free pages can be reused without shrinking the file. Back up before changing retention.

A watcher attaches a random observation identifier to new SMART attempts and native windows. A restart, change in the unambiguous monitored device set or failed SMART batch commit starts another observation period. Comparable cumulative counters still contribute once across boundaries. A changed identifier, missing write attempt, inconsistent clocks or observed sleep prevents the affected rate from contributing to peaks or detection. Legacy and manual pairs without tags retain endpoint rates under the previous clock checks. Matching tags alone cannot establish full observation or process coverage.

## Evidence

| Source | Meaning | Use |
| --- | --- | --- |
| libproc | Kernel-accounted I/O for process lifetimes, machine-wide | Rank observed contributors. Confirm identity before naming a row. Keep lifetime and interval values separate. |
| I/O Registry block driver | Bytes and operations seen by a specific driver instance | Detect short physical-driver bursts. Compare by stable opaque hardware ID and driver instance. Preserve gaps and reset boundaries. |
| SMART | NVMe lifetime host counters and device health | Qualified long-interval detection and cumulative history. Preserve exact counters and partial smartctl results. |
| fs_usage | Events emitted by a bounded system trace during capture | Diagnose activity in the capture interval. Disk selectors, operation types and redacted path categories can be observed. Trace attribution and time coverage can be incomplete. |

Physical media come from whole I/O Registry media immediately downstream of a physical block driver. The I/O Registry relationship is augmented by a bounded DiskManagement APFS inventory for discovery reports and captures. Logical APFS selectors can map to several backing stores and are never added as independent physical drives. Trace summaries retain the observed selector and do not assign a multi-store logical selector's bytes to individual backing devices.

Native frames stay in a monotonic ring of up to 240 frames and fifteen minutes by default. Each frame retains twenty privacy-filtered process contributions, coverage, device deltas and VM deltas. The watcher batches top-contributor windows with SMART persistence. Parent PID is supplementary metadata. Bundle grouping uses the outer macOS application bundle and validated process identity. Group totals contain sums of the observed rows and exclude any inferred child addition. Entries from different boots stay separate in individual-process reports. Per-frame and persisted top limits mean group totals are lower bounds.

Anomaly records preserve preceding frames, the triggering interval and available SMART checkpoints. The next regular observation is linked separately. Capture snapshots bracket tracing, with cumulative process leaders clearly separate from the paired interval deltas. The structured incident includes trace failure or suppression, observed disk events, summary categories, SMART deltas and boot-qualified VM counter changes. Capture measurements do not enter periodic SMART history.

## Deterministic rules

- The provisional short block burst rule requires both 40 decimal GB/hour-equivalent and 64 MB in a qualified interval. The sustained block rule requires three consecutive qualified intervals at 20 GB/hour-equivalent. Three burst-qualified intervals in a rolling five also flag repeated activity. Missing, disconnected, unqualified and sleeping intervals cannot extend a consecutive run.
- SMART absolute detection uses 20 decimal GB/hour-equivalent with boot and timing qualification. Command frequency and size shifts require 24 qualified observations of that metric and a value at least three times the rolling median. A daily baseline requires seven near-complete observed UTC days, each with at least 95% qualified coverage and no allocation across interval boundaries. Baselines are isolated by device and live in the current watcher session.
- VM detection flags three qualified samples with at least 256 swap-out pages each. Process detection flags an individually observed top contributor above the sustained-rate threshold across consecutive intervals. These observations are machine-wide and have no inferred SSD assignment.
- Active rule edges deduplicate continuous high intervals. Each new detected rule is stored before a capture is considered. Only one rule from a native frame requests automatic capture. The others retain a suppression record. Automatic attempts reserve their durable cooldown and UTC-day quota before tracing. Failed attempts count toward the quota so permission failures cannot cause rapid retries.

The absolute thresholds are engineering heuristics. Capture timing and SMART qualification depend on measured clocks, with clock-step and sleep gaps treated as incomplete timing. An automatic trace runs synchronously in the current foreground watcher and can delay the next native sample. The history records the resulting gap.

## Privilege boundary

Model A is the deployable default. Continuous collection, SMART, imports and SQLite run as the login user. Model B is available as an explicit foreground diagnostic capability. A manual `capture` or a foreground `watch --auto-capture` uses the local sudo policy to call only Apple's fixed root-owned `fs_usage` executable. The argument vector is restricted to disk I/O and a validated duration of 1–300 seconds. Sudo runs noninteractively with a minimal environment and relies on credentials already authorized in the Terminal. No package-manager binary, user-selected executable, diagnostic input file or database crosses the privilege boundary.

Trace output flows through a pipe with fixed line, group, byte and duration limits. Live trace process names and raw paths are withheld. Regular process summaries expose individual identities only for the invoking UID. The trace controller forwards termination to sudo and reaps it, with an independent duration limit on the system trace. The lock is shared across operations using the same state directory. Apple tracing admission still controls competing system-wide clients.

The experimental agent runs as the login user. Automatic tracing is disabled in pilot mode. Use ordinary monitoring without elevated access. For manual tracing, authorize only a short capture from a trusted local terminal and keep the resulting evidence private.

## Diagnostic outcomes

Disk operations may have bracketed flags. Writewake counts supported operations, excluded events, missing byte fields and parsing errors separately. A successful subprocess exit can still yield unusable evidence. A later capture cannot establish the cause of an earlier write burst. See the [CLI reference](cli.md) for outcomes and exit codes.
