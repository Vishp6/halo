import SwiftUI

/// The big island: a header row beside the notch (tap it to close), a tab
/// column on the left and the selected page on the right. Pages slide/fade
/// when switching, and the tab highlight glides with matchedGeometryEffect.
@MainActor
struct ExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var nowPlaying: NowPlayingService
    @ObservedObject var timer: TimerService
    @ObservedObject var battery: BatteryService
    let clipboard: ClipboardService
    let controls: SystemControlsService
    let quickApps: QuickAppsService
    let library: MusicLibraryService
    let prefs: Preferences
    var openSettings: () -> Void = {}
    let geometry: IslandGeometry
    let inset: CGFloat
    let namespace: Namespace.ID

    var body: some View {
        let size = model.size(for: .expanded)
        VStack(spacing: 0) {
            header
                .frame(height: geometry.compactHeight)
                .contentShape(Rectangle())
                .onTapGesture {
                    model.collapse()
                }
            HStack(alignment: .top, spacing: 14) {
                tabBar
                ZStack(alignment: .topLeading) {
                    page
                        .id(model.selectedTab)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 0, y: 10)),
                            removal: .opacity))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.top, 8)
            .padding(.bottom, 14)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: model.selectedTab)
            .animation(.spring(response: 0.36, dampingFraction: 0.82), value: model.visibleTabs)
        }
        .padding(.horizontal, inset + 16)
        .foregroundStyle(Color.white)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private var headerTitle: String {
        if model.selectedTab == .media, let info = nowPlaying.info {
            return info.source.appName
        }
        if model.selectedTab == .context {
            if model.isPresenting { return "Presenting" }
            switch model.contextKind {
            case .call: return "Call"
            case .code: return "Build"
            case .browser: return "Downloads"
            case .slides: return "Presenting"
            default: return "Now"
            }
        }
        if model.selectedTab == .timer, timer.isFocus { return "Focus" }
        if model.selectedTab == .activity { return model.focusedSatellite?.title ?? "Activity" }
        return model.selectedTab.title
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(headerTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.7))
                .lineLimit(1)
            Spacer(minLength: geometry.centerGap + 8)
            if battery.status.hasBattery && model.headerBattery {
                Text("\(battery.status.percent)%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(battery.status.tint)
                BatteryGlyph(percent: battery.status.percent, charging: battery.status.isCharging, width: 20)
            }
        }
    }

    /// Tab buttons grow when fewer tabs are shown, so the column always
    /// fills the panel's height.
    private var tabHeight: CGFloat {
        let count = CGFloat(max(1, model.visibleTabs.count))
        let available = model.size(for: .expanded).height - geometry.compactHeight - 22
        return min(28, max(15, available / count - 2))
    }

    private var tabBar: some View {
        let height = tabHeight
        return VStack(spacing: 2) {
            ForEach(model.visibleTabs) { tab in
                let selected = model.selectedTab == tab
                Button {
                    model.selectedTab = tab
                } label: {
                    ZStack {
                        if selected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.16))
                                .matchedGeometryEffect(id: "tabHighlight", in: namespace)
                        }
                        Image(systemName: tab.symbol)
                            .font(.system(size: height > 20 ? 13 : 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(selected ? 1 : 0.5))
                    }
                    .frame(width: 28, height: height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .help(tab.title)
            }
        }
    }

    @ViewBuilder
    private var page: some View {
        switch model.selectedTab {
        case .context:
            ContextPage(model: model)
        case .activity:
            SatellitePage(item: model.focusedSatellite)
        case .media:
            MediaPage(nowPlaying: nowPlaying, animate: model.canAnimate, namespace: namespace)
        case .library:
            LibraryPage(library: library, nowPlaying: nowPlaying)
        case .timer:
            TimerPage(timer: timer)
        case .apps:
            QuickAppsPage(quickApps: quickApps) {
                model.collapse()
            }
        case .clipboard:
            ClipboardPage(clipboard: clipboard)
        case .controls:
            ControlsPage(controls: controls, showCleanKeyboard: model.cleanKeyboardEnabled,
                         onCleanKeyboard: { model.onCleanKeyboard?() })
        case .battery:
            BatteryPage(battery: battery)
        case .recent:
            RecentPage(model: model)
        case .settings:
            IslandSettingsPage(prefs: prefs, clipboard: clipboard, openFullSettings: openSettings)
        }
    }
}

// MARK: - Media

/// Large artwork with a tinted glow, a scrolling title, a scrubbable
/// progress bar and previous / play-pause / next.
@MainActor
struct MediaPage: View {
    @ObservedObject var nowPlaying: NowPlayingService
    let animate: Bool
    let namespace: Namespace.ID

    var body: some View {
        if let info = nowPlaying.info {
            let tint = nowPlaying.tint.map { Color(nsColor: $0) } ?? Color.white
            HStack(alignment: .center, spacing: 16) {
                ArtworkView(image: nowPlaying.artwork, size: 104, cornerRadius: 18, key: nowPlaying.artworkKey)
                    .matchedGeometryEffect(id: "artwork", in: namespace)
                    .shadow(color: tint.opacity(0.55), radius: 16, x: 0, y: 4)
                    .scaleEffect(info.isPlaying ? 1 : 0.92)
                    .animation(.spring(response: 0.45, dampingFraction: 0.62), value: info.isPlaying)
                VStack(alignment: .leading, spacing: 4) {
                    MarqueeText(text: info.title.isEmpty ? "Unknown title" : info.title,
                                size: 15, animate: animate)
                    Text(info.artist.isEmpty ? info.album : info.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(1)
                    if info.isPlaying && animate {
                        TimelineView(.periodic(from: Date(), by: 0.5)) { timeline in
                            progress(info: info, tint: tint, at: timeline.date)
                        }
                    } else {
                        progress(info: info, tint: tint, at: Date())
                    }
                    HStack(spacing: 22) {
                        ControlButton(symbol: "backward.fill", size: 16) {
                            nowPlaying.send(.previous)
                        }
                        ControlButton(symbol: info.isPlaying ? "pause.fill" : "play.fill", size: 24) {
                            nowPlaying.send(.playPause)
                        }
                        ControlButton(symbol: "forward.fill", size: 16) {
                            nowPlaying.send(.next)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Nothing playing")
                    .font(.system(size: 14, weight: .semibold))
                if nowPlaying.deniedSources.isEmpty {
                    Text("Play something in Music or Spotify and it shows up here.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Automation access was turned off for \(deniedNames). Turn it on in System Settings > Privacy & Security > Automation.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        PillButton(title: "Open Settings", symbol: "gearshape.fill") {
                            nowPlaying.openAutomationSettings()
                        }
                        PillButton(title: "Retry", symbol: "arrow.clockwise") {
                            nowPlaying.retryPermissions()
                        }
                    }
                }
            }
        }
    }

    private func progress(info: NowPlayingInfo, tint: Color, at date: Date) -> some View {
        let position = info.livePosition(at: date)
        return VStack(spacing: 1) {
            ScrubBar(fraction: info.duration > 0 ? position / info.duration : 0, tint: tint) { fraction in
                nowPlaying.seek(to: fraction * info.duration)
            }
            HStack {
                Text(Format.clock(position))
                Spacer()
                Text("-" + Format.clock(max(0, info.duration - position)))
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.5))
        }
        .padding(.top, 4)
    }

    private var deniedNames: String {
        nowPlaying.deniedSources.map { $0.appName }.sorted().joined(separator: " and ")
    }
}

// MARK: - Quick Apps

@MainActor
struct QuickAppsPage: View {
    @ObservedObject var quickApps: QuickAppsService
    let onLaunch: () -> Void

    private let columns = Array(repeating: GridItem(.fixed(48), spacing: 10), count: 7)

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(quickApps.apps) { app in
                    Button {
                        quickApps.launch(app)
                        onLaunch()
                    } label: {
                        VStack(spacing: 3) {
                            Image(nsImage: quickApps.icon(for: app))
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 38, height: 38)
                            Text(app.name)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.65))
                                .lineLimit(1)
                        }
                        .frame(width: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .help(app.name)
                    .contextMenu {
                        Button("Remove from Quick Apps") {
                            quickApps.remove(app)
                        }
                        Button("Restore Default Apps") {
                            quickApps.restoreDefaults()
                        }
                    }
                }
                Button {
                    quickApps.addViaPanel()
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.35),
                                              style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                        .frame(width: 38, height: 38)
                        Text("Add")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.65))
                    }
                    .frame(width: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .help("Add an app")
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - Clipboard

@MainActor
struct ClipboardPage: View {
    @ObservedObject var clipboard: ClipboardService

    var body: some View {
        if !clipboard.isEnabled {
            VStack(alignment: .leading, spacing: 6) {
                Text("Clipboard history is off")
                    .font(.system(size: 14, weight: .semibold))
                PillButton(title: "Turn On", symbol: "doc.on.clipboard") {
                    clipboard.isEnabled = true
                }
            }
        } else if clipboard.items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Nothing copied yet")
                    .font(.system(size: 14, weight: .semibold))
                Text("Text and images you copy, and new screenshots, show up here. Click one to copy it again, or drag a screenshot out. Kept in memory only; password-manager copies are skipped.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Click to copy")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                    Spacer()
                    Button("Clear") {
                        clipboard.clear()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(clipboard.items) { item in
                            Button {
                                clipboard.copy(item)
                            } label: {
                                ClipboardRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .onDrag {
                                clipboard.dragProvider(for: item)
                            }
                            .contextMenu {
                                Button("Copy") { clipboard.copy(item) }
                                if let url = item.fileURL {
                                    Button("Show in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                }
                                Button("Remove") { clipboard.remove(item) }
                            }
                        }
                    }
                }
            }
        }
    }
}

@MainActor
struct ClipboardRow: View {
    let item: ClipboardService.Item

    var body: some View {
        HStack(spacing: 8) {
            if item.isImage {
                Group {
                    if let thumbnail = item.thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "photo")
                            .foregroundStyle(Color.white.opacity(0.6))
                    }
                }
                .frame(width: 52, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.fileURL != nil ? "\(Int(item.pixelSize.width))×\(Int(item.pixelSize.height)) · drag to drop file"
                                             : "\(Int(item.pixelSize.width))×\(Int(item.pixelSize.height))")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
            } else {
                Text(item.text.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Text(item.date, style: .time)
                .font(.system(size: 9))
                .foregroundStyle(Color.white.opacity(0.4))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, item.isImage ? 3 : 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.07))
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Controls

/// Volume, display brightness and keyboard backlight. The service only
/// reads/listens while this page is on screen. Rows for controls this Mac
/// doesn't support are hidden.
@MainActor
struct ControlsPage: View {
    @ObservedObject var controls: SystemControlsService
    var showCleanKeyboard = true
    var onCleanKeyboard: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if controls.hasVolume {
                HStack(spacing: 10) {
                    Button {
                        controls.setMuted(!controls.isMuted)
                    } label: {
                        Image(systemName: controls.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 24, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .help(controls.isMuted ? "Unmute" : "Mute")
                    sliderRow(value: $controls.volumeSlider)
                }
            } else {
                Text("This output device has no volume control.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
            }

            if controls.hasBrightness {
                HStack(spacing: 10) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 24, height: 20)
                        .help("Display brightness")
                    sliderRow(value: $controls.brightnessSlider)
                }
            }

            if controls.hasKeyboardBacklight {
                HStack(spacing: 10) {
                    Image(systemName: "light.max")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 24, height: 20)
                        .help("Keyboard backlight")
                    sliderRow(value: $controls.keyboardSlider)
                }
            }

            if !controls.hasBrightness && !controls.hasKeyboardBacklight {
                Text("Brightness controls aren't available on this Mac.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.5))
            }

            if showCleanKeyboard {
                PillButton(title: "Clean Keyboard (1 min)", symbol: "keyboard") {
                    onCleanKeyboard()
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func sliderRow(value: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Slider(value: value, in: 0...1)
                .controlSize(.small)
                .tint(Color.white)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.6))
                .frame(width: 36, alignment: .trailing)
        }
    }
}

// MARK: - Timer

@MainActor
struct TimerPage: View {
    @ObservedObject var timer: TimerService

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.12), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: timer.state == .idle ? 0 : timer.fraction)
                    .stroke(IslandAccent.focus, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.4), value: timer.fraction)
                Text(Format.countdown(timer.state == .idle ? timer.lastDuration : timer.remaining))
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 8)
            }
            .frame(width: 84, height: 84)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(TimerService.presets, id: \.self) { minutes in
                        PillButton(title: "\(minutes)m",
                                   highlighted: timer.state != .idle && Int(timer.total / 60) == minutes) {
                            timer.start(minutes: minutes)
                        }
                    }
                }
                HStack(spacing: 8) {
                    PillButton(title: primaryTitle, symbol: primarySymbol, tint: IslandAccent.focus, highlighted: true) {
                        timer.toggle()
                    }
                    PillButton(title: "Focus", symbol: "moon.fill", tint: IslandAccent.focus,
                               highlighted: timer.isFocus) {
                        timer.startFocus()
                    }
                    .help("25-minute Focus session: mutes notification pop-outs (calls still come through)")
                    if timer.state != .idle {
                        PillButton(title: "5 min", symbol: "plus") {
                            timer.add(minutes: 5)
                        }
                    }
                    PillButton(title: timer.state == .idle ? "Reset" : "End",
                               symbol: timer.state == .idle ? "arrow.counterclockwise" : "xmark") {
                        timer.reset()
                    }
                    .disabled(timer.state == .idle)
                    .opacity(timer.state == .idle ? 0.4 : 1)
                }
            }
        }
    }

    private var primaryTitle: String {
        switch timer.state {
        case .idle: return "Start"
        case .running: return "Pause"
        case .paused: return "Resume"
        }
    }

    private var primarySymbol: String {
        timer.state == .running ? "pause.fill" : "play.fill"
    }
}

// MARK: - Battery

@MainActor
struct BatteryPage: View {
    @ObservedObject var battery: BatteryService

    var body: some View {
        let status = battery.status
        if status.hasBattery {
            HStack(alignment: .center, spacing: 18) {
                BatteryGlyph(percent: status.percent, charging: status.isCharging, width: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(status.percent)%")
                        .font(.system(size: 28, weight: .semibold).monospacedDigit())
                        .foregroundStyle(status.tint)
                    Text(status.stateDescription)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                    if let time = status.timeDescription {
                        Text(time)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                }
            }
            .frame(maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("No battery")
                    .font(.system(size: 14, weight: .semibold))
                Text("This Mac runs on power only.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
        }
    }
}

// MARK: - Recent

@MainActor
struct RecentPage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        if model.recent.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("No recent activity")
                    .font(.system(size: 14, weight: .semibold))
                Text("Timer, battery and song-change events from this app show up here.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Recent")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                    Spacer()
                    Button("Clear") {
                        model.clearRecent()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                }
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.recent) { item in
                            HStack(spacing: 8) {
                                ActivityIcon(activity: item, size: 22)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(item.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text(item.subtitle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color.white.opacity(0.55))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(item.date, style: .time)
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.white.opacity(0.4))
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }
}




// MARK: - Satellite / live activity panel

@MainActor
struct SatellitePage: View {
    let item: IslandSatellite?

    var body: some View {
        if let item {
            let color = Color(nsColor: item.tint)
            HStack(alignment: .center, spacing: 18) {
                ZStack {
                    Circle()
                        .stroke(color.opacity(0.22), lineWidth: 5)
                    if let progress = item.progress {
                        Circle()
                            .trim(from: 0, to: max(0.03, min(1, progress)))
                            .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    Image(systemName: item.symbol)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(color)
                }
                .frame(width: 84, height: 84)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .lineLimit(2)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.7))
                            .lineLimit(2)
                    }
                    if let progress = item.progress {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(color)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("No activity")
                    .font(.system(size: 14, weight: .semibold))
                Text("Live activities appear here when you open their circle.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
        }
    }
}

// MARK: - Context (presentation, call, build, download)

@MainActor
struct ContextPage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        if model.isPresenting || model.contextKind == .slides {
            PresentationPage(model: model)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: model.contextBanner?.symbol ?? "app")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(nsColor: model.contextBanner?.tint ?? .white))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.contextBanner?.title ?? "Ready")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                        if let sub = model.contextBanner?.subtitle, !sub.isEmpty {
                            Text(sub)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(Color.white.opacity(0.6))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

@MainActor
struct PresentationPage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        let n = model.slideNumber
        let t = model.slideCount
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(n != nil && t != nil ? "Slide \(n!)/\(t!)" : "Slideshow")
                    .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Format.clock(model.slideElapsed))
                    .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white)
                Button {
                    model.onResetSlideTimer?()
                } label: {
                    Text("Reset")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.8))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Reset the presentation timer")
            }
            HStack(spacing: 8) {
                PillButton(title: "Previous", symbol: "backward.fill") {
                    model.onSlidePrevious?()
                }
                PillButton(title: "Next", symbol: "forward.fill") {
                    model.onSlideNext?()
                }
                PillButton(title: "End Show", symbol: "xmark") {
                    model.onEndShow?()
                    model.collapse()
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
