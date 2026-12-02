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
    private var privacy: PrivacyService?
    private var progress: ProgressService?
    private var calendar: CalendarService?
    private var liveNotices: LiveNoticeService?
    private var bluetooth: BluetoothService?
    private var context: ContextService?
    private var hudTap: SystemHUDTap?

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
        let privacy = PrivacyService()
        let progress = ProgressService()
        let calendar = CalendarService()
        let liveNotices = LiveNoticeService()
        let bluetooth = BluetoothService()
        let context = ContextService()
        let hudTap = SystemHUDTap()
        CalendarService.shared = calendar
        LiveNoticeParser.sink = { [weak liveNotices] item in liveNotices?.ingest(item) }
        bluetooth.onConnect = { [weak model, weak prefs] name, symbol in
            guard prefs?.bluetoothPops == true else { return }
            model?.post(LiveActivity(symbol: symbol, tint: .blue,
                                     title: "\(name) Connected", subtitle: ""),
                        duration: 2)
        }

        // Which tab to show when the island is opened.
        // Match whatever is actually shown in the compact pill, so clicking
        // the island opens that activity (a satellite click uses its own tab).
        model.preferredTab = { [weak nowPlaying, weak timer, weak context, weak model] in
            if let context, context.isPresenting { return .context }
            if nowPlaying?.info?.isPlaying == true { return .media }
            if let timer, timer.state != .idle { return .timer }
            if let context, context.kind == .call, context.hasContent { return .context }
            if let context, (context.kind == .code || context.kind == .browser), context.hasContent { return .context }
            if model?.pillActivity != nil { return .activity }
            if nowPlaying?.info != nil { return .media }
            return .battery
        }
        model.onSlidePrevious = { [weak context] in context?.goToSlide(delta: -1) }
        model.onSlideNext = { [weak context] in context?.goToSlide(delta: 1) }
        model.onEndShow = { [weak context] in context?.endShow() }
        model.onResetSlideTimer = { [weak context] in context?.resetSlideTimer() }

        nowPlaying.onTrackChange = { [weak model] track, artwork in
            model?.post(LiveActivity(
                symbol: "music.note",
                tint: .pink,
                title: track.title.isEmpty ? "Now Playing" : track.title,
                subtitle: track.artist.isEmpty ? track.source.appName : track.artist,
                artwork: artwork
            ))
        }

        timer.onFinish = { [weak model] total, wasFocus in
            let label = Format.clock(total)
            model?.post(LiveActivity(
                symbol: wasFocus ? "moon.fill" : "timer",
                tint: IslandAccent.focus,
                title: wasFocus ? "Focus session done" : "Timer done",
                subtitle: "\(label) \(wasFocus ? "focus" : "timer") finished"
            ))
            SystemNotifier.post(title: wasFocus ? "Focus session done" : "Timer done",
                                body: "Your \(label) \(wasFocus ? "focus session" : "timer") finished.")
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
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--resume-focus=") }) {
            let parts = arg.dropFirst("--resume-focus=".count)
                .split(separator: "/")
                .compactMap { TimeInterval($0) }
            if let remaining = parts.first, remaining > 0 {
                let total = parts.count > 1 ? max(parts[1], remaining) : max(remaining, 25 * 60)
                timer.start(remaining: remaining, total: total, focus: true)
                AppLog.write("timer: resumed a Focus session")
            }
        } else if CommandLine.arguments.contains("--start-focus") {
            timer.startFocus()
            AppLog.write("timer: started a test Focus session")
        }

        // Island-style HUDs for volume and brightness (push-based listeners).
        controls.onVolumeChange = { [weak model, weak prefs] volume, muted in
            guard prefs?.hudsEnabled == true else { return }
            model?.showHUD(.volume, level: Double(volume), muted: muted)
        }
        controls.onBrightnessChange = { [weak model, weak prefs] value in
            guard prefs?.hudsEnabled == true else { return }
            model?.showHUD(.brightness, level: Double(value))
        }
        func applyHUDTap() {
            let showOurs = prefs.hudsEnabled
            let replace = prefs.replaceSystemHUD && showOurs
            controls.setHUDMonitoring(showOurs || prefs.replaceSystemHUD)
            if replace {
                hudTap.start(controls: controls, enabled: { prefs.replaceSystemHUD && prefs.hudsEnabled }) { kind, level, muted in
                    model.showHUD(kind, level: level, muted: muted)
                }
            } else {
                hudTap.stop()
            }
        }
        applyHUDTap()
        prefs.$hudsEnabled
            .combineLatest(prefs.$replaceSystemHUD)
            .removeDuplicates(by: ==)
            .dropFirst()
            .sink { _ in applyHUDTap() }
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
            if !prefs.focusEnabled && timer.isFocus { timer.reset() }
            menuBar.setFeatures(timer: prefs.timerEnabled, cleanKeyboard: prefs.cleanKeyboardEnabled,
                                hidden: prefs.hiddenMenuItems)
            if prefs.privacyIndicators { privacy.start() } else { privacy.stop() }
            if prefs.progressIndicators { progress.start() } else { progress.stop() }
            if prefs.calendarCountdown { calendar.start() } else { calendar.stop() }
            if prefs.bluetoothPops { bluetooth.start() } else { bluetooth.stop() }
            if !prefs.liveNotices { liveNotices.clear() }
            if prefs.contextEnabled {
                context.start(enabled: { prefs.contextEnabled },
                              kindEnabled: { !prefs.hiddenContextKinds.contains($0.rawValue) })
                context.reapply()
            } else {
                context.stop()
            }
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
            .combineLatest(model.$contextBanner.map { $0 != nil }.combineLatest(model.$isPresenting, model.$pillActivity.map { $0 != nil }))
            .map { tuple, ctx in
                let (playing, timing, low, batteryOn) = tuple
                let (hasContext, presenting, hasPill) = ctx
                return playing || timing || (low && batteryOn) || hasContext || presenting || hasPill
            }
            .removeDuplicates()
            .sink { [weak model] live in
                model?.hasLiveContent = live
            }
            .store(in: &cancellables)

        func updateContextBanner() {
            model.contextKind = prefs.contextEnabled ? context.kind : nil
            model.isPresenting = prefs.contextEnabled && context.isPresenting
            model.slideNumber = context.slideNumber
            model.slideCount = context.slideCount
            model.slideElapsed = context.slideElapsed
            guard prefs.contextEnabled, let kind = context.kind else {
                if model.contextBanner != nil { model.contextBanner = nil }
                return
            }
            var symbol = kind.symbol
            var title = context.appName ?? kind.title
            var subtitle = ""
            var tint = NSColor.white
            var show = true
            switch kind {
            case .music:
                show = false
            case .slides:
                // The compact island draws a dedicated Slide N/T + timer view
                // while a show is running. Don't show a truncated app name.
                show = false
            case .code:
                symbol = "hammer.fill"
                tint = .systemBlue
                if let item = progress.satellites.first(where: { $0.kind == .progress }) {
                    title = item.title
                    subtitle = item.subtitle
                } else {
                    show = false
                }
            case .call:
                if context.callMuted == true {
                    symbol = "mic.slash.fill"
                    tint = .systemRed
                    subtitle = "Muted"
                } else if context.callMuted == false {
                    symbol = "mic.fill"
                    tint = .systemGreen
                    subtitle = "Mic on"
                } else {
                    symbol = "video.fill"
                    tint = .systemGreen
                    subtitle = "In a call"
                }
            case .browser:
                if let item = progress.satellites.first(where: { $0.kind == .progress }) {
                    symbol = "arrow.down.circle.fill"
                    tint = .systemBlue
                    title = item.title
                    subtitle = item.subtitle
                } else {
                    show = false
                }
            }
            let banner = show ? ContextBanner(symbol: symbol, title: title, subtitle: subtitle, tint: tint) : nil
            if model.contextBanner != banner { model.contextBanner = banner }
        }
        Publishers.MergeMany(
            context.objectWillChange.map { _ in () },
            progress.objectWillChange.map { _ in () },
            timer.objectWillChange.map { _ in () },
            prefs.objectWillChange.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { _ in updateContextBanner() }
        .store(in: &cancellables)
        updateContextBanner()

        // Focus mutes message and app pop-outs (calls still come through).
        timer.$isFocus
            .combineLatest(timer.$state)
            .map { $0 && $1 == .running }
            .removeDuplicates()
            .sink { [weak model] muted in
                model?.notificationsMuted = muted
            }
            .store(in: &cancellables)

        func refreshSatellites() {
            var items: [IslandSatellite] = []
            if prefs.privacyIndicators { items += privacy.satellites }
            if prefs.progressIndicators { items += progress.satellites }
            if prefs.calendarCountdown { items += calendar.satellites }
            if prefs.liveNotices { items += liveNotices.satellites }
            let timerActive = timer.state != .idle && (prefs.timerEnabled || (timer.isFocus && prefs.focusEnabled))
            if timerActive {
                items.insert(IslandSatellite(id: "timer",
                                             kind: timer.isFocus ? .focus : .timer,
                                             symbol: timer.isFocus ? "moon.fill" : "timer",
                                             tint: IslandAccent.focusNS,
                                             title: timer.isFocus ? "Focus" : "Timer",
                                             subtitle: Format.countdown(timer.remaining),
                                             progress: timer.fraction, side: .right), at: 0)
            }

            // The compact pill keeps one primary activity. A circle is only
            // used when something else is already occupying the island.
            let presenting = prefs.contextEnabled && context.isPresenting
            let playing = nowPlaying.info?.isPlaying == true
            let bannerOccupies = model.contextBanner != nil && !presenting && !playing && !timerActive

            var secondaries: [IslandSatellite] = []
            var pill: IslandSatellite? = nil
            if presenting || playing {
                secondaries = items
            } else if timerActive {
                secondaries = items.filter { $0.id != "timer" }
            } else if bannerOccupies {
                secondaries = items
            } else if let first = items.first {
                pill = first
                secondaries = Array(items.dropFirst())
            }
            if !prefs.standaloneCircles { secondaries = [] }

            if model.pillActivity != pill { model.pillActivity = pill }
            if secondaries.map(\.id) != model.satellites.map(\.id)
                || secondaries.map(\.subtitle) != model.satellites.map(\.subtitle)
                || secondaries.map(\.progress) != model.satellites.map(\.progress) {
                model.satellites = secondaries
            }
        }
        Publishers.MergeMany(
            privacy.objectWillChange.map { _ in () },
            progress.objectWillChange.map { _ in () },
            calendar.objectWillChange.map { _ in () },
            liveNotices.objectWillChange.map { _ in () },
            bluetooth.objectWillChange.map { _ in () },
            timer.objectWillChange.map { _ in () },
            prefs.objectWillChange.map { _ in () },
            nowPlaying.objectWillChange.map { _ in () },
            context.objectWillChange.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { _ in refreshSatellites() }
        .store(in: &cancellables)
        refreshSatellites()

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
        self.privacy = privacy
        self.progress = progress
        self.calendar = calendar
        self.liveNotices = liveNotices
        self.bluetooth = bluetooth
        self.context = context
        self.hudTap = hudTap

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

        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--expand-tab=") }) {
            let raw = String(arg.dropFirst("--expand-tab=".count))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak model] in
                guard let model else { return }
                switch raw {
                case "timer", "focus", "activity":
                    if let sat = model.satellites.first(where: { $0.kind == .focus || $0.kind == .timer }) {
                        model.selectSatellite(sat)
                    } else {
                        model.expand(tab: .timer)
                    }
                case "media":
                    model.expand(tab: .media)
                case "pill":
                    model.expand()
                default:
                    break
                }
                AppLog.write("island: expanded tab \(raw)")
            }
        }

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
