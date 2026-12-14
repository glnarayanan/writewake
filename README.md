<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/lockup-dark.svg">
    <img alt="writewake" src="brand/lockup-light.svg" width="210">
  </picture>
</p>
<p align="center"><strong>Every write leaves a wake.</strong><br>SSD health and disk-write intelligence for Mac.<br><a href="https://writewake.com">writewake.com</a></p>

writewake is an early-stage, local macOS CLI for investigating SSD writes. It records SMART and VM history, samples native process and block activity, and builds incidents from authorized diagnostic traces. It makes no network requests during normal use.

**Developer preview.** Start with manual sampling. A replayed watcher now projects about 3 MB/day of its own disk writes, under the 5 MB/day target. That figure comes from synthetic data. A seven-day field run is still pending, and so is sustained validation of the memory fixes. Review [measurement limitations](docs/architecture.md) before choosing unattended monitoring.

## Install

On an Apple silicon Mac with macOS 15 or later:

```sh
brew install glnarayanan/harbor/writewake
brew services start writewake   # optional background watcher
```

Or install only the CLI into `~/.local/bin`, without sudo:

```sh
curl -fsSL https://github.com/glnarayanan/writewake/releases/latest/download/install.sh | bash
```

See [install, upgrade and removal](docs/install.md). Builds are ad-hoc signed and not notarized. Uninstalling keeps your history. The experimental staged pilot is in [service.md](docs/service.md); run it or the Homebrew service, never both.

## Quick start

Run `writewake` for the last day, `writewake health` for recorded SSD health and `writewake top` for observed writers. `writewake setup` and `writewake uninstall` explain the steps without performing them.

To build from source, use Swift 6 and the Apple Command Line Tools. The build targets macOS 15 or later. Development has focused on Apple silicon and internal NVMe storage. The minimum OS target, Intel Macs and external storage need further validation.

```sh
swift build -c release
swift test
bin="$(swift build -c release --show-bin-path)/writewake"
"$bin" --help
"$bin"
tools/test-cli.sh "$bin"
```

The default overview, doctor and devices leave history uninitialized on first use. Doctor can query live SMART. Device IDs require a stored identity from an explicit sample or import. An empty first run is expected. The offline tests use synthetic data. See the [command guide and example output](docs/cli.md).

For live SMART, install smartmontools separately from a trusted package source and add its bin directory to PATH. Use a regular account. The collector discovers internal SSDs through IOKit. A command warning can accompany usable counters. A sample exits 2 if it stored attempts but obtained no NVMe counters. Invalid commands and storage failures exit 1.

### First measurements

For a new local history, run these from the same shell. The first sample provides a checkpoint. Rates need two comparable samples. Skip foreground collection if a pilot is already running. Use `overview --state DIRECTORY` to inspect the intended history.

```sh
"$bin" doctor
"$bin" devices
"$bin" sample
"$bin" watch --interval 30 --count 11
"$bin" overview
"$bin" history --days 7 --json
```

The default SQLite state is in `~/Library/Application Support/Writewake`. Use `--state DIRECTORY` for isolated runs. JSON stores dates as UTC milliseconds since the Unix epoch and large SMART counters as decimal strings. CSV exports a subset of the raw measurement fields. JSON exports measurement history, including source and opaque machine and device identities. Imports preserve checkpoints separately from live observations. SMART JSON import uses the supplied timestamp and requires an explicit device association. The archive and JSON import reader limits input to 32 MB.

The watcher samples native process, block and VM counters every 30 seconds by default, and SMART every five minutes. It supports 15, 30, 60 and 300-second native cadences and configurable SMART sampling. Provisional thresholds for block bursts and sustained activity are separate from SMART write-rate thresholds. The configurable ring keeps approximately fifteen minutes of preceding evidence by default, and the watcher stores compact historical summaries.

```sh
swift run writewake top --days 7 --group bundle --json
swift run writewake incidents
swift run writewake inspect INCIDENT_UUID --json
```

Manual live capture requires local sudo authorization. It launches only Apple's system trace binary. The CLI and SMART provider remain unprivileged. Review [diagnostic permissions](docs/architecture.md#privilege-boundary) before using capture. Trace aggregation can also accept external input with `capture --trace-stdin`. Captured path text and live system-wide process names are withheld. An exited-zero trace can still report an unsupported format or partial evidence. Inspect parsing coverage and trace status before using its totals. Optional automatic tracing in a foreground Terminal is off by default and uses the same bounded capture capability. `pause` and `resume` control automatic diagnostics.

## Interpret results

- SMART host writes, block driver I/O and process I/O use different accounting boundaries. The process sampler ranks observed deltas across the host, with no physical device assignment. It can miss writes from unreadable processes, short-lived processes and work attributed to the kernel.
- Device reports describe observed intervals. Intervals spanning the selected date window boundary are excluded from its total. Sleep, clock changes, missing timing and long gaps suppress interval rates. Imported checkpoints remain outside live totals.
- Watcher restarts can preserve device byte totals while interrupting observation. New watcher records mark these boundaries. Two legacy or manual samples alone cannot establish continuous observation.
- NVMe units are 512,000 bytes. VM page counters are logical measurements. Health, percentage used and host writes do not establish a failure date.
- The default total budget is 100 MB, with up to 84 MB for the compact main file or 48 MB for legacy histories. The watcher prunes diagnostic records in bounded batches, rolls SMART samples older than 30 days up to hourly endpoints, and shortens retention to one day when the main file reaches 75% of its allowance. Treat exports, backups and incidents as private.

Read the [architecture](docs/architecture.md), [security policy](SECURITY.md), [contributor guide](CONTRIBUTING.md) and [MIT license](LICENSE).
