# Install, upgrade and remove

writewake 0.1.0 needs an Apple silicon Mac with macOS 15 or later. Release builds are ad-hoc signed and not notarized. Homebrew and the install script download with `curl`, which does not set the quarantine flag, so Gatekeeper does not block them. A ZIP downloaded in a browser is quarantined. Prefer Homebrew or the script.

None of these steps touch your history in `~/Library/Application Support/writewake`. Before an upgrade that changes the history format, back it up with `writewake backup NEW_FILE.sqlite3`. See [storage and continuity](architecture.md#storage-and-continuity).

## Homebrew

Homebrew installs smartmontools for SSD health counters through the formula's dependency, and runs the background watcher. Homebrew does not let a formula start its own service, so start it once after installing. It then starts at every login.

```sh
brew install glnarayanan/harbor/writewake
writewake doctor
brew services start writewake
```

The service runs `writewake watch --quiet --launchd` with the default state, 30-second native sampling and five-minute SMART sampling. Its PATH includes the Homebrew `bin` and `sbin` folders, so it finds `smartctl`. After `brew upgrade`, the running watcher notices its executable changed within one sampling interval, commits its samples and exits so launchd starts the new version. launchd also restarts it after a crash. A clean stop or a refusal, such as the storage limit or another watcher on the same history, leaves it stopped. The service keeps no log file. If it stops, run `writewake watch` in a terminal to see the error.

Run only one background watcher. If you staged the experimental pilot from [service.md](service.md), stop it before starting the Homebrew service:

```sh
launchctl bootout "gui/$(id -u)/com.writewake.monitor"
```

Upgrade and remove. Run `brew update` first if the tap was refreshed in the last day, because Homebrew updates taps only on its own schedule.

```sh
brew update && brew upgrade writewake

brew services stop writewake
brew uninstall writewake
```

## Install script

The script installs only the CLI, into `~/.local/bin`, without sudo. It downloads the latest release, checks its SHA-256 against the release `SHA256SUMS`, checks the files inside the ZIP and the code signature, then installs by rename.

```sh
curl -fsSL https://github.com/glnarayanan/writewake/releases/latest/download/install.sh | bash
```

Set `WRITEWAKE_VERSION=0.1.0` to pin a release, or `WRITEWAKE_INSTALL_DIR` to choose another folder. Run the same command again to upgrade. To remove the CLI:

```sh
curl -fsSL https://github.com/glnarayanan/writewake/releases/latest/download/install.sh | bash -s -- --uninstall
```

The script does not install smartmontools or a background service. Install smartmontools yourself for SSD counters, then run `writewake doctor`. The checksum file comes from the same release as the ZIP, so it catches corrupt downloads but does not prove who published them. The Homebrew formula pins its own SHA-256.

## Release (maintainers)

On Apple silicon, from a clean `main`, with `gh` signed in and a `## X.Y.Z` section in the changelog:

```sh
bash tools/release.sh 0.1.0
```

It fast-forwards `main` from GitHub, builds with `tools/package-local.sh`, verifies the archive, runs `tools/test-cli.sh` on the extracted binary and asks you to type the version. Then it pushes tag `vX.Y.Z`, uploads the ZIP, `SHA256SUMS` and `install.sh`, and publishes `tools/homebrew-formula.rb`, with the new `url` and `sha256` filled in, as `Formula/writewake.rb` in `glnarayanan/homebrew-harbor`. Change the formula in this repository, not in the tap. If that last step fails, it prints both values for a manual edit.
