import AppKit
import UniformTypeIdentifiers

struct QuickApp: Identifiable, Equatable {
    /// The app's file path (stable and unique).
    let id: String
    let name: String
    let url: URL
    let isDefault: Bool
}

/// The Quick Apps launcher. Starts with common apps that are actually
/// installed; "+" adds any app (saved in UserDefaults); right-click removes.
@MainActor
final class QuickAppsService: ObservableObject {
    @Published private(set) var apps: [QuickApp] = []

    static let defaultBundleIDs = [
        "com.apple.finder",
        "com.apple.Safari",
        "com.google.Chrome",
        "com.apple.Music",
        "com.spotify.client",
        "com.apple.MobileSMS",
        "com.apple.Notes",
        "com.apple.iCal",
        "com.apple.systempreferences",
        "com.apple.Terminal"
    ]

    private static let customKey = "quickAppsCustomPaths"
    private static let hiddenKey = "quickAppsHiddenDefaults"
    private static let maxApps = 14
    private var icons: [String: NSImage] = [:]

    init() {
        reload()
    }

    func reload() {
        let defaults = UserDefaults.standard
        let hidden = Set(defaults.stringArray(forKey: QuickAppsService.hiddenKey) ?? [])
        let custom = defaults.stringArray(forKey: QuickAppsService.customKey) ?? []
        var result: [QuickApp] = []
        var seen = Set<String>()

        for bundleID in QuickAppsService.defaultBundleIDs {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { continue }
            let path = url.path
            guard !hidden.contains(path), !seen.contains(path) else { continue }
            seen.insert(path)
            result.append(QuickApp(id: path, name: QuickAppsService.displayName(for: url), url: url, isDefault: true))
        }
        for path in custom where !seen.contains(path) && FileManager.default.fileExists(atPath: path) {
            seen.insert(path)
            let url = URL(fileURLWithPath: path)
            result.append(QuickApp(id: path, name: QuickAppsService.displayName(for: url), url: url, isDefault: false))
        }
        if result != apps { apps = result }
    }

    func icon(for app: QuickApp) -> NSImage {
        if let cached = icons[app.id] { return cached }
        let image = NSWorkspace.shared.icon(forFile: app.id)
        image.size = NSSize(width: 64, height: 64)
        icons[app.id] = image
        return image
    }

    func launch(_ app: QuickApp) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: app.url, configuration: configuration, completionHandler: nil)
    }

    /// Shows an Open panel to pick one or more apps.
    func addViaPanel() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let panel = NSOpenPanel()
        panel.title = "Add to Quick Apps"
        panel.prompt = "Add"
        panel.allowedContentTypes = [UTType.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }

        let defaults = UserDefaults.standard
        var custom = defaults.stringArray(forKey: QuickAppsService.customKey) ?? []
        var hidden = defaults.stringArray(forKey: QuickAppsService.hiddenKey) ?? []
        for url in panel.urls {
            let path = url.path
            hidden.removeAll { $0 == path }
            if !custom.contains(path) && !apps.contains(where: { $0.id == path }) {
                custom.append(path)
            }
        }
        defaults.set(Array(custom.suffix(QuickAppsService.maxApps)), forKey: QuickAppsService.customKey)
        defaults.set(hidden, forKey: QuickAppsService.hiddenKey)
        reload()
    }

    func remove(_ app: QuickApp) {
        let defaults = UserDefaults.standard
        if app.isDefault {
            var hidden = defaults.stringArray(forKey: QuickAppsService.hiddenKey) ?? []
            if !hidden.contains(app.id) { hidden.append(app.id) }
            defaults.set(hidden, forKey: QuickAppsService.hiddenKey)
        } else {
            var custom = defaults.stringArray(forKey: QuickAppsService.customKey) ?? []
            custom.removeAll { $0 == app.id }
            defaults.set(custom, forKey: QuickAppsService.customKey)
        }
        icons[app.id] = nil
        reload()
    }

    func restoreDefaults() {
        UserDefaults.standard.removeObject(forKey: QuickAppsService.hiddenKey)
        reload()
    }

    private static func displayName(for url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
