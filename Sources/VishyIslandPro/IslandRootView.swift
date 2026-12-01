import SwiftUI

/// Root of the panel. The panel never resizes. This view draws the black
/// island at the top and morphs it between idle, compact, pop and expanded
/// with springs. The outline itself (IslandShape) animates its corner radii,
/// and the artwork flies between compact and expanded with
/// matchedGeometryEffect.
@MainActor
struct IslandRootView: View {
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

    @Namespace private var namespace

    var body: some View {
        let geometry = model.geometry
        let mode = model.mode
        let size = model.size(for: mode)
        let radii = model.radii(for: mode)
        let inset = model.contentInset(for: mode)
        let shape = IslandShape(topRadius: radii.top, bottomRadius: radii.bottom, floating: !geometry.hasNotch)
        let tint = nowPlaying.tint.map { Color(nsColor: $0) }
        let showGlow = mode == .expanded && model.selectedTab == .media && nowPlaying.info != nil

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)
                    .opacity(model.shapeOpacity(for: mode))
                if showGlow, let tint {
                    RadialGradient(colors: [tint.opacity(0.28), tint.opacity(0.0)],
                                   center: UnitPoint(x: 0.2, y: 0.55),
                                   startRadius: 4, endRadius: 280)
                        .transition(.opacity)
                }
                content(mode: mode, geometry: geometry, inset: inset)
                    .offset(x: model.nudge * 10)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
            .contentShape(shape)
            .shadow(color: shadowColor(mode: mode, tint: tint, glow: showGlow),
                    radius: mode == .expanded ? 22 : 12, x: 0, y: mode == .expanded ? 6 : 3)
            .onTapGesture {
                if mode == .notification {
                    model.performNotificationAction(.open)
                } else if mode != .expanded {
                    model.expand()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, geometry.topOffset)
        .frame(width: IslandGeometry.panelWidth, height: geometry.panelHeight, alignment: .top)
        .animation(IslandRootView.animation(for: mode), value: mode)
        .animation(.spring(response: 0.3, dampingFraction: 0.62), value: model.isHovering)
        .animation(.spring(response: 0.22, dampingFraction: 0.55), value: model.nudge)
        .animation(.easeInOut(duration: 0.45), value: nowPlaying.artworkKey)
        .environment(\.colorScheme, .dark)
        .onExitCommand {
            model.collapse()
        }
    }

    /// Bouncy when opening, a firmer spring when closing or shrinking.
    static func animation(for mode: IslandMode) -> Animation {
        switch mode {
        case .expanded: return .spring(response: 0.5, dampingFraction: 0.68)
        // Pops spring out fast with a small overshoot so they feel instant.
        case .activity: return .spring(response: 0.3, dampingFraction: 0.62)
        case .notification: return .spring(response: 0.34, dampingFraction: 0.66)
        case .hud, .cleaning: return .spring(response: 0.28, dampingFraction: 0.74)
        case .compact, .idle: return .spring(response: 0.42, dampingFraction: 0.84)
        }
    }

    private func shadowColor(mode: IslandMode, tint: Color?, glow: Bool) -> Color {
        switch mode {
        case .idle, .compact, .hud, .cleaning: return Color.clear
        case .activity, .notification: return Color.black.opacity(0.45)
        case .expanded:
            if glow, let tint { return tint.opacity(0.4) }
            return Color.black.opacity(0.45)
        }
    }

    @ViewBuilder
    private func content(mode: IslandMode, geometry: IslandGeometry, inset: CGFloat) -> some View {
        switch mode {
        case .idle:
            Color.clear.frame(width: 1, height: 1)
        case .compact:
            CompactView(nowPlaying: nowPlaying, timer: timer, battery: battery,
                        geometry: geometry, inset: inset, animate: model.canAnimate,
                        namespace: namespace)
                .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .top)))
        case .activity:
            if let activity = model.currentActivity {
                ActivityView(activity: activity, geometry: geometry, inset: inset,
                             size: model.size(for: .activity))
                    .id(activity.id)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.55, anchor: .top).combined(with: .opacity),
                        removal: .opacity.combined(with: .scale(scale: 0.92, anchor: .top))))
            }
        case .cleaning:
            CleaningIslandView(remaining: model.cleanRemaining ?? 0, geometry: geometry, inset: inset)
                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
        case .notification:
            if let item = model.notification {
                NotificationBannerView(item: item, model: model, geometry: geometry,
                                       inset: inset, size: model.size(for: .notification))
                    .id(item.id)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.6, anchor: .top).combined(with: .opacity),
                        removal: .opacity.combined(with: .scale(scale: 0.92, anchor: .top))))
            }
        case .hud:
            if let hud = model.hud {
                HUDView(hud: hud, geometry: geometry, inset: inset)
                    .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
            }
        case .expanded:
            ExpandedView(model: model, nowPlaying: nowPlaying, timer: timer, battery: battery,
                         clipboard: clipboard, controls: controls, quickApps: quickApps,
                         library: library, prefs: prefs, openSettings: openSettings, geometry: geometry, inset: inset, namespace: namespace)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
        }
    }
}

// MARK: - Compact

/// Live activity split around the notch, like the iPhone island:
/// artwork on the left, artwork-tinted bars (or a countdown) on the right.
@MainActor
struct CompactView: View {
    @ObservedObject var nowPlaying: NowPlayingService
    @ObservedObject var timer: TimerService
    @ObservedObject var battery: BatteryService
    let geometry: IslandGeometry
    let inset: CGFloat
    /// False when nobody can see the island; the bars then stop.
    let animate: Bool
    let namespace: Namespace.ID

    var body: some View {
        HStack(spacing: 0) {
            leading
                .frame(width: geometry.sideWidth, height: geometry.compactHeight)
            Color.clear
                .frame(width: geometry.centerGap, height: geometry.compactHeight)
            trailing
                .frame(width: geometry.sideWidth, height: geometry.compactHeight)
        }
        .padding(.horizontal, inset)
        .foregroundStyle(Color.white)
    }

    private var isPlaying: Bool { nowPlaying.info?.isPlaying == true }

    private var tint: NSColor {
        nowPlaying.tint ?? NSColor.white
    }

    @ViewBuilder
    private var leading: some View {
        if isPlaying {
            ArtworkView(image: nowPlaying.artwork, size: 22, cornerRadius: 6, key: nowPlaying.artworkKey)
                .matchedGeometryEffect(id: "artwork", in: namespace)
        } else if timer.state != .idle {
            Image(systemName: "timer")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.orange)
        } else if battery.status.hasBattery {
            BatteryGlyph(percent: battery.status.percent, charging: battery.status.isCharging, width: 22)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if timer.state != .idle {
            Text(Format.countdown(timer.remaining))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(timer.state == .paused ? Color.orange.opacity(0.55) : Color.orange)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        } else if isPlaying {
            WaveformView(isPlaying: animate, color: tint)
                .frame(width: 25, height: 18)
        } else if battery.status.hasBattery {
            Text("\(battery.status.percent)%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(battery.status.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

// MARK: - Notifications from other apps

@MainActor
struct NotificationBannerView: View {
    let item: IslandNotification
    let model: IslandModel
    let geometry: IslandGeometry
    let inset: CGFloat
    let size: CGSize

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: geometry.compactHeight - 4)
            HStack(spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(item.kind == .call ? "Incoming call" : item.appName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    if !item.body.isEmpty {
                        Text(item.body)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.8))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if item.kind == .call {
                    callButtons
                }
            }
            .padding(.horizontal, 18)
            .frame(maxHeight: .infinity)
        }
        .foregroundStyle(Color.white)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private var icon: some View {
        Group {
            if let image = item.icon {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: item.kind == .call ? "phone.fill" : "bell.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.15)))
            }
        }
        .frame(width: 40, height: 40)
    }

    private var callButtons: some View {
        HStack(spacing: 10) {
            Button {
                model.performNotificationAction(item.canAnswer ? .decline : .open)
            } label: {
                Image(systemName: item.canAnswer ? "phone.down.fill" : "arrow.up.forward.app.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(item.canAnswer ? Color.red : Color.white.opacity(0.2)))
            }
            .buttonStyle(PressableStyle())
            if item.canAnswer {
                Button {
                    model.performNotificationAction(.accept)
                } label: {
                    Image(systemName: "phone.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.green))
                }
                .buttonStyle(PressableStyle())
            }
        }
    }
}

// MARK: - Clean Keyboard countdown

@MainActor
struct CleaningIslandView: View {
    let remaining: Int
    let geometry: IslandGeometry
    let inset: CGFloat

    var body: some View {
        let side = geometry.sideWidth + 34
        HStack(spacing: 0) {
            Image(systemName: "keyboard")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.cyan)
                .frame(width: side, height: geometry.compactHeight)
            Color.clear.frame(width: geometry.centerGap, height: geometry.compactHeight)
            Text(Format.clock(TimeInterval(remaining)))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.white)
                .animation(.default, value: remaining)
                .frame(width: side, height: geometry.compactHeight)
        }
        .padding(.horizontal, inset)
    }
}

// MARK: - HUD

/// Volume / brightness indicator split around the notch: icon on the left,
/// level bar on the right. The bar and icon animate as the level changes.
@MainActor
struct HUDView: View {
    let hud: HUDState
    let geometry: IslandGeometry
    let inset: CGFloat

    var body: some View {
        let side = geometry.sideWidth + 34
        HStack(spacing: 0) {
            ZStack {
                Image(systemName: hud.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .id(hud.symbol)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            .frame(width: side, height: geometry.compactHeight)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: hud.symbol)

            Color.clear.frame(width: geometry.centerGap, height: geometry.compactHeight)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule()
                        .fill(hud.muted ? Color.white.opacity(0.35) : Color.white)
                        .frame(width: max(5, proxy.size.width * CGFloat(hud.level)))
                }
                .frame(height: 5)
                .frame(maxHeight: .infinity)
            }
            .frame(width: side - 22, height: geometry.compactHeight)
            .padding(.trailing, 22)
            .animation(.spring(response: 0.25, dampingFraction: 0.85), value: hud.level)
        }
        .padding(.horizontal, inset)
    }
}

// MARK: - Live activity pop

@MainActor
struct ActivityView: View {
    let activity: LiveActivity
    let geometry: IslandGeometry
    let inset: CGFloat
    let size: CGSize

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: geometry.hasNotch ? geometry.compactHeight : 4)
            HStack(spacing: 12) {
                ActivityIcon(activity: activity, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(activity.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, inset + 16)
            .frame(maxHeight: .infinity)
        }
        .foregroundStyle(Color.white)
        .frame(width: size.width, height: size.height, alignment: .top)
    }
}
