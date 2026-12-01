import AppKit
import SwiftUI

/// User settings, saved in UserDefaults. Changes apply immediately.
@MainActor
final class Preferences: ObservableObject {
    @Published var hudsEnabled: Bool {
        didSet { Preferences.save(hudsEnabled, "hudsEnabled") }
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
        notifyMessages = Preferences.load("notifyMessages", default: true)
        notifyCalls = Preferences.load("notifyCalls", default: true)
        notifyApps = Preferences.load("notifyApps", default: true)
        notificationPreviews = Preferences.load("notificationPreviews", default: true)
        hideSystemBanners = Preferences.load("hideSystemBanners", default: false)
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
                Text("Shows the level around the notch when you change it. The standard macOS indicator still appears too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Notifications from other apps") {
                Toggle("Messages (iMessage and SMS)", isOn: $prefs.notifyMessages)
                Toggle("Calls (FaceTime and iPhone)", isOn: $prefs.notifyCalls)
                Toggle("Other apps (Mail, Discord, Instagram...)", isOn: $prefs.notifyApps)
                Toggle("Show message previews", isOn: $prefs.notificationPreviews)
                Toggle("Hide the macOS banner after the island shows it", isOn: $prefs.hideSystemBanners)
                HStack {
                    Label(notifications.accessibilityGranted ? "Accessibility: allowed" : "Accessibility: not allowed",
                          systemImage: notifications.accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.circle")
                    Spacer()
                    if !notifications.accessibilityGranted {
                        Button("Allow…") { notifications.requestAccessibility() }
                    }
                }
                HStack {
                    Label(notifications.fullDiskAccess ? "Full Disk Access (backup): allowed" : "Full Disk Access (backup): not allowed",
                          systemImage: notifications.fullDiskAccess ? "checkmark.circle.fill" : "circle")
                    Spacer()
                    if !notifications.fullDiskAccess {
                        Button("Open Settings") { notifications.openFullDiskAccess() }
                    }
                }
                Text("The island reads the macOS notification banners with Accessibility permission (turn on Vishy Island Pro in Privacy & Security > Accessibility). Full Disk Access is only a backup and can't answer calls. Reading now: \(notifications.source.rawValue). Nothing is stored or sent anywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Tabs") {
                Toggle("Quick Apps", isOn: $prefs.quickAppsEnabled)
                Toggle("Clipboard history", isOn: $clipboard.isEnabled)
                Text("Keeps the last 10 copied texts in memory only. Password-manager copies are skipped.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("General") {
                Toggle("Launch at login", isOn: $prefs.launchAtLogin)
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
