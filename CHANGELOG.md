# Changelog

## Unreleased

- Made doctor and devices safe before history exists. Discovery reuses an existing identity read-only and withholds IDs on first use. Added isolated discovery checks.

- Introduced Writewake with a temporary `ssd-sentinel` compatibility executable and unchanged storage and service identifiers.
- Preserved SMART volume across partial rows, suppressed interrupted rates and isolated storage inventory allocations. Added read-only reporting, health, top and history commands.

- Added Swift CLI, native device and system discovery, smartctl integration and SQLite history.
- Added SMART interval reporting and synthetic checkpoint import, plus JSON and CSV export.
- Added experimental short-interval process and physical block monitoring, compact historical process summaries and separate SMART and block anomaly evidence.
- Added deterministic anomaly rules, durable capture safeguards, incident inspection and bounded authorized filesystem trace capture.
- Added historical process grouping, a staged user LaunchAgent, SQLite backups and standalone lifecycle tests.

- Added a read-only 24-hour overview, command help, terminal-aware presentation and JSON compatibility checks.

Writewake uses the macOS system interfaces and SQLite. [smartctl](https://github.com/smartmontools/smartmontools/blob/main/src/smartctl.cpp) is invoked separately under GPL-2.0-or-later. No third-party source or binary is bundled.
