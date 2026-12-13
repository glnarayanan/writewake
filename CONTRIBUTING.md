# Contributing to Writewake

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
