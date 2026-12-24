import SwiftUI
import WritewakeCore

/// The panel under the menu bar icon. It answers: is this normal, who wrote it, was there a burst?
struct GlanceView: View {
    let store: Store
    let navigator: Navigator

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch store.phase {
                case .loading: LoadingView()
                case .empty: EmptyHistoryView()
                case .failed(let message): FailedView(message: message) { store.refresh(force: true) }
                case .ready(let page) where page.days.isEmpty: StartingView(overview: page.overview)
                case .ready(let page): GlancePage(page: page, navigator: navigator)
                }
            }
            Divider()
            GlanceFooter(store: store, navigator: navigator)
        }
        .frame(width: 348)
    }
}

private struct LoadingView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text("Reading your history").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }
}

/// The watcher has saved its first reading, but writes need two.
private struct StartingView: View {
    let overview: Overview
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HealthBadge(health: overview.health)
            Text(overview.monitor.isHealthy ? "Your first numbers are on the way" : "No writes recorded yet").font(.title3.weight(.semibold))
            Text("writewake compares readings taken five minutes apart, so the first totals appear a few minutes after monitoring starts. Comparisons with your usual day appear after five days.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            MonitorNotice(monitor: overview.monitor)
        }
        .padding(Style.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmptyHistoryView: View {
    private let control = ServiceControl.detect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WakeMark(size: 34).foregroundStyle(.primary)
            Text("No history yet").font(.title3.weight(.semibold))
            Text("The writewake watcher records SSD activity in the background. Start it once, and your first numbers appear in about five minutes.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            CommandRow(command: control.brew == nil ? "brew install glnarayanan/harbor/writewake" : control.command(.start))
        }
        .padding(Style.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A command to run in Terminal, with a copy button.
struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy this command")
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Style.faint, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct FailedView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Notice(title: "Your history could not be read", message: message, action: ("Try again", retry))
            Text("Nothing was changed. This checks the files and suggests a fix:").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CommandRow(command: "writewake doctor")
        }
        .padding(Style.gutter)
    }
}

private struct GlancePage: View {
    let page: Page
    let navigator: Navigator
    private var overview: Overview { page.overview }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                header
                if overview.health.level == .attention {
                    Notice(title: overview.health.headline, message: "Back up this Mac now. " + overview.health.reasons.joined(separator: " "))
                }
                MonitorNotice(monitor: overview.monitor)
            }
            DayChart(days: DayBytes.recent(page.days.map { DayBytes(day: $0.day, bytes: $0.writtenBytes) }, count: 14, until: overview.asOf),
                     usual: overview.usualDayBytes) { navigator.show(.period(.day($0))) }
            if !overview.apps.isEmpty { writers }
            events
        }
        .padding(Style.gutter)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(overview.todayBytes.map(Readable.bytes) ?? "No data").font(.system(size: 32, weight: .semibold)).monospacedDigit()
                Text("today").font(.title3).foregroundStyle(.secondary)
                Spacer()
                HealthBadge(health: overview.health)
            }
            HStack(spacing: 5) {
                if overview.level.isHigh { Image(systemName: "arrow.up.right").foregroundStyle(Style.warning).accessibilityHidden(true) }
                Text(overview.verdict).fontWeight(.medium)
            }
            Text(comparison).foregroundStyle(.secondary)
            if let note = overview.undatedNote {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var comparison: String {
        if let usual = overview.usualByNowBytes { return "Usually \(Readable.bytes(usual)) by now" }
        return "Comparisons appear after five days of use"
    }

    private var writers: some View {
        VStack(alignment: .leading, spacing: 11) {
            SectionTitle("Who wrote most", trailing: "Last 24 hours")
            let rows = GlanceWriters.rows(overview)
            let largest = rows.map(\.bytes).max() ?? 0
            ForEach(rows.prefix(5)) { row in
                if row.name == GlanceWriters.unmatched {
                    WriterRow(name: row.name, bytes: row.bytes, largest: largest, tint: Style.rest, icon: row.icon)
                } else {
                    WriterRow(name: row.name, bytes: row.bytes, largest: largest, icon: row.icon)
                }
            }
            if overview.includesOtherDisks {
                Text(Overview.otherDisksNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var events: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Busy periods", trailing: "Last 7 days").padding(.bottom, 4)
            if overview.events.isEmpty {
                Text("None. Bursts over 2 GB show up here.").foregroundStyle(.secondary)
            }
            ForEach(overview.events.prefix(3)) { event in
                EventButton(event: event) { navigator.show(.period(.event(event.id))) }
            }
            if overview.events.count > 3 {
                Button("Show all \(overview.events.count)") { navigator.show(.days) }
                    .buttonStyle(.link).padding(.top, 4)
            }
        }
    }
}

enum GlanceWriters {
    static let unmatched = "Not matched to an app"
    struct Row: Identifiable { var id: String { name }; let name: String; let bytes: UInt64; let icon: SourceIcon? }

    static func rows(_ overview: Overview) -> [Row] {
        var rows = overview.apps.map { Row(name: $0.name, bytes: $0.writtenBytes, icon: SourceIcon(bundle: $0.bundle, category: $0.category, kind: $0.kind)) }
        if overview.swapBytes > 0 {
            rows.append(Row(name: "Memory swapping", bytes: overview.swapBytes, icon: SourceIcon(bundle: nil, category: .memory, kind: .kernel)))
        }
        rows.sort { $0.bytes > $1.bytes }
        let named = rows.reduce(0) { $0 + $1.bytes }
        if let total = overview.last24HoursBytes, total > named, Double(total - named) >= 0.1 * Double(total) {
            rows = Array(rows.prefix(4)) + [Row(name: unmatched, bytes: total - named, icon: SourceIcon(bundle: nil, category: .other, kind: .system))]
        }
        return rows
    }
}

struct HealthBadge: View {
    let health: SSDHealth
    var body: some View {
        let good = health.level == .good
        Label(good ? "SSD healthy" : health.level == .attention ? "SSD problem" : "Health unknown",
              systemImage: good ? "checkmark.circle.fill" : health.level == .attention ? "exclamationmark.triangle.fill" : "questionmark.circle")
            .font(.callout.weight(.medium))
            .foregroundStyle(good ? AnyShapeStyle(Style.good) : health.level == .attention ? AnyShapeStyle(Style.warning) : AnyShapeStyle(.secondary))
            .help(detail)
            .accessibilityHint(detail)
    }

    private var detail: String {
        [health.percentageUsed.map { "\($0)% of rated life used" }, health.lifetimeWrittenBytes.map { Readable.bytes($0) + " written in its lifetime" },
         health.temperature.map { "\($0) °C" }].compactMap { $0 }.joined(separator: ", ")
    }
}

struct MonitorNotice: View {
    let monitor: MonitorStatus
    @State private var failure: String?
    @State private var working = false

    var body: some View {
        if !monitor.isHealthy {
            let control = ServiceControl.detect()
            Notice(title: monitor.headline, message: failure ?? message(control),
                   action: control.brew == nil || monitor.state == .running ? nil
                    : (working ? "Starting…" : monitor.state == .delayed ? "Restart monitoring" : "Start monitoring", { start(control) }))
        }
    }

    private func message(_ control: ServiceControl) -> String {
        if let problem = monitor.problem { return problem }
        switch monitor.state {
        case .delayed: return "Nothing was saved in the last \(Readable.duration(monitor.awakeSecondsSinceSave ?? 0)) of awake time. These numbers may be out of date."
        default: return control.brew == nil ? "New activity is not recorded. Run writewake watch in a terminal to continue."
            : "New activity is not recorded, so these numbers are out of date."
        }
    }

    private func start(_ control: ServiceControl) {
        guard !working else { return }
        working = true
        Task {
            failure = await control.run(monitor.state == .delayed ? .restart : .start)
            working = false
        }
    }
}

struct EventButton: View {
    let event: ActivityEvent
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Readable(locale: .current).range(event.start, event.end)).lineLimit(1)
                    Text(event.topSources.isEmpty ? "No app detail" : event.topSources.prefix(2).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Readable.bytes(event.writtenBytes)).monospacedDigit().fontWeight(.medium)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(hovering ? Style.faint : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .onHover { hovering = $0 }
        .accessibilityHint("Shows what happened")
    }
}

private struct GlanceFooter: View {
    let store: Store
    let navigator: Navigator

    var body: some View {
        HStack(spacing: 6) {
            if let monitor = store.page?.overview.monitor {
                Circle().fill(monitor.isHealthy ? Style.good : Style.warning).frame(width: 7, height: 7).accessibilityHidden(true)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(status(monitor, now: context.date)).foregroundStyle(.secondary).lineLimit(1)
                }
                .help("Readings are saved every 15 minutes, and sooner during a burst.")
            }
            Spacer()
            Button("Explore") { navigator.show(navigator.place ?? .days) }.keyboardShortcut("o")
                .disabled(store.page == nil)
            Menu {
                Button("Refresh") { store.refresh(force: true) }.keyboardShortcut("r")
                Button("Settings…") { navigator.openSettings() }.keyboardShortcut(",")
                Divider()
                Button("Quit writewake") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More")
        }
        .font(.callout)
        .padding(.horizontal, Style.gutter).padding(.vertical, 10)
    }

    private func status(_ monitor: MonitorStatus, now: Date) -> String {
        guard let saved = monitor.lastSaved else { return monitor.headline }
        let age = now.timeIntervalSince(saved)
        return age < 90 ? "Saved just now" : "Saved \(Readable.duration(age)) ago"
    }
}
