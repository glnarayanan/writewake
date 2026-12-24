import ServiceManagement
import SwiftUI
import WritewakeCore

struct SettingsView: View {
    let store: Store
    @AppStorage(Preference.menuValue) private var menuValue = MenuValue.today
    @AppStorage(Preference.notify) private var notify = false
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var problem: String?
    @State private var working: ServiceControl.Action?
    @State private var confirmStop = false
    private let control = ServiceControl.detect()

    var body: some View {
        Form {
            Section {
                Picker("Show in the menu bar", selection: $menuValue) {
                    ForEach(MenuValue.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Open at login", isOn: $login)
                    .onChange(of: login) { _, on in
                        guard on != (SMAppService.mainApp.status == .enabled) else { return }
                        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
                        catch {
                            problem = "macOS did not change the login item. Move writewake to Applications and try again."
                            login = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle(isOn: $notify) {
                    Text("Notify me")
                    Text("After a busy period, or if the SSD or monitoring needs attention")
                }
                .onChange(of: notify) { _, on in
                    guard on else { return }
                    Task {
                        if await !Notifier.enable() {
                            notify = false
                            problem = "Notifications are off for writewake in System Settings."
                        }
                    }
                }
            }
            Section("Monitoring") {
                let monitor = store.page?.overview.monitor
                LabeledContent(monitor?.headline ?? "Monitoring has not started yet") {
                    if control.brew != nil {
                        if monitor?.state == .running || monitor?.state == .starting || monitor?.state == .delayed {
                            Button("Restart") { run(.restart) }
                            Button("Stop…") { confirmStop = true }
                        } else { Button("Start") { run(.start) } }
                    }
                }
                .disabled(working != nil)
                if control.brew == nil {
                    Text("Homebrew did not install writewake on this Mac, so the watcher is yours to run.").foregroundStyle(Style.muted)
                    CommandRow(command: "writewake watch")
                } else {
                    Text("The watcher is a separate Homebrew service. It keeps recording when this app is closed.").foregroundStyle(Style.muted)
                }
                LabeledContent("History") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.directory]) }
                }
            }
            if let problem { Text(problem).foregroundStyle(Style.warning) }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { Style.ground.ignoresSafeArea() }
        .tint(Style.accent)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Stop monitoring?", isPresented: $confirmStop) {
            Button("Stop monitoring", role: .destructive) { run(.stop) }
        } message: { Text("New SSD activity will not be recorded until you start it again. Your history stays.") }
    }

    private func run(_ action: ServiceControl.Action) {
        working = action
        problem = nil
        Task {
            problem = await control.run(action)
            // Give launchd a moment before asking who holds the lock.
            try? await Task.sleep(for: .seconds(2))
            store.refresh(force: true)
            working = nil
        }
    }
}
