# Security and privacy

Writewake is pre-release software. No release series has a published security support period.

## Reporting a potential vulnerability

Use the repository host's **Report a vulnerability** option if a private reporting channel is enabled. If it is unavailable, request a private contact from a maintainer without describing the issue publicly. Keep vulnerability details private until a maintainer confirms a secure channel.

Include the affected version or revision, macOS version, privilege context, expected and observed behavior, and the smallest synthetic reproduction. Keep personal data, authentication material and real diagnostics out of reports. Do not post a working demonstration involving someone else's account or device.

## Operating boundaries

- Run the CLI and login agent as your own user. The staged pilot requires an approved smartctl executable and private state. A trusted user-owned binary can still be replaced by that account. Never promote that trust decision to a privileged job.
- Manual tracing uses a fixed, time-limited system command through noninteractive sudo and requires prior authorization. The pilot disables automatic tracing. Do not run the entire CLI as root, weaken SIP, or grant blanket passwordless permissions.
- Keep history, backups, exports, incident summaries and observer output in private local storage. The database includes process and application metadata, timestamps and stable identifiers. Pseudonymous IDs can still link records. The trace pipeline groups path evidence and redacts trace process names, but native process evidence can still identify applications. No separate database encryption is provided.
- Do not assume local retention also removes exported files or backups. A private directory provides limited protection from other processes running as the same user, administrators and backup software.
- Normal monitoring uses local system APIs and tools. Review imported files, command output, dependencies and release provenance before trusting them. Never share a complete SMART dump or history file to diagnose an issue.

See the [privilege boundary](docs/architecture.md#privilege-boundary) and [operator guidance](docs/service.md) for operational constraints.
