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
                case .loading: PanelOpening { LoadingView() }
                case .empty: PanelOpening { EmptyHistoryView(showsMark: false) }
                case .failed(let message): PanelOpening { FailedView(message: message) { store.refresh(force: true) } }
                case .ready(let page) where page.days.isEmpty: StartingView(store: store, overview: page.overview)
                case .ready(let page): GlancePage(store: store, page: page, navigator: navigator)
                }
            }
            Rectangle().fill(Style.line).frame(height: 1)
            GlanceFooter(store: store, navigator: navigator)
        }
        .frame(width: 348)
        .seaColours()
        .background { Style.ground.ignoresSafeArea() }
    }
}

/// A strip of water above screens that have no numbers yet.
private struct PanelOpening<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            Masthead(shore: 44) { WakeMark(size: 22).padding(.horizontal, Style.gutter).padding(.top, 14).padding(.bottom, 10) }
            content.padding(.top, 30)
        }
    }
}

private struct LoadingView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text("Reading your history").foregroundStyle(Style.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }
}

/// The watcher has saved its first reading, but writes need two.
private struct StartingView: View {
    let store: Store
    let overview: Overview
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Masthead {
                VStack(alignment: .leading, spacing: 14) {
                    HStack { WakeMark(size: 22); Spacer(); HealthBadge(health: overview.health) }
                    if overview.monitor.isHealthy { Headline(text: "Your first numbers are on the way", emphasis: "on the way", size: 22) }
                    else { Headline(text: "No writes recorded yet", emphasis: "yet", size: 22) }
                }
                .padding(.horizontal, Style.gutter).padding(.top, 14).padding(.bottom, 10)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("writewake compares readings taken five minutes apart, so the first totals appear a few minutes after monitoring starts. Comparisons with your usual day appear after five days.")
                    .foregroundStyle(Style.muted).fixedSize(horizontal: false, vertical: true)
                MonitorNotice(store: store, monitor: overview.monitor)
            }
            .padding(.horizontal, Style.gutter).padding(.top, 60).padding(.bottom, Style.gutter)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmptyHistoryView: View {
    var showsMark = true
    private let control = ServiceControl.detect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsMark { WakeMark(size: 34) }
            Headline(text: "No history yet", emphasis: "yet", size: 24)
            Text("The writewake watcher records SSD activity in the background. Start it once, and your first numbers appear in about five minutes.")
                .foregroundStyle(Style.muted).fixedSize(horizontal: false, vertical: true)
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
            Text(command).font(.callout.monospaced()).foregroundStyle(.white).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
            }
            .buttonStyle(SeaButton()).environment(\.colorScheme, .dark).help("Copy this command")
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .background(Style.abyss, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Style.line.opacity(0.6)) }
    }
}

struct FailedView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Notice(title: "Your history could not be read", message: message, action: ("Try again", retry))
            Text("Nothing was changed. This checks the files and suggests a fix:").font(.callout).foregroundStyle(Style.muted)
                .fixedSize(horizontal: false, vertical: true)
            CommandRow(command: "writewake doctor")
        }
        .padding(Style.gutter)
    }
}

struct GlancePage: View {
    let store: Store
    let page: Page
    let navigator: Navigator
    private var overview: Overview { page.overview }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Masthead { header.padding(.horizontal, Style.gutter).padding(.top, 14).padding(.bottom, 14) }
            VStack(alignment: .leading, spacing: 20) {
                notices
                DayChart(days: DayBytes.recent(page.days.map { DayBytes(day: $0.day, bytes: $0.writtenBytes) }, count: 14, until: overview.asOf),
                         usual: overview.usualDayBytes) { navigator.show(.period(.day($0))) }
                let rows = GlanceWriters.rows(overview)
                if !rows.isEmpty { writers(rows) }
                events
            }
            .padding(.horizontal, Style.gutter).padding(.top, 50).padding(.bottom, Style.gutter)
        }
    }

    @ViewBuilder private var notices: some View {
        if overview.health.level == .attention || !overview.monitor.isHealthy {
            VStack(alignment: .leading, spacing: 10) {
                if overview.health.level == .attention {
                    Notice(title: overview.health.headline, message: "Back up this Mac now. " + overview.health.reasons.joined(separator: " "))
                }
                MonitorNotice(store: store, monitor: overview.monitor)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                WakeMark(size: 22)
                Spacer()
                HealthBadge(health: overview.health)
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Figure(text: overview.todayBytes.map(Readable.bytes) ?? "No data")
                Text("today").font(.title3).foregroundStyle(Style.muted)
            }
            HStack(spacing: 5) {
                if overview.level.isHigh { Image(systemName: "arrow.up.right").foregroundStyle(Style.warning).accessibilityHidden(true) }
                Headline(text: overview.verdict, emphasis: overview.verdictEmphasis, size: 15)
            }
            Text(comparison).foregroundStyle(Style.muted)
            if let note = overview.undatedNote {
                Text(note).font(.caption).foregroundStyle(Style.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var comparison: String {
        if let usual = overview.usualByNowBytes { return "Usually \(Readable.bytes(usual)) by now" }
        return "Comparisons appear after five days of use"
    }

    private func writers(_ rows: [GlanceWriters.Row]) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            SectionTitle("Who wrote most", trailing: "Last 24 hours")
            let largest = rows.map(\.bytes).max() ?? 0
            ForEach(rows) { row in
                WriterRow(name: row.name, bytes: row.bytes, largest: largest, tint: row.tint, icon: row.icon)
            }
            if overview.includesOtherDisks {
                Text(Overview.otherDisksNote).font(.caption).foregroundStyle(Style.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var events: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Busy periods", trailing: "Last 7 days").padding(.bottom, 4)
            if overview.events.isEmpty {
                Text("None. Bursts over 2 GB show up here.").foregroundStyle(Style.muted)
            }
            ForEach(overview.events.prefix(3)) { event in
                EventButton(event: event) { navigator.show(.period(.event(event.id))) }
            }
            if overview.events.count > 3 {
                SeaLink(title: "Show all \(overview.events.count)") { navigator.show(.days) }.padding(.top, 4)
            }
        }
    }
}

enum GlanceWriters {
    static let unmatched = "Not matched to an app"
    struct Row: Identifiable {
        enum ID: Hashable { case writer(String), swap, other, unmatched }
        let id: ID
        let bytes: UInt64
        let icon: SourceIcon?

        var name: String {
            switch id {
            case .writer(let name): name
            case .swap: Palette.swapping
            case .other: Palette.other
            case .unmatched: GlanceWriters.unmatched
            }
        }

        var tint: Color {
            switch id {
            case .writer: Style.first
            case .swap: Style.swap
            case .other, .unmatched: Style.rest
            }
        }
    }

    static func rows(_ overview: Overview) -> [Row] {
        guard !overview.apps.isEmpty || overview.swapBytes > 0 else { return [] }
        var rows = overview.apps.map { Row(id: .writer($0.name), bytes: $0.writtenBytes, icon: SourceIcon(bundle: $0.bundle, category: $0.category, kind: $0.kind)) }
        if overview.swapBytes > 0 {
            rows.append(Row(id: .swap, bytes: overview.swapBytes, icon: SourceIcon(bundle: nil, category: .memory, kind: .kernel)))
        }
        rows.sort { $0.bytes > $1.bytes }
        let named = overview.allWriterBytes
        let missing = overview.last24HoursBytes.flatMap { total -> UInt64? in
            guard total > named, Double(total - named) >= 0.1 * Double(total) else { return nil }
            return total - named
        }
        let limit = missing == nil ? 5 : 4
        if rows.count > limit {
            rows = Array(rows.prefix(limit - 1))
            let other = named - rows.reduce(0) { $0 + $1.bytes }
            rows.append(Row(id: .other, bytes: other, icon: nil))
        }
        if let missing {
            rows.append(Row(id: .unmatched, bytes: missing, icon: SourceIcon(bundle: nil, category: .other, kind: .system)))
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
            .foregroundStyle(good ? AnyShapeStyle(Style.good) : health.level == .attention ? AnyShapeStyle(Style.warning) : AnyShapeStyle(Style.muted))
            .help(detail)
            .accessibilityHint(detail)
    }

    private var detail: String {
        [health.percentageUsed.map { "\($0)% of rated life used" }, health.lifetimeWrittenBytes.map { Readable.bytes($0) + " written in its lifetime" },
         health.temperature.map { "\($0) °C" }].compactMap { $0 }.joined(separator: ", ")
    }
}

struct MonitorNotice: View {
    let store: Store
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
            failure = await store.changeMonitoring { await control.run(monitor.state == .delayed ? .restart : .start) }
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
                        .font(.caption).foregroundStyle(Style.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Readable.bytes(event.writtenBytes)).monospacedDigit().fontWeight(.medium)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(hovering ? Style.raised : .clear)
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
                    Text(status(monitor, now: context.date)).foregroundStyle(Style.muted).lineLimit(1)
                }
                .help("Readings are saved every 15 minutes, and sooner during a burst.")
            }
            Spacer()
            Button("Explore") { navigator.show(navigator.place ?? .days) }.keyboardShortcut("o").buttonStyle(SeaButton())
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
