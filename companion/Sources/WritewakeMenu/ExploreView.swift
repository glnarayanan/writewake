import SwiftUI
import WritewakeCore

/// The window for looking closer: days, busy periods, apps and any custom period.
struct ExploreView: View {
    let store: Store
    @Bindable var navigator: Navigator
    @State private var choosing = false

    var body: some View {
        NavigationSplitView {
            List(selection: $navigator.place) {
                Label("Days", systemImage: "calendar").modifier(row(.days))
                if let page = store.page {
                    Section("Busy periods") {
                        if page.events.isEmpty { Text("None recorded").foregroundStyle(Style.muted) }
                        ForEach(page.events) { event in EventLabel(event: event).modifier(row(.period(.event(event.id)))) }
                    }
                    Section("Apps and services, 30 days") {
                        ForEach(page.apps.prefix(15)) { app in
                            HStack(spacing: 8) {
                                SourceIcon(bundle: app.bundle, category: app.category, kind: app.kind, size: 16)
                                Text(app.name).lineLimit(1)
                                Spacer()
                                Text(Readable.bytes(app.writtenBytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .modifier(row(.app(app.name)))
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { Style.raised.ignoresSafeArea() }
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { Style.ground.ignoresSafeArea() }
                .seaColours()
                .toolbar(removing: .title)
                .toolbar {
                    ToolbarItem { Spacer() }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Choose a period", systemImage: "calendar.badge.clock") { choosing = true }
                            .labelStyle(.titleOnly).buttonStyle(SeaButton()).environment(\.colorScheme, .dark)
                            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                                PeriodPicker(since: store.page?.since) { from, to in
                                    choosing = false
                                    navigator.place = .period(.range(from, to))
                                }
                            }
                    }
                }
        }
        .tint(Style.accent)
        .frame(minWidth: 780, minHeight: 520)
    }

    private func row(_ place: Navigator.Place) -> SidebarRow { SidebarRow(place: place, selected: navigator.place == place) }

    @ViewBuilder private var detail: some View {
        switch store.phase {
        case .loading: ProgressView().controlSize(.small)
        case .empty: EmptyHistoryView().frame(maxWidth: 420)
        case .failed(let message): FailedView(message: message) { store.refresh(force: true) }.frame(maxWidth: 460)
        case .ready(let page):
            switch navigator.place {
            case .period(let period): InvestigationView(store: store, navigator: navigator, period: period).navigationTitle("What happened")
            case .app(let name): AppView(store: store, navigator: navigator, name: name).id(name).navigationTitle(name)
            case .days, nil: DaysView(store: store, page: page, navigator: navigator).navigationTitle("Days")
            }
        }
    }
}

/// Selection in the page's teal. The words stay light even when the window is not in front.
private struct SidebarRow: ViewModifier {
    let place: Navigator.Place
    let selected: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, selected ? .dark : scheme)
            .listRowBackground(RoundedRectangle(cornerRadius: 6).fill(selected ? Style.teal : .clear).padding(.horizontal, 10))
            .tag(place)
    }
}

private struct EventLabel: View {
    let event: ActivityEvent
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(Readable(locale: .current).moment(event.start)).lineLimit(1)
                Text(event.topSources.isEmpty ? "No app detail" : event.topSources.prefix(2).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(Readable.bytes(event.writtenBytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct PeriodPicker: View {
    let since: Date?
    let choose: (Date, Date) -> Void
    @State private var from = Date().addingTimeInterval(-3600)
    @State private var to = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Last hour") { choose(Date().addingTimeInterval(-3600), Date()) }
                Button("Today") { choose(Calendar.current.startOfDay(for: Date()), Date()) }
                Button("Yesterday") {
                    let today = Calendar.current.startOfDay(for: Date())
                    choose(Calendar.current.date(byAdding: .day, value: -1, to: today) ?? today, today)
                }
            }
            .buttonStyle(SeaButton())
            Rectangle().fill(Style.line).frame(height: 1)
            let range = min(since ?? Date().addingTimeInterval(-86400), Date().addingTimeInterval(-60))...Date()
            Form {
                DatePicker("From", selection: $from, in: range)
                DatePicker("To", selection: $to, in: range)
            }
            HStack {
                if from >= to { Text("The end must be later").font(.caption).foregroundStyle(Style.warning) }
                Spacer()
                Button("Show") { choose(from, to) }.keyboardShortcut(.defaultAction).buttonStyle(SeaButton()).disabled(from >= to)
            }
        }
        .padding(16)
        .frame(width: 320)
        .seaColours()
        .background { Style.ground.ignoresSafeArea() }
    }
}

private struct DaysView: View {
    let store: Store
    let page: Page
    let navigator: Navigator

    private func open(_ day: Date) { navigator.place = .period(.day(day)) }

    var body: some View {
        SeaPage {
            VStack(alignment: .leading, spacing: 6) {
                Headline(text: page.overview.verdict, emphasis: page.overview.verdictEmphasis)
                Text(summary).font(.title3).foregroundStyle(Style.muted).fixedSize(horizontal: false, vertical: true)
            }
        } content: {
                MonitorNotice(store: store, monitor: page.overview.monitor)
                if !page.days.isEmpty {
                    DayChart(days: DayBytes.span(page.days.map { DayBytes(day: $0.day, bytes: $0.writtenBytes) }, until: page.overview.asOf),
                             usual: page.overview.usualDayBytes, height: 170, open: open)
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 0) {
                        GridRow {
                            Text("Day"); Text("Written").gridColumnAlignment(.trailing)
                            Text("Swapping").gridColumnAlignment(.trailing); Text("Time awake").gridColumnAlignment(.trailing); Text("")
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(Style.muted).padding(.bottom, 6)
                        ForEach(page.days.reversed()) { day in
                            Rectangle().fill(Style.line).frame(height: 1)
                            GridRow {
                                SeaLink(title: Readable(locale: .current).day(day.day)) { open(day.day) }
                                Text(Readable.bytes(day.writtenBytes)).monospacedDigit().fontWeight(.medium)
                                Text(day.swapBytes == 0 ? "None" : Readable.bytes(day.swapBytes)).monospacedDigit().foregroundStyle(Style.muted)
                                Text(Readable.duration(day.awakeSeconds)).monospacedDigit().foregroundStyle(Style.muted)
                                Text(day.complete ? "" : "Partly monitored").font(.caption).foregroundStyle(Style.muted)
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
                HealthDetails(health: page.overview.health)
        }
    }

    private var summary: String {
        guard let today = page.overview.todayBytes else { return "writewake compares readings taken five minutes apart." }
        return "\(Readable.bytes(today)) written today." + (page.overview.usualDayBytes.map { " A usual day is \(Readable.bytes($0))." } ?? "")
            + (page.overview.undatedNote.map { " " + $0 } ?? "")
    }
}

private struct HealthDetails: View {
    let health: SSDHealth
    var body: some View {
        LabeledSection(title: "SSD health") {
            HealthBadge(health: health)
            ForEach(health.reasons, id: \.self) { Text($0) }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                if let model = health.model { GridRow { Text("Drive").foregroundStyle(Style.muted); Text(model) } }
                if let used = health.percentageUsed { GridRow { Text("Rated life used").foregroundStyle(Style.muted); Text("\(used)%") } }
                if let bytes = health.lifetimeWrittenBytes { GridRow { Text("Written in its lifetime").foregroundStyle(Style.muted); Text(Readable.bytes(bytes)) } }
                if let daily = health.averageDailyBytes { GridRow { Text("Recent average").foregroundStyle(Style.muted); Text("\(Readable.bytes(daily)) a day") } }
            }
            .monospacedDigit()
            if let outlook = health.outlook { Text(outlook).foregroundStyle(Style.muted) }
        }
    }
}

struct AppView: View {
    let store: Store
    let navigator: Navigator
    let name: String
    @State private var result: Result<AppPage?, Error>?

    struct LoadKey: Equatable { let name: String; let refreshed: Date? }
    var loadKey: LoadKey { LoadKey(name: name, refreshed: store.refreshed) }

    var body: some View {
        Group {
            switch result {
            case nil: ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .success(let page?): content(page)
            case .success(nil): ContentUnavailableView("No recorded writes", systemImage: "app.dashed")
            case .failure(let error): FailedView(message: error.localizedDescription) { store.refresh(force: true) }
            }
        }
        .task(id: loadKey) { await load(into: $result) }
    }

    func load(into target: Binding<Result<AppPage?, Error>?>) async {
        do {
            let answer = try await store.app(name)
            if !Task.isCancelled { target.wrappedValue = .success(answer) }
        } catch {
            if !Task.isCancelled { target.wrappedValue = .failure(error) }
        }
    }

    private func content(_ page: AppPage) -> some View {
        SeaPage {
                HStack(spacing: 14) {
                    SourceIcon(bundle: page.usage.bundle, category: page.usage.category, kind: page.usage.kind, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Headline(text: page.usage.name)
                        Text("\(Readable.bytes(page.usage.writtenBytes)) recorded over \(page.usage.daysSeen) day\(page.usage.daysSeen == 1 ? "" : "s")"
                             + (page.usage.typicalDayBytes.map { ". Usually \(Readable.bytes($0)) a day." } ?? ".")).foregroundStyle(Style.muted)
                    }
                }
        } content: {
                if let note = page.usage.note { Text(note) }
                DayChart(days: DayBytes.span(page.days, until: Date()), usual: page.usage.typicalDayBytes, height: 160,
                         title: "Written each day") { navigator.place = .period(.day($0)) }
                if !page.events.isEmpty {
                    LabeledSection(title: "Busy periods it led") {
                        ForEach(page.events.prefix(8)) { event in
                            EventButton(event: event) { navigator.place = .period(.event(event.id)) }.padding(.horizontal, 8)
                        }
                    }
                }
        }
    }
}
