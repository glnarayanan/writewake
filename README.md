<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/lockup-dark.svg">
    <img alt="writewake" src="brand/lockup-light.svg" width="210">
  </picture>
</p>
<p align="center"><strong>Every write leaves a wake.</strong><br>SSD health and disk-write intelligence for Mac.<br><a href="https://writewake.com">writewake.com</a></p>

writewake tells you whether your Mac's SSD is healthy, how much is being written, which apps write it and what happened during an unusual burst. It runs locally, needs no administrator rights and makes no network requests.

```text
$ writewake
Your SSD is healthy
2% of rated life used, 21.1 TB written in its lifetime, 36 °C

Much higher than usual today
  Today                      17.0 GB    usually 3.14 GB by now
  Usual full day             5.61 GB

Who wrote most, last 24 hours
  Photos                     7.82 GB  ████████████████  usually 300 MB/day
  iCloud and file sync       3.64 GB  ███████▌          usually 1.05 GB/day
  Safari                     2.74 GB  █████▋            usually 2.34 GB/day
  Memory swapping            2.50 GB  █████▏            memory moved to SSD

Busy periods, last 7 days
  Today 15:08–15:23          15.4 GB    1224-1508  Photos, iCloud and file sync
```

The figures above are made up. Yours come from your Mac.

## Install

On an Apple silicon Mac with macOS 15 or later:

```sh
brew install glnarayanan/harbor/writewake
brew services start writewake   # watches in the background, also after a restart
```

The first numbers appear after about five minutes. After five days of use, writewake compares each day with what is normal for your Mac.

To install only the command into `~/.local/bin`, without sudo or a background service:

```sh
curl -fsSL https://github.com/glnarayanan/writewake/releases/latest/download/install.sh | bash
```

See [install, upgrade and remove](docs/install.md). Builds are ad-hoc signed and not notarized. Uninstalling keeps your history.

## Use

| Question | Command |
| --- | --- |
| Is my SSD healthy, and is today normal? | `writewake` |
| Which apps write the most? | `writewake apps` or `writewake apps Safari` |
| When were the unusual bursts? | `writewake events` |
| What happened then, and what should I do? | `writewake investigate latest` |
| What happened at a certain time? | `writewake investigate --from 14:05 --to 14:10` |
| How much each day? | `writewake history --days 7` |
| Is monitoring working? | `writewake status` or `writewake doctor` |

An investigation shows when the writes happened, who wrote, how much was memory swapping, similar periods before, what stays unexplained and what to do. It marks anything that is inferred instead of measured. Add `--json` for scripts. The [command reference](docs/cli.md) covers every option.

### Menu bar companion

An optional native menu bar app shows the same answers at a glance. It only reads the history that the watcher records, so the command line stays complete without it. It is not part of a release yet. See [companion/README.md](companion/README.md) to build it.

## How far to trust it

- **SSD totals** come from the drive's own counters and match the macOS disk driver's count. They include writes made while the Mac slept, but not their exact minute.
- **App totals** come from the per-app accounting that macOS keeps, including helpers that already quit and system services. In a test burst, 99.99% of the SSD's writes were matched. Writes to external disks and disk images count towards an app too, so an app can exceed the SSD's total.
- **"Not matched to an app"** is what the SSD counted and no app was charged for. Periods recorded before version 0.2 have a larger unmatched part, because older versions could not see system services.
- **"Usual"** is the middle of your own complete days, never a generic limit. writewake does not predict when an SSD will fail.
- The watcher targets under 0.5% CPU, 5 MB of its own writes a day and 100 MB of storage. See [measured cost](docs/architecture.md#cost).

Tested on a MacBook Pro with an Apple M3 Pro and macOS 27. Other Apple silicon Macs, including the Mac mini, use the same interfaces but have not been tested. Intel Macs and external drives are not supported.

## Build from source

Use Swift 6 and the Apple Command Line Tools.

```sh
swift build -c release
swift test
bash tools/ci-local.sh          # everything a release needs
```

Use `--state DIRECTORY` to keep trial runs away from your real history. Treat histories, exports and backups as private: they name the apps you use.

Read the [architecture](docs/architecture.md), [security policy](SECURITY.md), [contributor guide](CONTRIBUTING.md) and [MIT license](LICENSE).
