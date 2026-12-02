import SwiftUI
import ApplicationServices

/// Which Settings section is open (kept while the app runs).
@MainActor
final class SettingsNav: ObservableObject {
    static let shared = SettingsNav()
    @Published var section: IslandSettingsSection = .island
}

enum IslandSettingsSection: String, CaseIterable, Identifiable {
    case island, tabs, music, features, notifications, cleanKeyboard, system
    var id: String { rawValue }

    var title: String {
        switch self {
        case .island: return "Island"
        case .tabs: return "Tabs & menus"
        case .music: return "Music"
        case .features: return "Features"
        case .notifications: return "Notifications"
        case .cleanKeyboard: return "Clean Keyboard"
        case .system: return "Permissions"
        }
    }

    var symbol: String {
        switch self {
        case .island: return "capsule.fill"
        case .tabs: return "square.split.2x1.fill"
        case .music: return "music.note"
        case .features: return "square.grid.2x2.fill"
        case .notifications: return "bell.badge.fill"
        case .cleanKeyboard: return "keyboard.fill"
        case .system: return "lock.shield.fill"
        }
    }

    var tint: Color {
        switch self {
        case .island: return .blue
        case .tabs: return .indigo
        case .music: return .pink
        case .features: return .teal
        case .notifications: return .red
        case .cleanKeyboard: return .orange
        case .system: return .green
        }
    }
}

/// Settings tab inside the island: a section list on the left, and on the
/// right one row per switch (icon, title, one-line subtitle, toggle).
/// Turning a feature off hides it and stops its watchers right away; saved
/// in UserDefaults.
@MainActor
struct IslandSettingsPage: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var clipboard: ClipboardService
    @ObservedObject var updater = Updater.shared
    @ObservedObject var nav = SettingsNav.shared
    var openFullSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            sidebar
            VStack(alignment: .leading, spacing: 6) {
                if let info = updater.available { updateBanner(info) }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) { rows(for: nav.section) }
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.06)))
                        .padding(.bottom, 4)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 1) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(IslandSettingsSection.allCases) { section in
                        sidebarItem(section)
                    }
                }
            }
            HStack(spacing: 4) {
                iconButton("gearshape", help: "More settings") { openFullSettings() }
                iconButton("power", help: "Quit Vishy Island Pro") { NSApp.terminate(nil) }
            }
            .padding(.top, 2)
        }
        .frame(width: 122)
    }

    private func sidebarItem(_ section: IslandSettingsSection) -> some View {
        let selected = nav.section == section
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { nav.section = section }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: section.symbol)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(section.tint.opacity(selected ? 1 : 0.55)))
                Text(section.title)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Color.white.opacity(selected ? 1 : 0.7))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if section == .system && (updater.available != nil || permissionsMissing) {
                    Circle().fill(updater.available != nil ? Color.green : Color.orange).frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(width: 26, height: 20)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(PressableStyle())
        .help(help)
    }

    // MARK: Sections

    @ViewBuilder
    private func rows(for section: IslandSettingsSection) -> some View {
        switch section {
        case .island:
            toggleRow("Open on hover", "Rest the pointer on the island to open it",
                      "cursorarrow.motionlines", .blue, $prefs.hoverToExpand)
            divider
            toggleRow("Trackpad swipes", "Swipe down to open, up to close, sideways to skip",
                      "hand.draw.fill", .blue, $prefs.gesturesEnabled)
            divider
            toggleRow("Volume & brightness HUD", "Show levels around the notch when you change them",
                      "speaker.wave.2.fill", .blue, $prefs.hudsEnabled)
            divider
            toggleRow("Replace system HUD", "Hide macOS's own volume, brightness and keyboard-light indicator",
                      "rectangle.slash", .blue, $prefs.replaceSystemHUD, enabled: prefs.hudsEnabled)
            divider
            toggleRow("Battery in header", "Battery % at the top of the open island",
                      "battery.100percent", .green, $prefs.headerBattery)
            divider
            toggleRow("Launch at login", "Start Vishy Island Pro when you log in",
                      "power", .gray, $prefs.launchAtLogin)
            divider
            toggleRow("Standalone circles", "Only when the island is already showing something else — a second activity sits in a small menu-bar-sized circle. A single activity stays in the pill.",
                      "circle.grid.2x2.fill", .blue, $prefs.standaloneCircles)
            divider
            toggleRow("Context mode", "The island adapts to the app in front (Music, slides, calls…)",
                      "rectangle.3.group.fill", .blue, $prefs.contextEnabled)
            if prefs.contextEnabled {
                ForEach(ContextService.Kind.allCases) { kind in
                    divider
                    toggleRow(kind.title, "When \(kind.title) is in front",
                              kind.symbol, .indigo, prefs.contextKindShown(kind.rawValue),
                              enabled: true)
                }
            }
        case .tabs:
            let tabs = IslandTab.allCases.filter { $0 != .settings && $0 != .context && $0 != .activity }
            ForEach(tabs) { tab in
                toggleRow("\(tab.title) tab", tabSubtitle(tab), tab.symbol, .indigo, prefs.tabShown(tab))
                divider
            }
            staticRow("Settings tab", "Always shown, so you can get back here",
                      "gearshape.fill", .gray, trailing: AnyView(lockBadge))
            ForEach(Preferences.menuItems, id: \.id) { item in
                divider
                toggleRow(item.title, "Menu bar menu item", "menubar.rectangle", .gray,
                          prefs.menuItemShown(item.id))
            }
        case .music:
            toggleRow("Now Playing", "Song, artwork and controls from Music and Spotify",
                      "music.note", .pink, $prefs.musicEnabled)
            divider
            toggleRow("Up Next", "The next few songs in the current playlist",
                      "list.bullet", .pink, $prefs.upNextEnabled, enabled: prefs.musicEnabled)
            divider
            toggleRow("Recent playlists", "Shortcut tiles for playlists you played lately",
                      "square.stack.fill", .pink, $prefs.recentPlaylistsEnabled, enabled: prefs.musicEnabled)
            divider
            toggleRow("Song search", "Search your library and Apple Music",
                      "magnifyingglass", .pink, $prefs.songSearchEnabled, enabled: prefs.musicEnabled)
        case .features:
            toggleRow("Clipboard", "Your last 10 copied items",
                      "doc.on.clipboard", .teal, $clipboard.isEnabled)
            divider
            toggleRow("Screenshots", "Keep recent screenshots in the clipboard list",
                      "camera.viewfinder", .teal, $prefs.screenshotsInClipboard, enabled: clipboard.isEnabled)
            divider
            toggleRow("Timer", "A countdown that lives in the island",
                      "timer", .teal, $prefs.timerEnabled)
            divider
            toggleRow("Focus sessions", "A 25-minute Pomodoro that mutes pop-outs (calls still come through)",
                      "moon.fill", IslandAccent.focus, $prefs.focusEnabled)
            divider
            toggleRow("Privacy indicators", "Dots when the mic, camera or screen recording is in use",
                      "record.circle", .orange, $prefs.privacyIndicators)
            divider
            toggleRow("Downloads & builds", "Progress circles for downloads, AirDrop and Xcode builds",
                      "arrow.down.circle.fill", .teal, $prefs.progressIndicators)
            divider
            toggleRow("Calendar countdown", "Time to your next event, in a circle beside the notch",
                      "calendar", .red, $prefs.calendarCountdown)
            divider
            toggleRow("Travel, sports & flights", "Lingering circles from ride, score and flight alerts",
                      "airplane", .teal, $prefs.liveNotices)
            divider
            toggleRow("Bluetooth pop-outs", "A brief pop when a device connects; nothing stays on screen",
                      "antenna.radiowaves.left.and.right", .blue, $prefs.bluetoothPops)
            divider
            toggleRow("Battery", "Battery tab and level", "battery.75percent", .green, $prefs.batteryEnabled)
            divider
            toggleRow("Charging alerts", "Pop out when you plug in or unplug",
                      "bolt.fill", .green, $prefs.chargingAlerts, enabled: prefs.batteryEnabled)
            divider
            toggleRow("Quick Apps", "Your favourite apps one click away",
                      "square.grid.2x2.fill", .teal, $prefs.quickAppsEnabled)
            divider
            toggleRow("Controls", "Volume, brightness and keyboard light sliders",
                      "slider.horizontal.3", .teal, $prefs.controlsEnabled)
            divider
            toggleRow("Recent events", "A list of what the island showed lately",
                      "clock.arrow.circlepath", .teal, $prefs.recentEnabled)
        case .notifications:
            toggleRow("Messages", "Texts pop out of the island; pull down to reply",
                      "message.fill", .green, $prefs.notifyMessages)
            divider
            toggleRow("Calls", "Accept or decline from the island",
                      "phone.fill", .green, $prefs.notifyCalls)
            divider
            toggleRow("Other apps", "Every other app's notifications",
                      "app.badge.fill", .red, $prefs.notifyApps)
            divider
            toggleRow("Show previews", "Off shows \"New message\" instead of the text",
                      "eye.fill", .red, $prefs.notificationPreviews)
            divider
            toggleRow("Close macOS banners", "Closes the side banner the moment it appears",
                      "rectangle.badge.xmark", .red, $prefs.hideSystemBanners)
            divider
            toggleRow("Glowing border", "Each pop-out glows in its app's colour",
                      "sparkles", .green, $prefs.notificationGlow)
            if prefs.notificationGlow {
                divider
                staticRow("Glow strength", "Softer or brighter border and glow",
                          "sun.max.fill", .green,
                          trailing: AnyView(Slider(value: $prefs.notificationGlowIntensity, in: 0.3...1)
                              .controlSize(.mini)
                              .tint(Color.green)
                              .frame(width: 96)))
            }
            if messagesBanners != .granted {
                divider
                staticRow(messagesBanners == .unknown ? "Uncheck Desktop for Messages" : "Messages Desktop banners on",
                          "Uncheck Desktop so texts never flash on the side",
                          "exclamationmark.bubble.fill", .orange,
                          trailing: AnyView(PillButton(title: "Fix", tint: .orange) {
                              PermissionCenter.openMessagesNotifications()
                          }))
            }
        case .cleanKeyboard:
            toggleRow("Clean Keyboard", "Lock keys and trackpad for a minute to wipe them",
                      "keyboard.fill", .orange, $prefs.cleanKeyboardEnabled)
            divider
            staticRow("How to start", "Controls tab or the menu bar › Clean Keyboard",
                      "play.circle.fill", .gray, trailing: AnyView(EmptyView()))
            divider
            staticRow("How to unlock", "Press and hold the ring for 1.5 s, or wait it out",
                      "lock.open.fill", .gray, trailing: AnyView(EmptyView()))
        case .system:
            staticRow("Accessibility", "Closing banners, calls, Clean Keyboard, catalog play",
                      "accessibility", .blue, trailing: AnyView(status(AXIsProcessTrusted())))
            divider
            staticRow("Full Disk Access", "Notifications and reply targets for texts",
                      "externaldrive.fill", .gray, trailing: AnyView(status(NotificationDatabaseWatcher.canRead())))
            divider
            staticRow("Calendar", "Countdown to your next event (only if you grant access)",
                      "calendar", .red,
                      trailing: AnyView(Group {
                          if CalendarService.status() {
                              status(true)
                          } else {
                              PillButton(title: "Grant") {
                                  CalendarService.shared?.requestAccess { _ in }
                              }
                          }
                      }))
            divider
            staticRow("Messages: Desktop off", "Keeps texts off the side of the screen",
                      "bell.slash.fill", .orange, trailing: AnyView(status(messagesBanners == .granted,
                                                                           unknown: messagesBanners == .unknown)))
            divider
            staticRow("Permissions setup", "Walk through everything in one window",
                      "checklist", .green,
                      trailing: AnyView(PillButton(title: "Open") {
                          NotificationCenter.default.post(name: .showPermissionsSetup, object: nil)
                      }))
            divider
            toggleRow("Check for updates daily", updater.statusText,
                      "arrow.down.circle.fill", .green, $updater.autoCheck)
            divider
            staticRow("Version \(UpdateEngine.currentVersion)", "Look for a newer version now",
                      "sparkles", .purple,
                      trailing: AnyView(PillButton(title: updater.state == .checking ? "Checking…" : "Check") {
                          updater.check(userInitiated: true)
                      }))
        }
    }

    // MARK: Rows

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.07))
            .frame(height: 1)
            .padding(.leading, 40)
    }

    private func toggleRow(_ title: String, _ subtitle: String, _ symbol: String, _ tint: Color,
                           _ value: Binding<Bool>, enabled: Bool = true) -> some View {
        rowBody(title, subtitle, symbol, tint) {
            Toggle("", isOn: value)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .tint(Color.green)
        }
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
    }

    private func staticRow(_ title: String, _ subtitle: String, _ symbol: String, _ tint: Color,
                           trailing: AnyView) -> some View {
        rowBody(title, subtitle, symbol, tint) { trailing }
    }

    private func rowBody<Trailing: View>(_ title: String, _ subtitle: String, _ symbol: String, _ tint: Color,
                                         @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.opacity(0.85)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(minHeight: 34)
    }

    private var lockBadge: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 9))
            .foregroundStyle(Color.white.opacity(0.4))
    }

    private func status(_ ok: Bool, unknown: Bool = false) -> some View {
        Group {
            if ok {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
            } else if unknown {
                Text("Can't check").foregroundStyle(Color.white.opacity(0.45))
            } else {
                Text("Needed").foregroundStyle(Color.orange)
            }
        }
        .font(.system(size: 10.5, weight: .semibold))
    }

    private func updateBanner(_ info: UpdateInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(Color.green)
            Text("Update available: \(info.version)")
                .font(.system(size: 11, weight: .semibold))
            Spacer()
            if case .installing(let step) = updater.state {
                Text(step).font(.system(size: 10)).foregroundStyle(Color.green).lineLimit(1)
            } else {
                PillButton(title: "Install", symbol: "arrow.down.to.line") { updater.install() }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.green.opacity(0.15)))
    }

    // MARK: Helpers

    private var messagesBanners: PermissionCenter.Status { PermissionCenter.messagesBannerStatus() }

    private var permissionsMissing: Bool {
        !AXIsProcessTrusted() || !NotificationDatabaseWatcher.canRead()
    }

    private func tabSubtitle(_ tab: IslandTab) -> String {
        switch tab {
        case .context: return "Slideshow, a call, a build or a download"
        case .activity: return "A download, privacy indicator or live activity"
        case .media: return "Song, artwork and controls"
        case .library: return "Up Next, playlists and search"
        case .timer: return "Countdown timer"
        case .apps: return "Quick Apps row"
        case .clipboard: return "Copied items and screenshots"
        case .controls: return "Sliders and Clean Keyboard"
        case .battery: return "Battery and charging"
        case .recent: return "What the island showed lately"
        case .settings: return "This page"
        }
    }
}
