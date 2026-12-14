import Darwin
import Foundation
import WritewakeCore

enum Terminal {
    static let version = "0.1.0-dev"
    static let columns: Int = {
        var size = winsize()
        if isatty(STDOUT_FILENO) != 0, ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 {
            return max(20, Int(size.ws_col))
        }
        return min(120, max(20, Int(ProcessInfo.processInfo.environment["COLUMNS"] ?? "") ?? 80))
    }()
    static let styled = isatty(STDOUT_FILENO) != 0 && getenv("NO_COLOR") == nil
        && ProcessInfo.processInfo.environment["TERM"] != "dumb"

    static func safe(_ text: String) -> String {
        text.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
    }

    static func line(_ text: String, heading: Bool = false) {
        var rest = safe(text)[...]
        repeat {
            var end = rest.endIndex
            if let cut = rest.index(rest.startIndex, offsetBy: columns, limitedBy: rest.endIndex), cut != rest.endIndex {
                end = rest[..<cut].lastIndex(of: " ") ?? cut
                if end == rest.startIndex { end = cut }
            }
            let piece = String(rest[..<end])
            print(heading && styled ? "\u{1B}[1;36m\(piece)\u{1B}[0m" : piece)
            rest = rest[end...].drop(while: { $0 == " " })
        } while !rest.isEmpty
    }

    static func heading(_ text: String) { line(text, heading: true) }

    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func bytes(_ raw: String?) -> String {
        guard let raw, let value = UInt128(raw) else { return "unavailable" }
        if value < 1000 { return "\(value) B" }
        let units = ["B", "kB", "MB", "GB", "TB", "PB"]
        var number = Double(value), index = 0
        while number >= 1000 && index < units.count - 1 { number /= 1000; index += 1 }
        return String(format: "%.2f %@", number, units[index])
    }

    static func rate(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "unavailable" }
        return String(format: "%.3g GB/h", value * 3600 / 1e9)
    }
}

enum Guide {
    struct Entry: Encodable {
        let usage: String
        let description: String
        let example: String
        init(_ usage: String, _ description: String, _ example: String = "") {
            self.usage = usage
            self.description = description
            self.example = example
        }
    }
    static let aliases = ["top": "processes", "history": "report"]
    static let queries: Set<String> = ["overview", "health", "status", "report", "processes",
                                       "incidents", "anomalies", "inspect", "export", "backup"]
    static let sections: [(String, [String])] = [
        ("Start here", ["overview", "setup", "doctor", "status", "health"]),
        ("Explore activity", ["top", "history", "anomalies", "incidents", "inspect", "export"]),
        ("Controls", ["pause", "resume", "uninstall"])
    ]
    static let entries: [String: Entry] = {
        var commands = [
        "health": Entry("[--json]", "Show the latest recorded SSD health, wear and lifetime counters."),
        "setup": Entry("", "Show setup instructions without installing anything."),
        "uninstall": Entry("", "Show removal instructions and data safeguards."),
        "overview": Entry("[--json]", "Read the last 24 hours without opening history for writing.", "--state DIRECTORY"),
        "status": Entry("[--json]", "Show monitoring freshness and today's observed writes. Includes the latest detection source."),
        "report": Entry("[--today | --days N | --lifetime] [--device ID] [--json]", "Inspect host writes and qualified rates. Days range from 1 to 36500.", "--days 7 --json"),
        "processes": Entry("[--days N] [--group process|application|bundle|ownership] [--json]", "Rank process I/O from stored summaries. Defaults to the latest batch. Select 1–30 days with --days.", "--days 1 --group application"),
        "anomalies": Entry("[--json]", "List recent detection rules and their observation times."),
        "incidents": Entry("[--json]", "List anomaly and capture IDs for inspection."),
        "inspect": Entry("ID [--json]", "Review a trigger, its evidence and any subsequent capture. Get an ID from incidents.", "INCIDENT_UUID --json"),
        "doctor": Entry("[--json]", "Check live access, dependencies and history integrity. Leaves history unchanged. Use a regular account."),
        "devices": Entry("[--json]", "Discover physical storage without creating history. IDs require an existing history."),
        "sample": Entry("[--json]", "Persist one SMART and system sample. Requires smartctl for SSD counters."),
        "watch": Entry("[--interval 15|30|60|300] [--smart-interval N] [--count N] [--runtime N] [--history-minutes N] [--json | --quiet] [--metrics] [--smartctl PATH]",
                       "Run a foreground collector. Default native and SMART periods are 30 and 300 seconds. Ctrl-C stops it.", "--interval 30 --count 3"),
        "capture": Entry("[--duration N] [--anomaly ID] [--trace-stdin] [--json]", "Record a 1–300 second trace. Live tracing needs separate sudo authorization. Use --trace-stdin for supplied input.", "--duration 10"),
        "pause": Entry("[--json]", "Pause automatic tracing only. Measurements continue."),
        "resume": Entry("[--json]", "Clear diagnostic suppression. This does not enable tracing."),
        "export": Entry("[--format json|csv] [--device ID]", "Write measurement history to stdout. Keep exports private.", "--format csv"),
        "import": Entry("FILE [--device ID] [--json]", "Store a writewake archive or timestamped smartctl JSON as checkpoints.", "Examples/smartctl-checkpoint.json --device example-ssd"),
        "backup": Entry("FILE [--compact | --legacy] [--json]", "Save a new SQLite snapshot. Convert the copy to schema 6 or 5 only on request.", "history-copy.sqlite3"),
        "prune": Entry("[--days N]", "Delete a bounded batch of expired diagnostic evidence. Default retention is 30 days.", "--days 30"),
        "process-probe": Entry("[--seconds N] [--details]", "Measure native visibility and process I/O over 1–300 seconds as JSON.", "--seconds 30"),
        "trace-summary": Entry("--disk NAME [--disk NAME ...]", "Read fs_usage lines on stdin and emit a redacted JSON summary.", "--disk BSD_NAME"),
        "pilot-health": Entry("--state DIRECTORY", "Inspect the pilot lock, committed freshness and failures as JSON."),
        "pilot-reset": Entry("--state DIRECTORY", "Clear a stopped pilot's safety latch only after resolving its cause."),
        "pilot-prepare": Entry("--state DIRECTORY", "Reserve an empty private directory for an approved pilot."),
        "pilot-trust": Entry("[--executable | --directory | --smartctl] [--private] [--resolve] PATH", "Validate an unprivileged pilot path.", "--smartctl ABSOLUTE_PATH"),
        "version": Entry("[--json]", "Print the working version.")
        ]
        for (alias, command) in aliases { commands[alias] = commands[command] }
        return commands
    }()

    static func show(_ topic: String?, json: Bool) throws {
        if json {
            guard let topic else { try emit(entries); return }
            if ["setup", "uninstall"].contains(topic) {
                try emit(["topic": topic, "guide": "docs/service.md"])
                return
            }
            if let entry = entries[topic] { try emit([topic: entry]); return }
            throw WritewakeError("Unknown help topic. Try writewake --help.")
        }
        guard let topic else {
            Terminal.heading("writewake  \(Terminal.version)")
            Terminal.line("Usage  writewake [COMMAND] [--state DIRECTORY] [options]")
            Terminal.line("Run without arguments for a read-only overview.")
            for (name, commands) in sections {
                print()
                Terminal.heading(name)
                for key in commands {
                    guard let entry = entries[key] else { continue }
                    let summary = String(entry.description.prefix(while: { $0 != "." }))
                    if Terminal.columns < 60 {
                        Terminal.line("  " + key)
                        Terminal.line("    " + summary)
                    } else {
                        Terminal.line("  " + key.padding(toLength: 13, withPad: " ", startingAt: 0) + summary)
                    }
                }
            }
            print()
            Terminal.line("Try  writewake history --days 7  or  writewake top --group application")
            Terminal.line("More  devices, sample, watch, capture, import, backup, prune, pilot-health")
            Terminal.line("Use writewake help COMMAND for details. See docs/cli.md for engineering tools.")
            return
        }
        if topic == "setup" || topic == "uninstall" {
            Terminal.heading("writewake  •  \(topic)")
            Terminal.line(topic == "setup"
                ? "Install smartmontools and put smartctl on PATH. Homebrew installs it for you. Run writewake doctor, then writewake sample twice several minutes apart for your first interval. Run writewake watch in the foreground, or brew services start writewake for a background watcher."
                : "Stop a foreground watch with Ctrl-C. Homebrew: brew services stop writewake, then brew uninstall writewake. Install script: rerun it with --uninstall. Neither removes history in ~/Library/Application Support/writewake. For a staged pilot, use tools/uninstall-user-agent.sh with the approved stage.")
            Terminal.line("See docs/install.md and docs/service.md.")
            Terminal.line("This command changes nothing.")
            return
        }
        guard let entry = entries[topic] else { throw WritewakeError("Unknown help topic '\(topic)'. Try writewake --help.") }
        Terminal.heading("writewake \(topic)")
        Terminal.line(entry.description)
        Terminal.line("Usage  writewake \(topic) \(entry.usage)")
        if topic == "watch" {
            Terminal.line("Rules  --write-gb-hour N  --block-gb-hour N  --block-min-bytes N  --sustained-gb-hour N  --sustained-count N")
            Terminal.line("Optional diagnostics  --auto-capture  --capture-duration N  --capture-cooldown N  --capture-daily-limit N  --suppress-on-battery")
            Terminal.line("Pilot only  --pilot --state DIRECTORY --smartctl PATH. See docs/service.md.")
        }
        if !topic.hasPrefix("pilot-") && !["version", "trace-summary", "process-probe"].contains(topic) {
            Terminal.line("State  --state DIRECTORY  (default ~/Library/Application Support/writewake)")
            if !["doctor", "devices"].contains(topic) && !queries.contains(aliases[topic] ?? topic) { Terminal.line("Storage  --budget-mb N  (default 100)") }
        }
        let example = entry.example.isEmpty && !entry.usage.hasPrefix("[") ? entry.usage : entry.example
        Terminal.line("Example  writewake \(topic)" + (example.isEmpty ? "" : " " + example))
    }
}
