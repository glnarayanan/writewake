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
        let indent = String(rest.prefix { $0 == " " })
        repeat {
            var end = rest.endIndex
            if let cut = rest.index(rest.startIndex, offsetBy: columns, limitedBy: rest.endIndex), cut != rest.endIndex {
                end = rest[..<cut].lastIndex(of: " ") ?? cut
                if rest[..<end].allSatisfy({ $0 == " " }) { end = cut }
            }
            let piece = String(rest[..<end])
            print(heading && styled ? "\u{1B}[1;36m\(piece)\u{1B}[0m" : piece)
            rest = rest[end...].drop(while: { $0 == " " })
            if !rest.isEmpty, indent.count < columns / 3 { rest = (indent + rest)[...] }
        } while !rest.isEmpty
    }

    static func heading(_ text: String) { line(text, heading: true) }

    enum Style: String {
        case plain = "", strong = "1", quiet = "2", accent = "36", good = "1;32", warning = "1;33"
    }

    /// One line of styled parts. Anything too long falls back to plain wrapping.
    static func text(_ parts: [(String, Style)]) {
        var parts = parts.map { (safe($0.0), $0.1) }
        while let last = parts.last, last.0.allSatisfy({ $0 == " " }) { parts.removeLast() }
        guard !parts.isEmpty else { return }
        parts[parts.count - 1].0 = String(parts[parts.count - 1].0.reversed().drop { $0 == " " }.reversed())
        let plain = parts.map(\.0).joined()
        guard styled, plain.count <= columns else { return line(plain) }
        print(parts.map { $0.1 == .plain ? $0.0 : "\u{1B}[\($0.1.rawValue)m\($0.0)\u{1B}[0m" }.joined())
    }

    /// A bullet whose wrapped lines stay indented.
    static func item(_ text: String) {
        var rest = safe(text).split(separator: " ")[...]
        var prefix = "  • "
        while !rest.isEmpty {
            var current = prefix + rest.removeFirst()
            while let next = rest.first, current.count + 1 + next.count <= columns { current += " " + next; rest.removeFirst() }
            line(current)
            prefix = "    "
        }
    }

    /// Set once from --utc before any output.
    nonisolated(unsafe) static var utc = false
    static var readable: Readable { Readable(timeZone: utc ? TimeZone(identifier: "UTC")! : .current) }

    static func timestamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = readable.calendar.timeZone
        format.dateFormat = utc ? "yyyy-MM-dd HH:mm:ss 'UTC'" : "yyyy-MM-dd HH:mm:ss"
        return format.string(from: date)
    }

    static func clock(_ date: Date, _ readable: Readable) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = readable.calendar.timeZone
        format.dateFormat = "HH:mm:ss"
        return format.string(from: date)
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
    static let aliases = ["top": "processes", "history": "report", "explain": "investigate", "summary": "overview"]
    static let queries: Set<String> = ["overview", "health", "status", "report", "processes",
                                       "incidents", "anomalies", "inspect", "export", "backup",
                                       "events", "investigate", "apps"]
    static let sections: [(String, [String])] = [
        ("Start here", ["overview", "status", "health", "doctor", "setup"]),
        ("Find out what happened", ["events", "investigate", "apps", "history"]),
        ("Evidence and data", ["top", "anomalies", "incidents", "inspect", "export"]),
        ("Controls", ["pause", "resume", "uninstall"])
    ]
    static let entries: [String: Entry] = {
        var commands = [
        "health": Entry("[--json]", "Show the latest recorded SSD health, wear and lifetime counters."),
        "setup": Entry("", "Show setup instructions without installing anything."),
        "uninstall": Entry("", "Show removal instructions and data safeguards."),
        "overview": Entry("[--details] [--utc] [--json]", "Show SSD health, today's writes, top apps and busy periods. Add --details for raw counters and collection quality. --json keeps its original fields. Use writewake summary --json for this page as data."),
        "events": Entry("[--days N] [--utc] [--json]", "List busy periods, newest first. Each groups every alert about the same burst. Defaults to 14 days.", "--days 30"),
        "investigate": Entry("[latest | ID | TIME | DAY] [--from TIME --to TIME] [--last 2h] [--utc] [--json]", "Explain one period. Shows when, who, how unusual it was and what to do. Times are local, such as 14:05, yesterday or 2026-12-24.", "--from 14:00 --to 15:00"),
        "apps": Entry("[NAME] [--days N] [--utc] [--json]", "Rank apps, services and memory swapping by data written. Name one to see its daily history.", "--days 7"),
        "status": Entry("[--utc] [--json]", "Check that monitoring works and show today's writes. Includes the latest detection source."),
        "report": Entry("[--today | --days N | --lifetime] [--device ID] [--json]", "Show writes for each day, then SSD counters and rates. Days range from 1 to 36500.", "--days 7 --json"),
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
            Terminal.line("Run without arguments for an overview. Reading never changes your history.")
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
                        Terminal.line("  " + key.padding(toLength: 14, withPad: " ", startingAt: 0) + summary)
                    }
                }
            }
            print()
            Terminal.line("Try  writewake investigate latest  or  writewake apps --days 7")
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
