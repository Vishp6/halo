import SwiftUI

/// Settings tab inside the island: a switch for every feature. Turning one
/// off hides it and stops its watchers right away; saved in UserDefaults.
@MainActor
struct IslandSettingsPage: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var clipboard: ClipboardService
    var openFullSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                          alignment: .leading, spacing: 4) {
                    row("Now Playing", "music.note", $prefs.musicEnabled)
                    row("Up Next", "list.bullet", $prefs.upNextEnabled, enabled: prefs.musicEnabled)
                    row("Recent playlists", "square.stack.fill", $prefs.recentPlaylistsEnabled, enabled: prefs.musicEnabled)
                    row("Song search", "magnifyingglass", $prefs.songSearchEnabled, enabled: prefs.musicEnabled)
                    row("Clipboard", "doc.on.clipboard", $clipboard.isEnabled)
                    row("Screenshots in clipboard", "camera.viewfinder", $prefs.screenshotsInClipboard, enabled: clipboard.isEnabled)
                    row("Notifications", "bell.badge.fill", notificationsBinding)
                    row("Calls", "phone.fill", $prefs.notifyCalls)
                    row("Clean Keyboard", "keyboard", $prefs.cleanKeyboardEnabled)
                    row("Timer", "timer", $prefs.timerEnabled)
                    row("Battery", "battery.75percent", $prefs.batteryEnabled)
                    row("Charging alerts", "bolt.fill", $prefs.chargingAlerts)
                    row("Quick Apps", "square.grid.2x2.fill", $prefs.quickAppsEnabled)
                    row("Controls", "slider.horizontal.3", $prefs.controlsEnabled)
                    row("Volume/brightness HUD", "speaker.wave.2.fill", $prefs.hudsEnabled)
                    row("Recent events", "clock.arrow.circlepath", $prefs.recentEnabled)
                    row("Trackpad swipes", "hand.draw.fill", $prefs.gesturesEnabled)
                    row("Open on hover", "cursorarrow.motionlines", $prefs.hoverToExpand)
                    row("Launch at login", "power", $prefs.launchAtLogin)
                }
            }
            HStack(spacing: 8) {
                PillButton(title: "More…", symbol: "gearshape") { openFullSettings() }
                Spacer()
                PillButton(title: "Quit", symbol: "xmark.circle.fill") { NSApp.terminate(nil) }
            }
        }
    }

    /// "Notifications" covers messages and other apps; calls have their own switch.
    private var notificationsBinding: Binding<Bool> {
        Binding(get: { prefs.notifyMessages || prefs.notifyApps },
                set: { prefs.notifyMessages = $0; prefs.notifyApps = $0 })
    }

    private func row(_ title: String, _ symbol: String, _ value: Binding<Bool>, enabled: Bool = true) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.6))
                .frame(width: 14)
            Text(title)
                .font(.system(size: 10.5))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 2)
            Toggle("", isOn: value)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .tint(Color.green)
        }
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
        .frame(height: 18)
    }
}
