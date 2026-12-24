import Foundation

public enum SourceCategory: String, Codable, Sendable {
    case memory, indexing, backup, sync, updates, browser, photos, logging, fileSystem = "file-system", security, other
}

/// Plain names and explanations for writers people meet but rarely recognise.
public struct SourceLabel: Equatable, Sendable {
    public let title: String
    public let kind: SourceKind
    public let category: SourceCategory
    public let note: String?

    private static let services: [([String], String, SourceCategory, String)] = [
        (["mds", "mds_stores", "mdworker", "mdworker_shared", "mdbulkimport", "corespotlightd", "managedcorespotlightd",
          "spotlightknowledged", "knowledgeconstructiond"], "Spotlight", .indexing, "Updates the search index after files or apps change."),
        (["backupd", "backupd-helper"], "Time Machine", .backup, "Prepares and records backups."),
        (["bird", "cloudd", "fileproviderd", "itunescloudd", "syncdefaultsd", "cloudpaird", "replicatord", "biomesyncd"],
         "iCloud and file sync", .sync, "Copies files and settings between this Mac and cloud services."),
        (["nsurlsessiond"], "Background downloads", .sync, "Downloads and uploads for apps while they are in the background."),
        (["softwareupdated", "installd", "system_installd", "mobileassetd", "SetStoreUpdateService", "softwareupdate_download_service",
          "storedownloadd", "appstoreagent", "appstored", "MobileSoftwareUpdate", "UpdateBrainService", "suhelperd"],
         "macOS and App Store updates", .updates, "Downloads or installs software."),
        (["photolibraryd", "photoanalysisd", "mediaanalysisd", "cloudphotod"], "Photos", .photos, "Imports, syncs or analyses your photo library."),
        (["logd", "diagnosticd", "analyticsd", "ReportCrash", "spindump", "aslmanager", "syslogd", "osanalyticshelper", "tailspind"],
         "System logs", .logging, "Records system activity and crash reports."),
        (["macOS kernel"], "macOS file system", .fileSystem, "File system bookkeeping that macOS does not charge to one app."),
        (["XprotectService", "XProtect", "XProtectRemediator", "syspolicyd", "trustd"], "macOS security checks", .security,
         "Checks apps and files for known threats."),
        (["lsd"], "App registry", .other, "Keeps track of installed apps and the files they open."),
        (["cfprefsd"], "App settings", .other, "Saves preferences for macOS and apps."),
        (["secd", "securityd"], "Keychain", .other, "Stores and syncs passwords and keys."),
        (["identityservicesd", "IMDPersistenceAgent", "imagent"], "Messages", .other, "Stores and syncs messages."),
        (["amsengagementd", "amsondevicestoraged", "amsaccountsd"], "Apple media services", .other, "Supports the App Store, Music and TV apps."),
        (["duetexpertd", "IntelligencePlatformComputeServ", "IntelligencePlatformComputeService", "intelligenceflowd", "triald",
          "proactived", "suggestd"], "Siri and suggestions", .other, "Learns app use for suggestions and Apple Intelligence."),
        (["chronod"], "Widgets", .other, "Refreshes widgets."),
        (["searchpartyuseragent", "searchpartyd"], "Find My", .other, "Locates devices and items."),
        (["WindowServer"], "Window display", .other, "Draws everything on screen."),
        (["routined", "locationd"], "Location services", .other, "Works out location for apps.")
    ]
    private static let known: [String: SourceLabel] = services.reduce(into: [:]) { result, row in
        for name in row.0 {
            result[name] = SourceLabel(title: row.1, kind: name == "macOS kernel" ? .kernel : .system, category: row.2, note: row.3)
        }
    }
    private static let browsers: Set<String> = ["Safari", "Google Chrome", "Chromium", "Dia", "Arc", "Firefox", "Microsoft Edge",
                                                "Brave Browser", "Opera", "Vivaldi", "Zen", "Orion", "DuckDuckGo", "ChatGPT Atlas", "Comet"]
    private static let sync: Set<String> = ["Dropbox", "Google Drive", "OneDrive", "Box", "Nextcloud", "Syncthing", "Resilio Sync", "MEGAsync"]
    private static let updaters: Set<String> = ["Autoupdate", "Updater", "ShipIt", "Installer", "Microsoft AutoUpdate", "GoogleUpdater",
                                                "Software Update"]
    private static let shells: Set<String> = ["Terminal", "iTerm", "iTerm2", "Ghostty", "Warp", "kitty", "Alacritty", "WezTerm", "Claude",
                                              "Code", "Visual Studio Code", "Cursor", "Zed", "Xcode", "Codex"]

    public static func of(_ name: String, kind: SourceKind) -> SourceLabel {
        if let service = known[name] { return service }
        func app(_ category: SourceCategory, _ note: String?) -> SourceLabel {
            SourceLabel(title: name, kind: kind, category: category, note: note)
        }
        if browsers.contains(name) { return app(.browser, "Browsers write caches, history and open-tab state as you browse.") }
        if sync.contains(name) { return app(.sync, "Copies files between this Mac and cloud storage.") }
        if updaters.contains(name) { return app(.updates, "Downloads or installs software.") }
        if shells.contains(name) { return app(.other, "Includes commands and helpers it started.") }
        return app(.other, nil)
    }
}
