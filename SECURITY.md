# Security and privacy

writewake is pre-release software. No release series has a published security support period.

## Reporting a potential vulnerability

Report privately through GitHub: [open a security advisory](https://github.com/glnarayanan/writewake/security/advisories/new) (Security tab, **Report a vulnerability**). Only maintainers can read it. Do not open a public issue, pull request or discussion about a suspected vulnerability.

If that form does not load, open an issue titled "Security contact request" with no details, and a maintainer will reply with a private channel.

Include the affected version or revision, macOS version, privilege context, expected and observed behavior, and the smallest synthetic reproduction. Keep personal data, authentication material and real diagnostics out of reports. Do not post a working demonstration involving someone else's account or device.

## Operating boundaries

- Run the CLI and login agent as your own user. The staged pilot requires an approved smartctl executable and private state. A trusted user-owned binary can still be replaced by that account. Never promote that trust decision to a privileged job.
- Manual tracing uses a fixed, time-limited system command through noninteractive sudo and requires prior authorization. The pilot disables automatic tracing. Do not run the entire CLI as root, weaken SIP, or grant blanket passwordless permissions.
- Keep history, backups, exports, incident summaries and observer output in private local storage. The database includes process and application metadata, timestamps and stable identifiers. Since 0.2 it also records names of apps and system services that wrote to disk, including ones that run as other users. It never records file names or contents. Pseudonymous IDs can still link records. The trace pipeline groups path evidence and redacts trace process names, but native process evidence can still identify applications. No separate database encryption is provided.
- `writewake export` makes a regular file on standard output private (mode 0600). Other output you redirect follows your shell's umask. Do not assume local retention also removes exported files or backups. A private directory provides limited protection from other processes running as the same user, administrators and backup software.
- Per-app totals come from an undocumented macOS interface that needs no privileges and returns only counters. The companion app reads the history and can start, stop or restart the Homebrew watcher when you ask. Neither makes network requests.
- Normal monitoring uses local system APIs and tools. Review imported files, command output, dependencies and release provenance before trusting them. Never share a complete SMART dump or history file to diagnose an issue.

See the [privilege boundary](docs/architecture.md#privilege-boundary) and [operator guidance](docs/service.md) for operational constraints.
