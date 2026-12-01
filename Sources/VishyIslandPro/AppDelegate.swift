import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: IslandModel?
    private var nowPlaying: NowPlayingService?
    private var timerService: TimerService?
    private var battery: BatteryService?
    private var clipboard: ClipboardService?
    private var controls: SystemControlsService?
    private var quickApps: QuickAppsService?
    private var systemActivity: SystemActivityMonitor?
    private var cancellables = Set<AnyCancellable>()
    private var windowController: IslandWindowController?
    private var menuBar: MenuBarController?
    private var prefs: Preferences?
    private var settings: SettingsWindowController?
    private let setup = PermissionsSetupController()
    private var mediaKeyMonitor: Any?
    private var notifications: NotificationMonitor?
    private var cleanKeyboard: CleanKeyboardController?
    private var library: MusicLibraryService?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        SystemNotifier.requestAuthorization()

        let model = IslandModel()
        let nowPlaying = NowPlayingService()
        let timer = TimerService()
        let battery = BatteryService()
        let clipboard = ClipboardService()
        let controls = SystemControlsService()
        let quickApps = QuickAppsService()
        let library = MusicLibraryService()
        let systemActivity = SystemActivityMonitor()
        let prefs = Preferences()
        let notifications = NotificationMonitor(model: model, prefs: prefs)
        let settings = SettingsWindowController(prefs: prefs, clipboard: clipboard, notifications: notifications)

        // Which tab to show when the island is opened.
        model.preferredTab = { [weak nowPlaying, weak timer] in
            if let info = nowPlaying?.info, info.isPlaying { return .media }
            if let timer, timer.state != .idle { return .timer }
            if nowPlaying?.info != nil { return .media }
            return .battery
        }

        nowPlaying.onTrackChange = { [weak model] track, artwork in
            model?.post(LiveActivity(
                symbol: "music.note",
                tint: .pink,
                title: track.title.isEmpty ? "Now Playing" : track.title,
                subtitle: track.artist.isEmpty ? track.source.appName : track.artist,
                artwork: artwork
            ))
        }

        timer.onFinish = { [weak model] total in
            let label = Format.clock(total)
            model?.post(LiveActivity(
                symbol: "timer",
                tint: .orange,
                title: "Timer done",
                subtitle: "\(label) timer finished"
            ))
            SystemNotifier.post(title: "Timer done", body: "Your \(label) timer finished.")
            NSSound(named: NSSound.Name("Glass"))?.play()
        }

        battery.onEvent = { [weak model, weak prefs] event in
            switch event {
            case .pluggedIn, .unplugged:
                guard prefs?.chargingAlerts != false else { return }
            case .low:
                guard prefs?.batteryEnabled != false else { return }
            }
            switch event {
            case .pluggedIn(let percent):
                model?.post(LiveActivity(symbol: "bolt.fill", tint: .green,
                                         title: "Charging", subtitle: "Battery at \(percent)%"))
            case .unplugged(let percent):
                model?.post(LiveActivity(symbol: "bolt.slash.fill", tint: .white,
                                         title: "On battery", subtitle: "Battery at \(percent)%"))
            case .low(let percent):
                model?.post(LiveActivity(symbol: "exclamationmark.triangle.fill", tint: .red,
                                         title: "Low battery", subtitle: "\(percent)% remaining"))
                SystemNotifier.post(title: "Low battery", body: "\(percent)% remaining. Plug in soon.")
            }
        }

        let windowController = IslandWindowController(model: model, nowPlaying: nowPlaying,
                                                      timer: timer, battery: battery,
                                                      clipboard: clipboard, controls: controls,
                                                      quickApps: quickApps,
                                                      library: library,
                                                      openSettings: { [weak settings] in settings?.show() },
                                                      systemActivity: systemActivity,
                                                      prefs: prefs)
        windowController.start()

        let menuBar = MenuBarController(model: model, timer: timer, settings: settings)

        // Island-style HUDs for volume and brightness (push-based listeners).
        controls.onVolumeChange = { [weak model, weak prefs] volume, muted in
            guard prefs?.hudsEnabled == true else { return }
            model?.showHUD(.volume, level: Double(volume), muted: muted)
        }
        controls.onBrightnessChange = { [weak model, weak prefs] value in
            guard prefs?.hudsEnabled == true else { return }
            model?.showHUD(.brightness, level: Double(value))
        }
        prefs.$hudsEnabled
            .removeDuplicates()
            .sink { [weak controls] enabled in
                controls?.setHUDMonitoring(enabled)
            }
            .store(in: &cancellables)
        // Notifications from other apps: (re)pick the source when the
        // per-type switches change.
        prefs.$notifyMessages
            .combineLatest(prefs.$notifyCalls, prefs.$notifyApps)
            .map { $0 || $1 || $2 }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak notifications] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { notifications?.reconfigure() }
                }
            }
            .store(in: &cancellables)
        notifications.start()

        let cleanKeyboard = CleanKeyboardController(model: model)
        model.onCleanKeyboard = { [weak cleanKeyboard, weak prefs] in
            guard prefs?.cleanKeyboardEnabled != false else { return }
            // Let the menu / island close first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                MainActor.assumeIsolated { cleanKeyboard?.start() }
            }
        }
        // Never stay locked across a screen lock or sleep.
        systemActivity.$isActive
            .removeDuplicates()
            .filter { !$0 }
            .sink { [weak cleanKeyboard] _ in cleanKeyboard?.stop() }
            .store(in: &cancellables)
        // A one-time, gentle hint if no permission has been given yet.
        if notifications.source == .none && !UserDefaults.standard.bool(forKey: "notificationHintShown") {
            UserDefaults.standard.set(true, forKey: "notificationHintShown")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak model] in
                MainActor.assumeIsolated {
                    model?.post(LiveActivity(symbol: "bell.badge.fill", tint: .blue,
                                             title: "Texts and calls in the island",
                                             subtitle: "Menu bar > Settings… > Allow Accessibility"))
                }
            }
        }

        // Feature switches (island Settings tab / Settings window): apply live.
        func applyFeatures() {
            var hidden: Set<IslandTab> = []
            if !prefs.musicEnabled { hidden.insert(.media) }
            if !prefs.musicEnabled || !(prefs.upNextEnabled || prefs.recentPlaylistsEnabled || prefs.songSearchEnabled) {
                hidden.insert(.library)
            }
            if !prefs.timerEnabled { hidden.insert(.timer) }
            if !clipboard.isEnabled { hidden.insert(.clipboard) }
            if !prefs.controlsEnabled { hidden.insert(.controls) }
            if !prefs.batteryEnabled { hidden.insert(.battery) }
            if !prefs.recentEnabled { hidden.insert(.recent) }
            // Tabs & menus: tabs hidden by choice (Settings always stays).
            for name in prefs.hiddenTabNames {
                if let tab = IslandTab(rawValue: name), tab != .settings { hidden.insert(tab) }
            }
            if model.hiddenTabs != hidden { model.hiddenTabs = hidden }
            if model.headerBattery != prefs.headerBattery { model.headerBattery = prefs.headerBattery }
            if model.cleanKeyboardEnabled != prefs.cleanKeyboardEnabled {
                model.cleanKeyboardEnabled = prefs.cleanKeyboardEnabled
            }
            nowPlaying.setEnabled(prefs.musicEnabled)
            library.upNextEnabled = prefs.upNextEnabled
            library.playlistsEnabled = prefs.recentPlaylistsEnabled
            library.searchEnabled = prefs.songSearchEnabled
            clipboard.screenshotsEnabled = prefs.screenshotsInClipboard
            battery.setEnabled(prefs.batteryEnabled || prefs.chargingAlerts)
            if !prefs.timerEnabled && timer.state != .idle { timer.reset() }
            menuBar.setFeatures(timer: prefs.timerEnabled, cleanKeyboard: prefs.cleanKeyboardEnabled,
                                hidden: prefs.hiddenMenuItems)
        }
        applyFeatures()
        Publishers.Merge(prefs.objectWillChange.map { _ in () }, clipboard.$isEnabled.map { _ in () })
            .receive(on: RunLoop.main)
            .sink { _ in applyFeatures() }
            .store(in: &cancellables)

        prefs.$quickAppsEnabled
            .removeDuplicates()
            .sink { [weak model] enabled in
                model?.quickAppsEnabled = enabled
            }
            .store(in: &cancellables)

        // Brightness keys arrive as systemDefined events (subtype 8, keys 2/3).
        // Used only as a hint that a brightness change came from the user.
        mediaKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak controls] event in
            guard event.subtype.rawValue == 8 else { return }
            let key = (event.data1 & 0xFFFF_0000) >> 16
            guard key == 2 || key == 3 else { return }
            MainActor.assumeIsolated {
                controls?.noteBrightnessKey()
            }
        }

        systemActivity.start()
        nowPlaying.start()
        battery.start()
        clipboard.start()

        // Pause polling and display ticks while the screen is locked or asleep.
        systemActivity.$isActive
            .removeDuplicates()
            .dropFirst()
            .sink { [weak nowPlaying, weak timer, weak battery, weak clipboard] active in
                nowPlaying?.setSystemActive(active)
                timer?.setSystemActive(active)
                battery?.setSystemActive(active)
                clipboard?.setSystemActive(active)
            }
            .store(in: &cancellables)

        // The island only shows in compact form when there's something live;
        // otherwise it hides inside the notch.
        nowPlaying.$info
            .map { $0?.isPlaying == true }
            .combineLatest(timer.$state.map { $0 != .idle },
                           battery.$status.map { $0.isLow },
                           prefs.$batteryEnabled)
            .map { playing, timing, low, batteryOn in playing || timing || (low && batteryOn) }
            .removeDuplicates()
            .sink { [weak model] live in
                model?.hasLiveContent = live
            }
            .store(in: &cancellables)

        // Library tab: load Up Next / playlists when it opens, and refresh
        // Up Next when the song changes while it's open.
        let libraryOpen = model.$isExpanded
            .combineLatest(model.$selectedTab)
            .map { expanded, tab in expanded && tab == .library }
            .removeDuplicates()
        libraryOpen
            .filter { $0 }
            .sink { [weak library] _ in library?.refresh() }
            .store(in: &cancellables)
        nowPlaying.$artworkKey
            .removeDuplicates()
            .combineLatest(libraryOpen)
            .filter { $0.1 }
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak library] _ in library?.refresh() }
            .store(in: &cancellables)
        self.library = library

        // Re-check the screenshot folder setting when the Clipboard tab opens.
        model.$isExpanded
            .combineLatest(model.$selectedTab)
            .map { expanded, tab in expanded && tab == .clipboard }
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak clipboard] _ in
                clipboard?.refreshScreenshotFolder()
            }
            .store(in: &cancellables)

        // Volume/brightness are only read while the Controls tab is on screen.
        model.$isExpanded
            .combineLatest(model.$selectedTab, model.$isVisible)
            .map { expanded, tab, visible in expanded && visible && tab == .controls }
            .removeDuplicates()
            .sink { [weak controls] open in
                controls?.setOpen(open)
            }
            .store(in: &cancellables)

        self.model = model
        self.nowPlaying = nowPlaying
        self.timerService = timer
        self.battery = battery
        self.clipboard = clipboard
        self.controls = controls
        self.quickApps = quickApps
        self.systemActivity = systemActivity
        self.windowController = windowController
        self.menuBar = menuBar
        self.prefs = prefs
        self.settings = settings

        // First-launch permissions window (also when something is missing).
        setup.center.onChange = { [weak notifications] in notifications?.reconfigure() }
        NotificationCenter.default.addObserver(forName: .showPermissionsSetup, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setup.show() }
        }
        setup.showIfNeeded()
        Updater.shared.start()
        self.notifications = notifications
        self.cleanKeyboard = cleanKeyboard
    }
}
