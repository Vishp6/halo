import AppKit
import SwiftUI

/// User settings, saved in UserDefaults. Changes apply immediately.
@MainActor
final class Preferences: ObservableObject {
    @Published var hudsEnabled: Bool {
        didSet { Preferences.save(hudsEnabled, "hudsEnabled") }
    }
    @Published var replaceSystemHUD: Bool {
        didSet { Preferences.save(replaceSystemHUD, "replaceSystemHUD") }
    }
    @Published var gesturesEnabled: Bool {
        didSet { Preferences.save(gesturesEnabled, "gesturesEnabled") }
    }
    @Published var hoverToExpand: Bool {
        didSet { Preferences.save(hoverToExpand, "hoverToExpand") }
    }
    @Published var quickAppsEnabled: Bool {
        didSet { Preferences.save(quickAppsEnabled, "quickAppsEnabled") }
    }
    // Feature switches (island Settings tab)
    @Published var musicEnabled: Bool {
        didSet { Preferences.save(musicEnabled, "musicEnabled") }
    }
    @Published var upNextEnabled: Bool {
        didSet { Preferences.save(upNextEnabled, "upNextEnabled") }
    }
    @Published var recentPlaylistsEnabled: Bool {
        didSet { Preferences.save(recentPlaylistsEnabled, "recentPlaylistsEnabled") }
    }
    @Published var songSearchEnabled: Bool {
        didSet { Preferences.save(songSearchEnabled, "songSearchEnabled") }
    }
    @Published var screenshotsInClipboard: Bool {
        didSet { Preferences.save(screenshotsInClipboard, "screenshotsInClipboard") }
    }
    @Published var cleanKeyboardEnabled: Bool {
        didSet { Preferences.save(cleanKeyboardEnabled, "cleanKeyboardEnabled") }
    }
    @Published var batteryEnabled: Bool {
        didSet { Preferences.save(batteryEnabled, "batteryEnabled") }
    }
    @Published var chargingAlerts: Bool {
        didSet { Preferences.save(chargingAlerts, "chargingAlerts") }
    }
    @Published var timerEnabled: Bool {
        didSet { Preferences.save(timerEnabled, "timerEnabled") }
    }
    @Published var controlsEnabled: Bool {
        didSet { Preferences.save(controlsEnabled, "controlsEnabled") }
    }
    @Published var recentEnabled: Bool {
        didSet { Preferences.save(recentEnabled, "recentEnabled") }
    }
    // Tabs & menus: what's shown, separate from whether a feature runs.
    /// Island tabs hidden from the tab column (raw values of IslandTab).
    @Published var hiddenTabNames: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenTabNames).sorted(), forKey: "hiddenTabNames") }
    }
    /// Menu-bar items hidden: "open", "toggle", "timer", "clean".
    @Published var hiddenMenuItems: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenMenuItems).sorted(), forKey: "hiddenMenuItems") }
    }
    /// Battery % in the expanded island's header row.
    @Published var headerBattery: Bool {
        didSet { Preferences.save(headerBattery, "headerBattery") }
    }

    // Notifications from other apps
    @Published var notifyMessages: Bool {
        didSet { Preferences.save(notifyMessages, "notifyMessages") }
    }
    @Published var notifyCalls: Bool {
        didSet { Preferences.save(notifyCalls, "notifyCalls") }
    }
    @Published var notifyApps: Bool {
        didSet { Preferences.save(notifyApps, "notifyApps") }
    }
    @Published var notificationPreviews: Bool {
        didSet { Preferences.save(notificationPreviews, "notificationPreviews") }
    }
    @Published var hideSystemBanners: Bool {
        didSet { Preferences.save(hideSystemBanners, "hideSystemBanners") }
    }
    /// Coloured glowing border on notification pop-outs, and how strong (0.3–1).
    @Published var notificationGlow: Bool {
        didSet { Preferences.save(notificationGlow, "notificationGlow") }
    }
    @Published var notificationGlowIntensity: Double {
        didSet { UserDefaults.standard.set(notificationGlowIntensity, forKey: "notificationGlowIntensity") }
    }
    @Published var privacyIndicators: Bool { didSet { Preferences.save(privacyIndicators, "privacyIndicators") } }
    @Published var standaloneCircles: Bool { didSet { Preferences.save(standaloneCircles, "standaloneCircles") } }
    @Published var progressIndicators: Bool { didSet { Preferences.save(progressIndicators, "progressIndicators") } }
    @Published var calendarCountdown: Bool { didSet { Preferences.save(calendarCountdown, "calendarCountdown") } }
    @Published var liveNotices: Bool { didSet { Preferences.save(liveNotices, "liveNotices") } }
    @Published var bluetoothPops: Bool { didSet { Preferences.save(bluetoothPops, "bluetoothPops") } }
    @Published var focusEnabled: Bool { didSet { Preferences.save(focusEnabled, "focusEnabled") } }
    @Published var contextEnabled: Bool { didSet { Preferences.save(contextEnabled, "contextEnabled") } }
    @Published var hiddenContextKinds: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenContextKinds), forKey: "hiddenContextKinds") }
    }

    func contextKindShown(_ kind: String) -> Binding<Bool> {
        Binding(get: { !self.hiddenContextKinds.contains(kind) },
                set: { shown in
                    if shown { self.hiddenContextKinds.remove(kind) } else { self.hiddenContextKinds.insert(kind) }
                })
    }
    @Published var launchAtLogin: Bool {
        didSet {
            guard !syncing else { return }
            LaunchAtLogin.setEnabled(launchAtLogin)
            refreshLaunchAtLogin()
        }
    }

    private var syncing = false

    init() {
        hudsEnabled = Preferences.load("hudsEnabled", default: true)
        replaceSystemHUD = Preferences.load("replaceSystemHUD", default: true)
        gesturesEnabled = Preferences.load("gesturesEnabled", default: true)
        hoverToExpand = Preferences.load("hoverToExpand", default: false)
        quickAppsEnabled = Preferences.load("quickAppsEnabled", default: true)
        musicEnabled = Preferences.load("musicEnabled", default: true)
        upNextEnabled = Preferences.load("upNextEnabled", default: true)
        recentPlaylistsEnabled = Preferences.load("recentPlaylistsEnabled", default: true)
        songSearchEnabled = Preferences.load("songSearchEnabled", default: true)
        screenshotsInClipboard = Preferences.load("screenshotsInClipboard", default: true)
        cleanKeyboardEnabled = Preferences.load("cleanKeyboardEnabled", default: true)
        batteryEnabled = Preferences.load("batteryEnabled", default: true)
        chargingAlerts = Preferences.load("chargingAlerts", default: true)
        timerEnabled = Preferences.load("timerEnabled", default: true)
        controlsEnabled = Preferences.load("controlsEnabled", default: true)
        recentEnabled = Preferences.load("recentEnabled", default: true)
        hiddenTabNames = Set(UserDefaults.standard.stringArray(forKey: "hiddenTabNames") ?? [])
        hiddenMenuItems = Set(UserDefaults.standard.stringArray(forKey: "hiddenMenuItems") ?? [])
        headerBattery = Preferences.load("headerBattery", default: true)
        notifyMessages = Preferences.load("notifyMessages", default: true)
        notifyCalls = Preferences.load("notifyCalls", default: true)
        notifyApps = Preferences.load("notifyApps", default: true)
        notificationPreviews = Preferences.load("notificationPreviews", default: true)
        hideSystemBanners = Preferences.load("hideSystemBanners", default: true)
        notificationGlow = Preferences.load("notificationGlow", default: true)
        let intensity = UserDefaults.standard.object(forKey: "notificationGlowIntensity") as? Double ?? 0.75
        notificationGlowIntensity = min(1, max(0.3, intensity))
        privacyIndicators = Preferences.load("privacyIndicators", default: true)
        standaloneCircles = Preferences.load("standaloneCircles", default: true)
        progressIndicators = Preferences.load("progressIndicators", default: true)
        calendarCountdown = Preferences.load("calendarCountdown", default: true)
        liveNotices = Preferences.load("liveNotices", default: true)
        bluetoothPops = Preferences.load("bluetoothPops", default: true)
        focusEnabled = Preferences.load("focusEnabled", default: true)
        contextEnabled = Preferences.load("contextEnabled", default: true)
        hiddenContextKinds = Set(UserDefaults.standard.stringArray(forKey: "hiddenContextKinds") ?? [])
        launchAtLogin = LaunchAtLogin.isEnabled
    }

    /// Re-reads the real login-item state (it can change in System Settings).
    func refreshLaunchAtLogin() {
        let actual = LaunchAtLogin.isEnabled
        guard actual != launchAtLogin else { return }
        syncing = true
        launchAtLogin = actual
        syncing = false
    }

    static let menuItems: [(id: String, title: String)] = [
        ("toggle", "Hide / Show Island"), ("open", "Open Island"),
        ("timer", "Start Timer"), ("clean", "Clean Keyboard"),
    ]

    func tabShown(_ tab: IslandTab) -> Binding<Bool> {
        Binding(get: { !self.hiddenTabNames.contains(tab.rawValue) },
                set: { shown in
                    guard tab != .settings else { return }
                    if shown { self.hiddenTabNames.remove(tab.rawValue) } else { self.hiddenTabNames.insert(tab.rawValue) }
                })
    }

    func menuItemShown(_ id: String) -> Binding<Bool> {
        Binding(get: { !self.hiddenMenuItems.contains(id) },
                set: { shown in
                    if shown { self.hiddenMenuItems.remove(id) } else { self.hiddenMenuItems.insert(id) }
                })
    }

    private static func load(_ key: String, default value: Bool) -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }

    private static func save(_ value: Bool, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

@MainActor
struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var notifications: NotificationMonitor

    var body: some View {
        Form {
            Section("Island") {
                Toggle("Open the island when the pointer rests on it", isOn: $prefs.hoverToExpand)
                Toggle("Trackpad swipes on the island", isOn: $prefs.gesturesEnabled)
                Text("Two-finger swipe left or right for the previous or next song. Swipe down to open, up to close.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Volume and brightness HUDs", isOn: $prefs.hudsEnabled)
                Text("Shows the level around the notch when you change it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Replace system HUD", isOn: $prefs.replaceSystemHUD)
                Text("Hides macOS's own volume, brightness and keyboard-light indicator so only the island's shows. Needs Accessibility. Keys pass through if the tap can't start.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Notifications from other apps") {
                Toggle("Messages (iMessage and SMS)", isOn: $prefs.notifyMessages)
                Toggle("Calls (FaceTime and iPhone)", isOn: $prefs.notifyCalls)
                Toggle("Other apps (Mail, Discord, Instagram...)", isOn: $prefs.notifyApps)
                Toggle("Show message previews", isOn: $prefs.notificationPreviews)
                Toggle("Close any macOS banner that still appears", isOn: $prefs.hideSystemBanners)
                Toggle("Glowing coloured border on notifications", isOn: $prefs.notificationGlow)
                HStack {
                    Label(notifications.fullDiskAccess ? "Full Disk Access: allowed" : "Full Disk Access: not allowed",
                          systemImage: notifications.fullDiskAccess ? "checkmark.circle.fill" : "exclamationmark.circle")
                    Spacer()
                    if !notifications.fullDiskAccess {
                        Button("Open Settings") { notifications.openFullDiskAccess() }
                    }
                }
                HStack {
                    Label(notifications.accessibilityGranted ? "Accessibility: allowed" : "Accessibility: not allowed",
                          systemImage: notifications.accessibilityGranted ? "checkmark.circle.fill" : "circle")
                    Spacer()
                    if !notifications.accessibilityGranted {
                        Button("Allow…") { notifications.requestAccessibility() }
                    }
                }
                Text("Reading now: \(notifications.source.rawValue).")
                    .font(.caption.weight(.semibold))
                Text("""
                To get notifications only in the island: allow Full Disk Access (the island then reads \
                notifications straight from macOS's notification database, even when no banner is shown), \
                then in System Settings > Notifications uncheck Desktop for each app (older macOS: alert style None) — keep \
                "Allow notifications" and "Show in Notification Center" on. Accessibility adds Accept/Decline \
                for calls, the banner Reply button, and closes banners that still show (instantly — but macOS \
                draws a banner before any app can close it, so it may flash for a split second; unchecking \
                Desktop for Messages stops that, and texts still reach the island because it reads them \
                straight from Messages). Swipe down on a \
                notification in the island for the full text and a reply field (Messages asks once to let \
                Vishy Island Pro control it). Nothing is stored or sent anywhere.
                """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Open Notifications settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Section("Tabs & menus") {
                Text("Hide tabs you don't use; the feature keeps working (turn features off in the island's Settings tab). Settings can't be hidden, and Settings… and Quit always stay in the menu-bar menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(IslandTab.allCases.filter { $0 != .settings && $0 != .context && $0 != .activity }) { tab in
                    Toggle("\(tab.title) tab", isOn: prefs.tabShown(tab))
                }
                Toggle("Battery in the island header", isOn: $prefs.headerBattery)
                ForEach(Preferences.menuItems, id: \.id) { item in
                    Toggle("Menu bar: \(item.title)", isOn: prefs.menuItemShown(item.id))
                }
            }
            Section("Tabs") {
                Toggle("Quick Apps", isOn: $prefs.quickAppsEnabled)
                Toggle("Clipboard history", isOn: $clipboard.isEnabled)
                Text("Keeps the last 10 copied texts in memory only. Password-manager copies are skipped.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Live island") {
                Toggle("Standalone circles beside the notch", isOn: $prefs.standaloneCircles)
                Text("Only appears when two activities run at once. A single activity stays in the island.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Focus sessions", isOn: $prefs.focusEnabled)
                Toggle("Privacy indicators (mic, camera, screen)", isOn: $prefs.privacyIndicators)
                Toggle("Downloads, AirDrop and build progress", isOn: $prefs.progressIndicators)
                Toggle("Calendar countdown", isOn: $prefs.calendarCountdown)
                if !CalendarService.status() {
                    Button("Grant Calendar access…") {
                        CalendarService.shared?.requestAccess { _ in }
                    }
                }
                Toggle("Travel, sports and flight notices", isOn: $prefs.liveNotices)
                Toggle("Brief pop-out when a Bluetooth device connects", isOn: $prefs.bluetoothPops)
                Toggle("Context mode (adapt to the app in front)", isOn: $prefs.contextEnabled)
                if prefs.contextEnabled {
                    ForEach(ContextService.Kind.allCases) { kind in
                        Toggle(kind.title, isOn: prefs.contextKindShown(kind.rawValue))
                    }
                }
            }
            Section("General") {
                Toggle("Launch at login", isOn: $prefs.launchAtLogin)
                Button("Permissions Setup…") {
                    NotificationCenter.default.post(name: .showPermissionsSetup, object: nil)
                }
            }
            Section("Updates") {
                UpdatesRow(updater: Updater.shared)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class SettingsWindowController {
    private let prefs: Preferences
    private let clipboard: ClipboardService
    private let notifications: NotificationMonitor
    private var window: NSWindow?

    init(prefs: Preferences, clipboard: ClipboardService, notifications: NotificationMonitor) {
        self.prefs = prefs
        self.clipboard = clipboard
        self.notifications = notifications
    }

    func show() {
        prefs.refreshLaunchAtLogin()
        notifications.reconfigure()
        if window == nil {
            let controller = NSHostingController(rootView: SettingsView(prefs: prefs, clipboard: clipboard,
                                                                       notifications: notifications))
            let window = NSWindow(contentViewController: controller)
            window.title = "Vishy Island Pro Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

/// "Check for updates daily" plus status and Check / Install buttons.
@MainActor
struct UpdatesRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Toggle("Check for updates daily", isOn: $updater.autoCheck)
        HStack {
            Text(updater.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if updater.available != nil {
                Button("Install and Restart") { updater.install() }
            } else {
                Button("Check Now") { updater.check(userInitiated: true) }
            }
        }
    }
}
