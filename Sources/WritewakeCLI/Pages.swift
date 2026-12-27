import Foundation
import WritewakeCore

// Pages for people. Every number comes from Insights, which the menu bar companion also uses.

private let barWidth = 16

private func bar(_ value: UInt64, of largest: UInt64) -> String {
    guard largest > 0, value > 0 else { return "" }
    let eighths = max(1, Int((Double(value) / Double(largest) * Double(barWidth * 8)).rounded()))
    let partial = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"][eighths % 8]
    return String(repeating: "█", count: eighths / 8) + partial
}

/// Columns on a wide terminal. On a narrow one, the name and then its details.
private func row(_ name: String, _ amount: String, bar: String? = nil, _ detail: String = "", nameWidth: Int = 24) {
    if Terminal.columns < 64 {
        Terminal.line("  \(name)  \(amount)")
        if !detail.isEmpty { Terminal.line("    " + detail) }
        return
    }
    let title = name.count > nameWidth ? String(name.prefix(nameWidth - 1)) + "…" : name
    var parts: [(String, Terminal.Style)] = [("  " + title.padding(toLength: nameWidth, withPad: " ", startingAt: 0), .plain),
                                             (String(repeating: " ", count: max(1, 10 - amount.count)) + amount + "  ", .strong)]
    if let bar { parts.append((bar.padding(toLength: barWidth + 2, withPad: " ", startingAt: 0), .accent)) }
    parts.append((detail, .quiet))
    Terminal.text(parts)
}

private func bullets(_ items: [String]) { for item in items { Terminal.item(item) } }

private func eventRow(_ event: ActivityEvent, _ insights: Insights) {
    let detail = event.topSources.isEmpty ? "no app activity saved" : event.topSources.prefix(2).joined(separator: ", ")
    row(insights.readable.range(event.start, event.end, now: insights.now), Readable.bytes(event.writtenBytes), "  " + event.id + "  " + detail)
}

func monitorLines(_ status: MonitorStatus, _ insights: Insights?) -> [String] {
    var lines = [status.headline + (status.lastSaved.map { ". Last saved " + (insights?.readable ?? Terminal.readable).moment($0) } ?? "") + "."]
    if let problem = status.problem { lines.append(problem) }
    switch status.state {
    case .running, .starting: break
    case .delayed: lines.append("Nothing was saved in \(Readable.duration(status.awakeSecondsSinceSave ?? 0)) of awake time. Run writewake doctor, then restart it with brew services restart writewake.")
    case .stopped: lines.append("Start it with brew services start writewake, or run writewake watch in a terminal.")
    case .never: lines.append("Run writewake setup to begin.")
    }
    return lines
}

func overviewPage(_ insights: Insights, utc: Bool) {
    let page = insights.overview()
    Terminal.heading("writewake")
    print()
    let health = page.health
    var facts: [String] = []
    if let used = health.percentageUsed { facts.append("\(used)% of rated life used") }
    if let bytes = health.lifetimeWrittenBytes { facts.append("\(Readable.bytes(bytes)) written in its lifetime") }
    if let temperature = health.temperature { facts.append("\(temperature) °C") }
    Terminal.text([(health.headline, health.level == .good ? .good : health.level == .attention ? .warning : .strong)])
    if !facts.isEmpty { Terminal.line(facts.joined(separator: ", ")) }
    for reason in health.reasons { Terminal.line(reason) }
    if let outlook = health.outlook { Terminal.line(outlook) }
    print()
    Terminal.text([(page.verdict, [.high, .veryHigh].contains(page.level) ? .warning : .strong)])
    if let last = page.last24HoursBytes { row("Last 24 hours", Readable.bytes(last)) }
    if let today = page.todayBytes {
        row("Today", Readable.bytes(today), page.usualByNowBytes.map { "  usually \(Readable.bytes($0)) by now" } ?? "")
    }
    if let note = page.undatedNote { Terminal.line(note) }
    if let usual = page.usualDayBytes { row("Usual full day", Readable.bytes(usual)) }
    else if page.level == .learning, page.last24HoursBytes != nil {
        Terminal.line("A comparison appears after five days of use.")
    }
    if !page.apps.isEmpty || page.swapBytes > 0 {
        print()
        Terminal.heading("Who wrote most, last 24 hours")
        writers(page.apps, swap: page.swapBytes, total: page.last24HoursBytes, limit: 6, allWriterBytes: page.allWriterBytes)
        if page.includesOtherDisks { Terminal.line(Overview.otherDisksNote) }
    }
    if page.events.isEmpty {
        if page.last24HoursBytes != nil { print(); Terminal.line("No busy periods in the last 7 days.") }
    } else {
        print()
        Terminal.heading("Busy periods, last 7 days")
        for event in page.events.prefix(5) { eventRow(event, insights) }
        if page.events.count > 5 { Terminal.line("  and \(page.events.count - 5) more. Run writewake events.") }
    }
    print()
    for line in monitorLines(page.monitor, insights) { Terminal.line(line) }
    if utc { Terminal.line("Times are in UTC.") }
    print()
    Terminal.line(page.events.isEmpty ? "Next  writewake history --days 14  or  writewake apps"
        : "Next  writewake investigate \(page.events[0].id)  or  writewake apps")
}

private func writers(_ apps: [AppUsage], swap: UInt64, total: UInt64?, limit: Int, allWriterBytes: UInt64? = nil) {
    var rows = apps.map { ($0.name, $0.writtenBytes, $0.typicalDayBytes.map { "usually \(Readable.bytes($0))/day" } ?? "") }
    if swap > 0 { rows.append(("Memory swapping", swap, "memory moved to SSD")) }
    rows.sort { $0.1 > $1.1 }
    let largest = rows.first?.1 ?? 0
    for entry in rows.prefix(limit) { row(entry.0, Readable.bytes(entry.1), bar: bar(entry.1, of: largest), entry.2) }
    let named = allWriterBytes ?? rows.reduce(0) { $0 + $1.1 }
    let listed = rows.prefix(limit).reduce(0) { $0 + $1.1 }
    if named > listed { row("Everything else", Readable.bytes(named - listed)) }
    if let total, total > named, Double(total - named) >= 0.05 * Double(total) {
        row("Not matched to an app", Readable.bytes(total - named), bar: "", "\(Readable.percent(Double(total - named) / Double(total))) of the total")
    }
}

func eventsPage(_ insights: Insights, _ events: [ActivityEvent], days: Int) {
    Terminal.heading("Busy periods, last \(days) days")
    if events.isEmpty {
        Terminal.line("None. A period counts as busy when at least 2 GB is written at more than 20 GB an hour.")
        return
    }
    for event in events { eventRow(event, insights) }
    print()
    Terminal.line("Next  writewake investigate \(events[0].id)")
}

func investigationPage(_ result: Investigation, _ insights: Insights) {
    let readable = insights.readable
    Terminal.heading(readable.range(result.start, result.end, now: insights.now) + (result.eventID.map { "  •  " + $0 } ?? ""))
    Terminal.text([(result.headline, [.high, .veryHigh].contains(result.level) ? .warning : .strong)])
    Terminal.line(result.summary)

    let busy = result.timeline.filter { $0.writtenBytes >= 1_000_000 }
    if busy.count > 1 {
        print()
        Terminal.heading("When")
        // Show the busiest stretches in time order, so a long day still fits on a page.
        let shown = Set(busy.sorted { $0.writtenBytes > $1.writtenBytes }.prefix(14).map(\.start))
        let largest = busy.map(\.writtenBytes).max() ?? 0
        let several = !readable.calendar.isDate(busy[0].start, inSameDayAs: busy[busy.count - 1].start)
        let seconds = !several && result.timeline.contains { $0.end.timeIntervalSince($0.start) < 60 }
        for point in busy where shown.contains(point.start) {
            var names = point.sources.filter { Double($0.writtenBytes) >= 0.1 * Double(point.writtenBytes) }.prefix(2).map(\.name)
            if Double(point.swapBytes) >= 0.25 * Double(point.writtenBytes) { names.append("memory swapping") }
            if names.isEmpty, point.sources.isEmpty { names = ["no app detail"] }
            else if names.isEmpty { names = ["mostly unmatched"] }
            let long = point.end.timeIntervalSince(point.start) > 90
            let time = long && seconds ? readable.time(point.start) + "–" + readable.time(point.end)
                : seconds ? Terminal.clock(point.start, readable) : several ? readable.moment(point.start, now: insights.now)
                : readable.time(point.start)
            row(time, Readable.bytes(point.writtenBytes), bar: bar(point.writtenBytes, of: largest), names.joined(separator: ", "), nameWidth: several ? 18 : 12)
        }
        if busy.count > shown.count { Terminal.line("  and \(busy.count - shown.count) quieter stretches") }
    }

    if !result.contributors.isEmpty || (result.swapBytes ?? 0) > 0 {
        print()
        Terminal.heading("Who")
        var rows = result.contributors.map { item in
            (item.name, item.writtenBytes, [item.share.map(Readable.percent), item.typicalDayBytes.map { "usually \(Readable.bytes($0))/day" },
                                           item.firstSeenHere ? "not seen before" : nil].compactMap { $0 }.joined(separator: ", "))
        }
        if let swap = result.swapBytes, swap > 0 {
            rows.append(("Memory swapping", swap, [result.swapShare.map(Readable.percent), "memory moved to SSD"].compactMap { $0 }.joined(separator: ", ")))
        }
        rows.sort { $0.1 > $1.1 }
        let largest = max(rows.first?.1 ?? 0, result.unexplainedBytes ?? 0)
        // Leave out traces once the leading writers are listed.
        let floor = (result.writtenBytes ?? 0) / 100
        for entry in rows.prefix(8).enumerated().filter({ $0.offset < 3 || $0.element.1 >= floor }).map(\.element) { row(entry.0, Readable.bytes(entry.1), bar: bar(entry.1, of: largest), entry.2) }
        if let missing = result.unexplainedBytes, let total = result.writtenBytes, total > 0, Double(missing) >= 0.02 * Double(total) {
            row("Not matched to an app", Readable.bytes(missing), bar: bar(missing, of: largest), Readable.percent(Double(missing) / Double(total)))
        }
    }

    if !result.findings.isEmpty {
        print()
        Terminal.heading("What the evidence shows")
        // The table above already shows who and how much is unmatched.
        bullets(result.findings.filter { $0.topic != .gap && $0.topic != .contributors }.map { $0.text + ($0.basis == "inferred" ? " (likely, not proven)" : "") })
    }
    print()
    Terminal.heading("What to do")
    bullets(result.nextSteps)

    print()
    Terminal.heading("How complete this is")
    var quality: [String] = []
    if let explained = result.explainedBytes, let total = result.writtenBytes, total > 0 {
        quality.append("\(Readable.percent(Double(explained) / Double(total))) of the writes are matched to apps, services or swapping.")
    }
    if result.coverage.resolutionSeconds > 0 {
        quality.append("Timing is accurate to about \(Readable.duration(result.coverage.resolutionSeconds)).")
    }
    bullets(quality + result.coverage.notes)
    if !result.similar.isEmpty {
        print()
        Terminal.heading(result.eventID == nil ? "Busy periods inside" : "Earlier periods like it")
        for event in result.similar.prefix(5) { eventRow(event, insights) }
    }
}

func appsPage(_ insights: Insights, _ apps: [AppUsage], swap: UInt64, total: UInt64, days: Int) {
    Terminal.heading(days == 1 ? "Who wrote, last 24 hours" : "Who wrote, last \(days) days")
    if apps.isEmpty && swap == 0 { Terminal.line("No app activity is saved for this period."); return }
    writers(apps, swap: swap, total: total, limit: 20)
    guard let first = apps.first else { return }
    print()
    Terminal.line("Helpers count towards the app that started them. Next  writewake apps \"\(first.name)\"")
}

func appPage(_ insights: Insights, _ app: AppUsage) {
    Terminal.heading(app.name)
    if let note = app.note { Terminal.line(note) }
    row("Recorded in total", Readable.bytes(app.writtenBytes))
    if let typical = app.typicalDayBytes { row("Usual active day", Readable.bytes(typical)) }
    row("Days it wrote", "\(app.daysSeen)")
    print()
    let days = insights.appDays(app.name)
    let largest = days.map(\.bytes).max() ?? 0
    for day in days.suffix(14) {
        row(insights.readable.day(day.day, now: insights.now), Readable.bytes(day.bytes), bar: bar(day.bytes, of: largest))
    }
    let events = insights.events.filter { $0.topSources.contains(app.name) }
    if !events.isEmpty {
        print()
        Terminal.heading("Busy periods it led")
        for event in events.suffix(5).reversed() { eventRow(event, insights) }
    }
}

func daysPage(_ insights: Insights, since: Date?) {
    let days = insights.days.filter { day in since.map { day.day >= insights.readable.calendar.startOfDay(for: $0) } ?? true }
    guard !days.isEmpty else { return }
    Terminal.heading("Written each day")
    let largest = days.map(\.writtenBytes).max() ?? 0
    for day in days.reversed() {
        row(insights.readable.day(day.day, now: insights.now), Readable.bytes(day.writtenBytes), bar: bar(day.writtenBytes, of: largest),
            "\(Readable.duration(day.awakeSeconds)) awake" + (day.complete ? "" : ", some time not monitored"))
    }
    if let loose = insights.undated(from: since ?? .distantPast), loose.bytes >= 100_000_000 {
        Terminal.line("Another \(Readable.bytes(loose.bytes)) was written overnight or across days while monitoring was off or the Mac restarted, so no day can claim it.")
    }
    let usual = insights.overview().usualDayBytes
    if let usual { Terminal.line("A usual day is \(Readable.bytes(usual)).") }
    print()
}
