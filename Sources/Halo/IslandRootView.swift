import AppKit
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
    /// Used by the collapsed layer while dragging, so the artwork isn't
    /// matched twice (both layers are on screen during a drag).
    @Namespace private var dragNamespace

    var body: some View {
        let geometry = model.geometry
        let fromCircle = model.expandFromCircle != nil
        // The main island stays the compact pill while a panel grows out of a circle.
        let mode = fromCircle ? model.collapsedMode : model.mode
        let drag = fromCircle ? nil : model.dragProgress
        let size = model.displayedSize
        let radii = model.displayedRadii
        let shape = IslandShape(topRadius: radii.top, bottomRadius: radii.bottom, floating: !geometry.hasNotch)
        let tint = nowPlaying.tint.map { Color(nsColor: $0) }
        let showGlow = mode == .expanded && model.selectedTab == .media && nowPlaying.info != nil
        // Notifications glow in their app's colour (border, inner glow, shadow).
        let notificationGlow: Color? = (mode == .notification && prefs.notificationGlow)
            ? model.notification?.tint.map { Color(nsColor: $0) } : nil
        // Border and inner glow stay in the view tree (opacity 0 when off), so
        // they morph with the shape instead of appearing at the final size.
        let glowColor = Color(nsColor: model.lastNotificationTint)
        let glowOn: Double = notificationGlow != nil ? 1 : 0
        let glowStrength = prefs.notificationGlowIntensity
        let boost = model.notificationGlowBoost

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)
                    .opacity(drag != nil ? 1 : model.shapeOpacity(for: mode))
                if showGlow, let tint {
                    RadialGradient(colors: [tint.opacity(0.28), tint.opacity(0.0)],
                                   center: UnitPoint(x: 0.2, y: 0.55),
                                   startRadius: 4, endRadius: 280)
                        .transition(.opacity)
                }
                RadialGradient(colors: [glowColor.opacity(0.24 * glowStrength * (1 + Double(boost) * 0.6)),
                                        glowColor.opacity(0)],
                               center: UnitPoint(x: 0.12, y: 0.62),
                               startRadius: 4, endRadius: 300)
                    .opacity(glowOn)
                    .allowsHitTesting(false)
                // Two layers that keep their identity through a swipe: the
                // closed content fades out as the open content fades in,
                // inside the growing/shrinking shape. Without a swipe only
                // one of them exists, exactly as before.
                if mode != .expanded || drag != nil {
                    let collapsed = model.collapsedMode
                    content(mode: collapsed, geometry: geometry,
                            inset: model.contentInset(for: collapsed),
                            ns: drag != nil ? dragNamespace : namespace)
                        .opacity(Double(max(0, 1 - (drag ?? 0) * 2.2)))
                        .offset(x: model.nudge * 10)
                }
                if mode == .expanded || drag != nil {
                    content(mode: .expanded, geometry: geometry,
                            inset: model.contentInset(for: .expanded), ns: namespace)
                        .opacity(Double(min(1, max(0, ((drag ?? 1) - 0.12) / 0.6))))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
            .overlay {
                // The border fades out toward the top, where the island
                // meets the notch / screen edge.
                shape
                    .stroke(LinearGradient(colors: [glowColor.opacity(0.95), glowColor.opacity(0.6)],
                                           startPoint: .top, endPoint: .bottom),
                            lineWidth: 1.4 + boost * 0.9)
                    .opacity((0.35 + 0.65 * glowStrength) * glowOn)
                    .mask(LinearGradient(colors: [.clear, .white, .white],
                                         startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.5)))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .shadow(color: notificationGlow.map { $0.opacity((0.4 + 0.4 * Double(boost)) * glowStrength) }
                        ?? shadowColor(mode: drag != nil ? .expanded : mode, tint: tint, glow: showGlow),
                    radius: notificationGlow != nil ? 14 + 16 * boost : ((mode == .expanded || drag != nil) ? 22 : 12),
                    x: 0,
                    y: notificationGlow != nil ? 2 : ((mode == .expanded || drag != nil) ? 6 : 3))
            .onTapGesture {
                if mode == .notification {
                    // Taps on the card's empty space do nothing; its buttons act.
                    if !model.notificationExpanded { model.performNotificationAction(.open) }
                } else if mode != .expanded {
                    model.expand()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, geometry.topOffset)
        .frame(width: IslandGeometry.panelWidth, height: geometry.panelHeight, alignment: .top)
        .overlay(alignment: .top) {
            // Circles sit in this panel, which is flush with the top of the
            // screen. Screen frames use AppKit y (up from the bottom); SwiftUI
            // .position y grows down from the top. Using the AppKit y as-is
            // was putting the circles at the bottom of the transparent panel,
            // which looks like a floating icon in the middle of the screen.
            if model.dragProgress == nil, !model.isExpanded {
                let originX = geometry.centerX - IslandGeometry.panelWidth / 2
                let screenTop = geometry.screenFrame.maxY
                ForEach(model.satelliteFrames(), id: \.0.id) { pair in
                    if pair.0.id != model.focusedSatellite?.id {
                        SatelliteView(item: pair.0, highlighted: model.hoveredSatellite?.id == pair.0.id)
                            .position(x: pair.1.midX - originX,
                                      y: screenTop - pair.1.midY)
                            .onTapGesture { model.selectSatellite(pair.0) }
                    }
                }
            }
            if fromCircle {
                circleMorphPanel(geometry: geometry, namespace: namespace)
            }
        }
        .animation(fromCircle ? IslandModel.circleMorphAnimation : IslandRootView.animation(for: mode), value: mode)
        .animation(IslandModel.circleMorphAnimation, value: model.isExpanded)
        .animation(IslandModel.circleMorphAnimation, value: model.circleMorphProgress)
        .animation(.spring(response: 0.3, dampingFraction: 0.62), value: model.isHovering)
        .animation(.spring(response: 0.4, dampingFraction: 0.74), value: model.notificationExpanded)
        .animation(.spring(response: 0.22, dampingFraction: 0.55), value: model.nudge)
        .animation(.easeInOut(duration: 0.45), value: nowPlaying.artworkKey)
        .environment(\.colorScheme, .dark)
        .onExitCommand {
            model.collapse()
        }
    }

    /// A panel that spring-morphs out of (and back into) a standalone circle.
    /// The main compact pill is drawn separately and does not move.
    @ViewBuilder
    private func circleMorphPanel(geometry: IslandGeometry, namespace: Namespace.ID) -> some View {
        let progress = model.circleMorphProgress
        let size = model.circleMorphSize
        let radii = model.circleMorphRadii
        let shape = IslandShape(topRadius: radii.top, bottomRadius: radii.bottom, floating: true)
        let offset = model.islandOffset
        let inset = model.contentInset(for: .expanded)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            if progress < 0.55, let sat = model.focusedSatellite {
                Image(systemName: sat.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: sat.tint))
                    .frame(width: IslandModel.satelliteSize, height: IslandModel.satelliteSize)
                    .opacity(Double(max(0, 1 - progress * 2.2)))
                    .allowsHitTesting(false)
            }
            if progress > 0.12 {
                content(mode: .expanded, geometry: geometry, inset: inset, ns: namespace)
                    .opacity(Double(min(1, max(0, (progress - 0.12) / 0.6))))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipShape(shape)
        .contentShape(shape)
        .shadow(color: Color.black.opacity(0.45), radius: 12 + 10 * progress, x: 0, y: 3 + 3 * progress)
        .padding(.top, geometry.topOffset)
        .offset(x: offset.width, y: offset.height)
        .animation(IslandModel.circleMorphAnimation, value: model.isExpanded)
        .animation(IslandModel.circleMorphAnimation, value: progress)
    }

    /// Bouncy when opening, a firmer spring when closing or shrinking.
    static func animation(for mode: IslandMode) -> Animation {
        switch mode {
        case .expanded: return .spring(response: 0.5, dampingFraction: 0.68)
        // Pops spring out fast with a small overshoot so they feel instant.
        case .activity: return .spring(response: 0.3, dampingFraction: 0.62)
        // A soft morph out of the pill (less bounce than before).
        case .notification:
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .easeInOut(duration: 0.22) }
            return .spring(response: 0.42, dampingFraction: 0.76)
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
    private func content(mode: IslandMode, geometry: IslandGeometry, inset: CGFloat, ns: Namespace.ID) -> some View {
        switch mode {
        case .idle:
            Color.clear.frame(width: 1, height: 1)
        case .compact:
            if model.isPresenting, let n = model.slideNumber, let t = model.slideCount {
                PresentationCompactView(number: n, count: t, elapsed: model.slideElapsed,
                                        geometry: geometry, inset: inset,
                                        sideWidth: model.compactSideWidth)
                    .transition(.opacity)
            } else if let banner = model.contextBanner, nowPlaying.info?.isPlaying != true, timer.state == .idle {
                ContextCompactView(banner: banner, geometry: geometry, inset: inset)
                    .transition(.opacity)
            } else {
                CompactView(nowPlaying: nowPlaying, timer: timer, battery: battery,
                            geometry: geometry, inset: inset, animate: model.canAnimate,
                            namespace: ns, pillActivity: model.pillActivity)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .top)))
            }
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
                                       inset: inset, size: model.size(for: .notification),
                                       expanded: model.notificationExpanded)
                    .id(item.id)
                    .transition(.notificationContent)
            }
        case .hud:
            if let hud = model.hud {
                HUDView(hud: hud, geometry: geometry, inset: inset)
                    .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
            }
        case .expanded:
            ExpandedView(model: model, nowPlaying: nowPlaying, timer: timer, battery: battery,
                         clipboard: clipboard, controls: controls, quickApps: quickApps,
                         library: library, prefs: prefs, openSettings: openSettings, geometry: geometry, inset: inset, namespace: ns)
                .transition(model.expandFromCircle != nil ? .notificationContent
                            : .opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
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
    var pillActivity: IslandSatellite? = nil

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
            CompactTimerGlyph(isFocus: timer.isFocus, fraction: timer.fraction)
        } else if let item = pillActivity {
            CompactActivityGlyph(item: item)
        } else if battery.status.hasBattery {
            BatteryGlyph(percent: battery.status.percent, charging: battery.status.isCharging, width: 22)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        // When music is playing it owns the pill; a running timer splits out
        // into a satellite instead of replacing the waveform.
        if isPlaying {
            WaveformView(isPlaying: animate, color: tint)
                .frame(width: 25, height: 18)
        } else if timer.state != .idle {
            Text(Format.countdown(timer.remaining))
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(timer.state == .paused ? Color.white.opacity(0.45) : Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        } else if let item = pillActivity {
            Text(item.subtitle.isEmpty ? item.title : item.subtitle)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        } else if battery.status.hasBattery {
            Text("\(battery.status.percent)%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(battery.status.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

/// Flat 18 pt countdown glyph used inside the compact pill (no glow).
private struct CompactTimerGlyph: View {
    let isFocus: Bool
    let fraction: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(IslandAccent.focus.opacity(0.28), lineWidth: 1)
            Circle()
                .trim(from: 0, to: max(0.03, min(1, fraction)))
                .stroke(IslandAccent.focus, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: isFocus ? "moon.fill" : "timer")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(IslandAccent.focus)
        }
        .frame(width: 18, height: 18)
    }
}

private struct CompactActivityGlyph: View {
    let item: IslandSatellite

    var body: some View {
        let color = Color(nsColor: item.tint)
        ZStack {
            Circle()
                .stroke(color.opacity(0.28), lineWidth: 1)
            if let progress = item.progress {
                Circle()
                    .trim(from: 0, to: max(0.03, min(1, progress)))
                    .stroke(color, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: item.symbol)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: 18, height: 18)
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
    var expanded = false

    var body: some View {
        Group {
            if expanded {
                NotificationCardView(item: item, model: model, geometry: geometry, size: size)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            } else {
                banner
                    .transition(.opacity)
            }
        }
    }

    private var banner: some View {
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

// MARK: - Pulled-down notification card

/// The interactive card you get by swiping down on a notification: the whole
/// message, an inline reply for Messages, and Open / Dismiss (Accept / Decline
/// for calls). Auto-dismiss is paused while it's open.
@MainActor
struct NotificationCardView: View {
    let item: IslandNotification
    let model: IslandModel
    let geometry: IslandGeometry
    let size: CGSize
    @StateObject private var reply = ReplyDraft()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.frame(height: geometry.compactHeight - 6)
            header
            ScrollView(.vertical, showsIndicators: false) {
                Text(item.body.isEmpty ? " " : item.body)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: .infinity)
            if item.canReply {
                replyRow
            }
            actions
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .foregroundStyle(Color.white)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Group {
                if let image = item.icon {
                    Image(nsImage: image).resizable().interpolation(.high)
                } else {
                    Image(systemName: item.kind == .call ? "phone.fill" : "bell.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.15)))
                }
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(item.kind == .call ? "Incoming call" : item.appName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                model.collapseNotificationCard()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(PressableStyle())
            .help("Close (Esc or swipe up)")
        }
    }

    private var replyRow: some View {
        HStack(spacing: 8) {
            ReplyField(placeholder: "Reply to \(item.title)…",
                       draft: reply,
                       onTyping: { typing in
                           if model.isTypingReply != typing { model.isTypingReply = typing }
                       },
                       onSubmit: send,
                       onCancel: { model.collapseNotificationCard() })
                .frame(height: 22)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                     ? Color.white.opacity(0.3) : Color.blue)
            }
            .buttonStyle(PressableStyle())
            .disabled(reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(0.1)))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if item.kind == .call && item.canAnswer {
                pill("Decline", "phone.down.fill", Color.red) { model.performNotificationAction(.decline) }
                pill("Accept", "phone.fill", Color.green) { model.performNotificationAction(.accept) }
            }
            pill("Open", "arrow.up.forward.app", Color.white.opacity(0.16)) {
                model.performNotificationAction(.open)
            }
            pill("Dismiss", "xmark", Color.white.opacity(0.16)) {
                model.performNotificationAction(.dismiss)
            }
            Spacer(minLength: 0)
        }
    }

    private func pill(_ title: String, _ symbol: String, _ fill: Color,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(Capsule().fill(fill))
        }
        .buttonStyle(PressableStyle())
    }

    private func send() {
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        reply.text = ""
        model.isTypingReply = false
        model.performNotificationAction(.reply(text))
    }
}

/// Holds the reply text (an object so the NSTextField and SwiftUI share it).
@MainActor
final class ReplyDraft: ObservableObject {
    @Published var text = ""
}

/// A plain AppKit text field: Return sends, Esc closes, and it takes focus as
/// soon as the card opens (the island panel becomes key without activating
/// the app, so the app you were in stays frontmost).
struct ReplyField: NSViewRepresentable {
    let placeholder: String
    let draft: ReplyDraft
    var onTyping: (Bool) -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .white
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.4),
                         .font: NSFont.systemFont(ofSize: 13)])
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingHead
        field.delegate = context.coordinator
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeKey()
            window.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != draft.text { field.stringValue = draft.text }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ReplyField
        init(_ parent: ReplyField) { self.parent = parent }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onTyping(true)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.draft.text = field.stringValue
            parent.onTyping(true)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.draft.text = control.stringValue
                parent.onSubmit()
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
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
                    if !activity.subtitle.isEmpty {
                        Text(activity.subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.6))
                            .lineLimit(1)
                    }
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


/// Compact island for a frontmost-app context (slides, a call, a download).
struct ContextCompactView: View {
    let banner: ContextBanner
    let geometry: IslandGeometry
    let inset: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: banner.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(nsColor: banner.tint))
                .frame(width: geometry.sideWidth, height: geometry.compactHeight)
            Color.clear.frame(width: geometry.centerGap, height: geometry.compactHeight)
            VStack(spacing: 1) {
                Text(banner.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                if !banner.subtitle.isEmpty {
                    Text(banner.subtitle)
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            .frame(width: geometry.sideWidth, height: geometry.compactHeight)
        }
        .padding(.horizontal, inset)
        .foregroundStyle(Color.white)
    }
}


/// Slideshow compact island: "Slide 3/12" on the left, elapsed time on the right.
struct PresentationCompactView: View {
    let number: Int
    let count: Int
    let elapsed: TimeInterval
    let geometry: IslandGeometry
    let inset: CGFloat
    let sideWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Text("Slide \(number)/\(count)")
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .frame(width: sideWidth, height: geometry.compactHeight)
            Color.clear.frame(width: geometry.centerGap, height: geometry.compactHeight)
            Text(Format.clock(elapsed))
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .frame(width: sideWidth, height: geometry.compactHeight)
        }
        .padding(.horizontal, inset)
    }
}
