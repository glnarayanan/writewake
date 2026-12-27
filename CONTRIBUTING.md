# Contributing to writewake

Use the [README](README.md) and [architecture](docs/architecture.md) for scope. Keep changes focused on explaining observed disk activity on macOS. For potential vulnerabilities, use the [security guidance](SECURITY.md).

## Local checks

Build on macOS with Swift 6 and the Apple developer tools. The package uses system SQLite. The automated Swift tests use fixtures and do not require smartctl, launchd registration or elevation.

```sh
swift --version
swift test
swift build -c release
"$(swift build -c release --show-bin-path)/writewake" --help
tools/test-cli.sh "$(swift build -c release --show-bin-path)/writewake"
```

### Release gate

Run `bash tools/ci-local.sh` on an Apple silicon Mac before every merge to main and every tag. It runs the Swift tests, the release build, shell syntax checks, the CLI and first-run checks, and the standalone archive checks. It prints the commit and toolchain, and lists each skipped check. Set `WRITEWAKE_PREVIOUS=PATH/writewake` to add the upgrade test, and `WRITEWAKE_RESOURCE_TEST=1` to add the resource replay. Set `WRITEWAKE_VERSION` to package a different version. Paste the final summary into the pull request.

The CLI checks enumerate native devices with an isolated PATH and synthetic histories. The optional live attribution check writes an 8 MB temporary file and samples process counters. Run it separately with `WRITEWAKE_LIVE_SOURCES=1 swift test --filter liveSourcesFollowARealWrite`. Opting in requires working attribution counters and at least one named writer. Set `WRITEWAKE_REQUIRE_SSD=1` for the gate or first-run check on hosts with internal SSDs. This requires a distinct, stable ID for every internal SSD. The resource replay models steady batches. It does not measure service startup, wake, urgent commits or shutdown.

GitHub macOS runners are not always available, so this local run is the gate. Do not attach a self-hosted runner to this public repository.

### Local archive checks

On Apple silicon, run `bash tools/package-local.sh 0.1.0` from a trusted checkout as a regular user. Supply an explicit version, `X.Y.Z` or `X.Y.Z-alpha.N`. The script builds an optimized ARM64 CLI directly from the current Swift and C sources, substitutes the version in a temporary copy, and checks the extracted ZIP. Keep its source list and deployment target aligned with Package.swift. Review the printed scratch and output directories under .build and dist. Use only output from a successful run with a verified checksum. Two builds can be compared with `cmp` on their ZIP files. Toolchain differences can affect the result.

Use `bash tools/test-first-run.sh PATH/TO/writewake` for native discovery with a synthetic provider. Test an upgrade with `bash tools/test-standalone.sh PREVIOUS/writewake CURRENT/writewake`. For two versions with partial-counter continuity, run `REFERENCE_WRITE_BYTES=312320000 bash tools/test-cli.sh CURRENT/writewake PREVIOUS/writewake`. Omitting that variable selects the older pre-correction reference expectation. These checks require trusted local binaries. The archive is ad-hoc signed for local testing only. Packaging never installs a service.

Use a fresh private temporary directory and an explicit state argument for manual data tests. Never point an experimental build at a running pilot. Use simulated increments or small ordinary operations. Keep service lifecycle tests isolated with mocked service operations. For shell changes, run the script's declared interpreter with `-n` and ShellCheck on the affected files.

## Before proposing a change

- Explain the user-visible problem, how to reproduce it with synthetic input, and any effect on JSON, exit codes, history compatibility, privacy or disk writes.
- Add regression tests. Preserve unavailable values, boot and device boundaries, sleep and clock discontinuities, and the distinction between process, block, SMART and trace measurements.
- Check human and redirected output separately. For CLI changes, exercise missing data, partial data and error paths. Keep machine output free of terminal styling.
- Report exactly what ran and which platforms were exercised. Separate live observations from fixture results and mock service behavior. Mark skipped tests and explain why.
- Inspect the staged diff and all new files. Do not include local prompts, live exports, identifiers, process names, raw logs, personal paths or screenshots of real diagnostics. Prefer small synthetic fixtures with invented identities and relative clock offsets.

Include the origin and license of any proposed dependency. Project contributions are intended for distribution under the [MIT license](LICENSE).

## Keeping local data private

The ignore rules opt in to specific documentation, scripts and examples. Keep local notes, raw captures and generated output outside the public tree. Use synthetic data in source files and tests. Check `git status --short --untracked-files=all` and inspect the entire staged diff before committing. Ignore rules have no effect on tracked files or force-added paths. Never submit a personal history database or paste an unredacted diagnostic report into an issue.

The output directory includes an inputs.sha256 list outside the ZIP. From the same checkout, verify it with `shasum -a 256 -c OUTPUT/inputs.sha256`. This covers direct build inputs. It does not authenticate the publisher or capture the SDK and signing environment. Before publication, build from a reviewed clean commit, record the commit and toolchain, and repeat verification on an independent account. Never upload local state, scratch paths, fixture logs or private evidence. `tools/release.sh` runs these checks and publishes; see [install.md](docs/install.md#release-maintainers). Run `bash tools/test-install.sh` after changing the install script.

The optional macOS workflow checks pull requests, pushes to main and manual runs with read-only repository permissions. It runs offline fixtures and checks the archive on ARM64 runners. It performs no service operations or release uploads. The separate resource replay is opt-in with `WRITEWAKE_RESOURCE_TEST=1 swift test --filter boundedResourceExperiment`.
