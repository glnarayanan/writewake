import Darwin
import Foundation
import SentinelCore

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
    static let sections: [(String, [String])] = [
        ("Start here", ["overview", "doctor", "devices", "sample"]),
        ("Explore history", ["status", "report", "processes", "anomalies", "incidents", "inspect"]),
        ("Monitor and diagnose", ["watch", "capture", "pause", "resume"]),
        ("Manage data", ["export", "import", "backup", "prune"]),
        ("Pilot and engineering", ["pilot-health", "pilot-trust", "pilot-prepare", "pilot-reset", "process-probe", "trace-summary"])
    ]
    static let entries: [String: Entry] = [
        "overview": Entry("[--json]", "Read the last 24 hours without opening history for writing.", "--state DIRECTORY"),
        "status": Entry("[--json]", "Show SMART health and today's observed writes. Includes the latest detection source."),
        "report": Entry("[--today | --days N | --lifetime] [--device ID] [--json]", "Inspect host writes and qualified rates. Days range from 1 to 36500.", "--days 7 --json"),
        "processes": Entry("[--days N] [--group process|application|bundle|ownership] [--json]", "Rank process I/O from stored summaries. Defaults to the latest batch. Select 1–30 days with --days.", "--days 1 --group application"),
        "anomalies": Entry("[--json]", "List recent detection rules and their observation times."),
        "incidents": Entry("[--json]", "List anomaly and capture IDs for inspection."),
        "inspect": Entry("ID [--json]", "Review a trigger, its evidence and any subsequent capture. Get an ID from incidents.", "INCIDENT_UUID --json"),
        "doctor": Entry("[--json]", "Check live access, dependencies and history integrity. Use a regular account."),
        "devices": Entry("[--json]", "Discover physical storage and available block counters."),
        "sample": Entry("[--json]", "Persist one SMART and system sample. Requires smartctl for SSD counters."),
        "watch": Entry("[--interval 15|30|60|300] [--smart-interval N] [--count N] [--runtime N] [--history-minutes N] [--json | --quiet] [--metrics] [--smartctl PATH]",
                       "Run a foreground collector. Default native and SMART periods are 30 and 300 seconds. Ctrl-C stops it.", "--interval 30 --count 3"),
        "capture": Entry("[--duration N] [--anomaly ID] [--trace-stdin] [--json]", "Record a 1–300 second trace. Live tracing needs separate sudo authorization. Use --trace-stdin for supplied input.", "--duration 10"),
        "pause": Entry("[--json]", "Pause automatic tracing only. Measurements continue."),
        "resume": Entry("[--json]", "Clear diagnostic suppression. This does not enable tracing."),
        "export": Entry("[--format json|csv] [--device ID]", "Write measurement history to stdout. Keep exports private.", "--format csv"),
        "import": Entry("FILE [--device ID] [--json]", "Store a Sentinel archive or timestamped smartctl JSON as checkpoints.", "Examples/smartctl-checkpoint.json --device example-ssd"),
        "backup": Entry("FILE [--json]", "Save SQLite history to a new file. Choose a private directory.", "history-copy.sqlite3"),
        "prune": Entry("[--days N]", "Delete a bounded batch of expired diagnostic evidence. Default retention is 30 days.", "--days 30"),
        "process-probe": Entry("[--seconds N] [--details]", "Measure native visibility and process I/O over 1–300 seconds as JSON.", "--seconds 30"),
        "trace-summary": Entry("--disk NAME [--disk NAME ...]", "Read fs_usage lines on stdin and emit a redacted JSON summary.", "--disk BSD_NAME"),
        "pilot-health": Entry("--state DIRECTORY", "Inspect the pilot lock, committed freshness and failures as JSON."),
        "pilot-reset": Entry("--state DIRECTORY", "Clear a stopped pilot's safety latch only after resolving its cause."),
        "pilot-prepare": Entry("--state DIRECTORY", "Reserve an empty private directory for an approved pilot."),
        "pilot-trust": Entry("[--executable | --directory | --smartctl] [--private] [--resolve] PATH", "Validate an unprivileged pilot path.", "--smartctl ABSOLUTE_PATH"),
        "version": Entry("[--json]", "Print the working version.")
    ]

    static func show(_ topic: String?, json: Bool) throws {
        if json {
            guard let topic else { try emit(entries); return }
            if let entry = entries[topic] { try emit([topic: entry]); return }
            if ["setup", "uninstall"].contains(topic) {
                try emit(["topic": topic, "guide": "docs/service.md"])
                return
            }
            throw SentinelError("Unknown help topic. Try ssd-sentinel --help.")
        }
        guard let topic else {
            Terminal.heading("SSD Sentinel  \(Terminal.version)")
            Terminal.line("Usage  ssd-sentinel [COMMAND] [--state DIRECTORY] [options]")
            Terminal.line("Run without arguments for a read-only overview.")
            for (name, commands) in sections {
                print()
                Terminal.heading(name)
                if name == "Pilot and engineering" {
                    Terminal.line(commands.joined(separator: "  "))
                    continue
                }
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
            Terminal.line("Try  ssd-sentinel report --help  or  ssd-sentinel help setup")
            Terminal.line("Other topics  help uninstall, --version, -h")
            return
        }
        if topic == "setup" || topic == "uninstall" {
            Terminal.heading("SSD Sentinel  •  \(topic)")
            Terminal.line(topic == "setup"
                ? "Build with Swift 6 and Apple Command Line Tools. Install smartmontools separately from a trusted source. Put smartctl on PATH, then run ssd-sentinel doctor."
                : "Stop a foreground watch with Ctrl-C. For an installed pilot, verify the loaded target before using tools/uninstall-user-agent.sh with the approved stage. It preserves data and release pairs.")
            Terminal.line("See docs/service.md for reviewed service procedures. This command changes nothing.")
            return
        }
        guard let entry = entries[topic] else { throw SentinelError("Unknown help topic '\(topic)'. Try ssd-sentinel --help.") }
        Terminal.heading("ssd-sentinel \(topic)")
        Terminal.line(entry.description)
        Terminal.line("Usage  ssd-sentinel \(topic) \(entry.usage)")
        if topic == "watch" {
            Terminal.line("Rules  --write-gb-hour N  --block-gb-hour N  --block-min-bytes N  --sustained-gb-hour N  --sustained-count N")
            Terminal.line("Optional diagnostics  --auto-capture  --capture-duration N  --capture-cooldown N  --capture-daily-limit N  --suppress-on-battery")
            Terminal.line("Pilot only  --pilot --state DIRECTORY --smartctl PATH. See docs/service.md.")
        }
        if !topic.hasPrefix("pilot-") && !["version", "trace-summary", "process-probe"].contains(topic) {
            Terminal.line("State  --state DIRECTORY  (default ~/Library/Application Support/SSD Sentinel)")
            if topic != "overview" { Terminal.line("Storage  --budget-mb N  (default 100)") }
        }
        let example = entry.example.isEmpty && !entry.usage.hasPrefix("[") ? entry.usage : entry.example
        Terminal.line("Example  ssd-sentinel \(topic)" + (example.isEmpty ? "" : " " + example))
    }
}
