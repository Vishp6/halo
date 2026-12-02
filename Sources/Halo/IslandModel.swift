import AppKit
import SwiftUI

/// Apple Focus purple (Control Centre moon / systemIndigo #5E5CE6), slightly
/// darkened so it stays crisp on a black pill without washing the island.
enum IslandAccent {
    static let focus = Color(red: 88 / 255, green: 86 / 255, blue: 214 / 255) // #5856D6
    static let focusNS = NSColor(srgbRed: 88 / 255, green: 86 / 255, blue: 214 / 255, alpha: 1)
}

enum IslandMode: Equatable {
    /// Nothing going on: the shape is exactly the notch, so it's invisible.
    case idle
    /// Live content split around the notch (music, timer, low battery).
    case compact
    /// A short pop (timer done, charger, new song).
    case activity
    /// Volume / brightness level around the notch.
    case hud
    /// A banner from another app (message, call, other notification).
    case notification
    /// Clean Keyboard countdown.
    case cleaning
    case expanded
}

enum HUDKind: Equatable {
    case volume
    case brightness
    case keyboard
}

struct HUDState: Equatable {
    var kind: HUDKind
    var level: Double
    var muted: Bool

    var symbol: String {
        switch kind {
        case .volume:
            if muted || level <= 0.001 { return "speaker.slash.fill" }
            if level < 0.34 { return "speaker.wave.1.fill" }
            if level < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .keyboard:
            return "keyboard.fill"
        }
    }
}

enum IslandTab: String, CaseIterable, Identifiable {
    case context, activity, media, library, timer, apps, clipboard, controls, battery, recent, settings

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .context: return "rectangle.on.rectangle"
        case .activity: return "circle"
        case .media: return "music.note"
        case .library: return "music.note.list"
        case .timer: return "timer"
        case .apps: return "square.grid.2x2.fill"
        case .clipboard: return "doc.on.clipboard"
        case .controls: return "slider.horizontal.3"
        case .battery: return "bolt.fill"
        case .recent: return "bell.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var title: String {
        switch self {
        case .context: return "Now"
        case .activity: return "Activity"
        case .media: return "Now Playing"
        case .library: return "Library"
        case .timer: return "Timer"
        case .apps: return "Quick Apps"
        case .clipboard: return "Clipboard"
        case .controls: return "Controls"
        case .battery: return "Battery"
        case .recent: return "Recent"
        case .settings: return "Settings"
        }
    }
}

/// A short "live activity" pop (timer done, charger plugged in, new song...).
/// These are the app's own events, not other apps' notifications.
enum IslandNotificationKind: Equatable {
    case message
    case call
    case app
}

enum IslandNotificationAction: Equatable {
    case open
    case accept
    case decline
    case dismiss
    /// Send this text as a reply (Messages).
    case reply(String)
}

/// A notification from another app, read from the system banner.
struct IslandNotification: Identifiable {
    let id = UUID()
    var kind: IslandNotificationKind
    var appName: String
    var bundleID: String?
    var title: String
    var body: String
    var icon: NSImage?
    var canAnswer = false
    var date = Date()
    /// Messages: the chat id or handle to reply to (from the usernoted DB).
    var replyTarget: String?
    /// Where the item came from ("db" or "ax"), for the log.
    var source = "ax"
    /// Glow colour (set when it's shown).
    var tint: NSColor?

    /// True for Messages, or any app whose banner exposed a Reply action.
    var canReply = false
}

struct LiveActivity: Identifiable {
    let id = UUID()
    var symbol: String
    var tint: Color
    var title: String
    var subtitle: String
    var artwork: NSImage? = nil
    var date = Date()
}

/// Where the island goes on screen. Measured from the notch when there is one.
struct IslandGeometry: Equatable {
    var hasNotch: Bool
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var screenFrame: CGRect
    var centerX: CGFloat

    /// The panel is a fixed, mostly transparent canvas; the pill is drawn inside it.
    static let panelWidth: CGFloat = 820

    var compactHeight: CGFloat { hasNotch ? notchHeight : 28 }
    /// Gap between the top of the screen and the pill (0 = glued to the notch).
    var topOffset: CGFloat { hasNotch ? 0 : 4 }
    /// Empty middle of the compact pill (the notch itself on notched screens).
    var centerGap: CGFloat { hasNotch ? notchWidth : 56 }
    var sideWidth: CGFloat { hasNotch ? 44 : 40 }
    var panelHeight: CGFloat { compactHeight + topOffset + 240 }

    @MainActor
    static func current() -> IslandGeometry {
        let screens = NSScreen.screens
        // Prefer the built-in notched display; otherwise the main screen.
        let notched = screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = notched ?? NSScreen.main ?? screens.first else {
            return IslandGeometry(hasNotch: false, notchWidth: 0, notchHeight: 0,
                                  screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), centerX: 720)
        }
        let frame = screen.frame
        let topInset = screen.safeAreaInsets.top
        if topInset > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let notchWidth = frame.width - left.width - right.width
            if notchWidth > 40 && notchWidth < 600 {
                return IslandGeometry(hasNotch: true,
                                      notchWidth: notchWidth,
                                      notchHeight: topInset,
                                      screenFrame: frame,
                                      centerX: frame.minX + left.width + notchWidth / 2)
            }
        }
        return IslandGeometry(hasNotch: false, notchWidth: 0, notchHeight: 0,
                              screenFrame: frame, centerX: frame.midX)
    }
}

struct ContextBanner: Equatable {
    var symbol: String
    var title: String
    var subtitle: String
    var tint: NSColor = .white
}

@MainActor
final class IslandModel: ObservableObject {
    @Published var geometry: IslandGeometry
    @Published var isExpanded = false
    @Published var isHovering = false
    @Published var isVisible: Bool {
        didSet { UserDefaults.standard.set(isVisible, forKey: IslandModel.visibleKey) }
    }
    @Published var selectedTab: IslandTab = .media
    /// False while the island is hidden, covered, the display is off, the
    /// screen is locked or the Mac is asleep. Animations only run when true.
    @Published var canAnimate = true
    /// True when there's something to show in compact form (music playing,
    /// timer active, low battery). Otherwise the island hides in the notch.
    @Published var hasLiveContent = false
    @Published private(set) var hud: HUDState?
    @Published private(set) var notification: IslandNotification?
    /// True after pulling the notification down into an interactive card.
    @Published private(set) var notificationExpanded = false
    /// True while the reply field has focus or text in it.
    @Published var isTypingReply = false
    /// Seconds left in Clean Keyboard mode, or nil when it's off.
    @Published var cleanRemaining: Int?
    /// Starts Clean Keyboard (set by AppDelegate).
    var onCleanKeyboard: (() -> Void)?
    /// Set by NotificationMonitor: open the app / answer / decline.
    var onNotificationAction: ((IslandNotification, IslandNotificationAction) -> Void)?
    private var notificationTask: Task<Void, Never>?
    /// -1 / +1 for a moment after a swipe, to nudge the content sideways.
    @Published private(set) var nudge: CGFloat = 0
    @Published var quickAppsEnabled = true {
        didSet {
            if !visibleTabs.contains(selectedTab) { selectedTab = visibleTabs.first ?? .settings }
        }
    }

    /// Tabs turned off in Settings (the Settings tab itself is always there).
    @Published var hiddenTabs: Set<IslandTab> = [] {
        didSet {
            if !visibleTabs.contains(selectedTab) { selectedTab = visibleTabs.first ?? .settings }
        }
    }
    @Published var cleanKeyboardEnabled = true
    /// 0 (closed) ... 1 (open) while a two-finger swipe is dragging the
    /// island; nil otherwise. The island's size, corners and content follow it.
    @Published private(set) var dragProgress: CGFloat?
    /// 1 right as a notification arrives, easing to 0 (its glow pulse).
    @Published private(set) var notificationGlowBoost: CGFloat = 0
    /// The last notification's glow colour (kept so the border can fade out
    /// while the shape shrinks back, instead of vanishing).
    @Published private(set) var lastNotificationTint: NSColor = .systemGreen
    @Published var headerBattery = true

    var visibleTabs: [IslandTab] {
        IslandTab.allCases.filter { tab in
            if tab == .context { return isPresenting || contextKind == .call || contextBanner != nil && contextKind != .music }
            if tab == .activity { return focusedSatellite != nil }
            return tab == .settings || (!hiddenTabs.contains(tab) && (tab != .apps || quickAppsEnabled))
        }
    }
    @Published private(set) var currentActivity: LiveActivity?
    @Published private(set) var recent: [LiveActivity] = []
    /// Standalone circles beside the notch. Only used when the compact
    /// island is already showing a different activity.
    @Published var satellites: [IslandSatellite] = []
    /// When a lone activity (a download, privacy indicator, calendar event…)
    /// occupies the compact pill instead of a circle.
    @Published var pillActivity: IslandSatellite? = nil
    /// The satellite (or pill activity) whose own panel is showing.
    @Published var focusedSatellite: IslandSatellite? = nil
    /// The circle currently under the pointer, if any.
    @Published var hoveredSatellite: IslandSatellite? = nil
    /// Screen rect of the circle a panel is morphing from or back into.
    /// Nil means the expanded panel morphs from the main pill, as usual.
    @Published var expandFromCircle: CGRect? = nil
    /// Cancels the delayed cleanup that drops expandFromCircle after a close.
    private var morphCleanupTask: Task<Void, Never>?
    /// Frontmost-app context (slides, a call, a download…) shown in the compact island.
    @Published var contextBanner: ContextBanner?
    @Published var contextKind: ContextService.Kind?
    @Published var isPresenting = false
    @Published var slideNumber: Int?
    @Published var slideCount: Int?
    @Published var slideElapsed: TimeInterval = 0
    var onSlidePrevious: (() -> Void)?
    var onSlideNext: (() -> Void)?
    var onEndShow: (() -> Void)?
    var onResetSlideTimer: (() -> Void)?

    /// Wider compact sides so "Slide 12/12" and "12:04" don't truncate.
    var compactSideWidth: CGFloat { geometry.sideWidth + (isPresenting ? 32 : 0) }

    /// Supplied by the app delegate: which tab to open on expand.
    var preferredTab: (@MainActor () -> IslandTab)?

    private static let visibleKey = "islandVisible"
    private static let maxRecent = 12
    private var dismissTask: Task<Void, Never>?
    private var hudTask: Task<Void, Never>?
    private var nudgeTask: Task<Void, Never>?

    init() {
        geometry = IslandGeometry.current()
        let defaults = UserDefaults.standard
        if defaults.object(forKey: IslandModel.visibleKey) == nil {
            isVisible = true
        } else {
            isVisible = defaults.bool(forKey: IslandModel.visibleKey)
        }
    }

    /// What the island shows when it isn't expanded (the other end of a drag).
    var collapsedMode: IslandMode {
        if cleanRemaining != nil { return .cleaning }
        if notification != nil { return .notification }
        if hud != nil { return .hud }
        if currentActivity != nil { return .activity }
        return hasLiveContent ? .compact : .idle
    }

    var mode: IslandMode {
        if cleanRemaining != nil { return .cleaning }
        if isExpanded { return .expanded }
        if notification != nil { return .notification }
        if hud != nil { return .hud }
        if currentActivity != nil { return .activity }
        return hasLiveContent ? .compact : .idle
    }

    // MARK: Layout

    /// Horizontal inset that keeps content inside the pill's curved walls.
    func contentInset(for mode: IslandMode) -> CGFloat {
        if geometry.hasNotch { return radii(for: mode).top }
        return (mode == .compact || mode == .idle || mode == .hud || mode == .cleaning) ? 6 : 14
    }

    func radii(for mode: IslandMode) -> (top: CGFloat, bottom: CGFloat) {
        let hover = isHovering
        if geometry.hasNotch {
            switch mode {
            case .idle: return hover ? (6, 12) : (4, 9)
            case .compact: return hover ? (8, 13) : (6, 11)
            case .hud, .cleaning: return (8, 13)
            case .activity, .notification: return (12, 24)
            case .expanded: return (14, 32)
            }
        }
        switch mode {
        case .idle, .compact, .hud, .cleaning:
            return (0, size(for: mode).height / 2)
        case .activity, .notification: return (0, 26)
        case .expanded: return (0, 32)
        }
    }

    /// Fill opacity of the black shape. Only an idle pill on a screen
    /// without a notch fades out (on notched screens it hides in the notch).
    func shapeOpacity(for mode: IslandMode) -> Double {
        if mode == .idle && !geometry.hasNotch && !isHovering { return 0 }
        return 1
    }

    func size(for mode: IslandMode) -> CGSize {
        let g = geometry
        let hover = isHovering
        let compactWidth = g.centerGap + 2 * compactSideWidth + 2 * (g.hasNotch ? 6 : 6)
        switch mode {
        case .idle:
            if g.hasNotch {
                return hover
                    ? CGSize(width: g.notchWidth + 28, height: g.notchHeight + 6)
                    : CGSize(width: g.notchWidth, height: g.notchHeight)
            }
            return hover ? CGSize(width: 170, height: 26) : CGSize(width: 150, height: 22)
        case .compact:
            return hover
                ? CGSize(width: compactWidth + 14, height: g.compactHeight + 4)
                : CGSize(width: compactWidth, height: g.compactHeight)
        case .hud, .cleaning:
            return CGSize(width: g.centerGap + 2 * (g.sideWidth + 34) + 2 * contentInset(for: .hud),
                          height: g.compactHeight + 2)
        case .activity:
            return CGSize(width: max(compactWidth + 40, 380), height: g.compactHeight + 58)
        case .notification:
            if notificationExpanded {
                let tall = notification?.canReply == true ? 190.0 : 168.0
                return CGSize(width: max(compactWidth + 80, 460), height: g.compactHeight + tall)
            }
            let tall = notification?.kind == .call ? 84.0 : 74.0
            return CGSize(width: max(compactWidth + 60, 420), height: g.compactHeight + tall)
        case .expanded:
            return CGSize(width: max(compactWidth + 80, 540), height: g.compactHeight + 186)
        }
    }

    // MARK: Interactive swipe

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    /// The size on screen right now: the mode's size, or in between while dragging.
    /// When a panel is morphing from a circle, the main island stays the compact pill.
    var displayedSize: CGSize {
        if expandFromCircle != nil {
            return size(for: hasLiveContent ? .compact : collapsedMode)
        }
        guard let p = dragProgress else { return size(for: mode) }
        let a = size(for: collapsedMode), b = size(for: .expanded)
        return CGSize(width: IslandModel.lerp(a.width, b.width, p), height: IslandModel.lerp(a.height, b.height, p))
    }

    var displayedRadii: (top: CGFloat, bottom: CGFloat) {
        if expandFromCircle != nil {
            return radii(for: hasLiveContent ? .compact : collapsedMode)
        }
        guard let p = dragProgress else { return radii(for: mode) }
        let a = radii(for: collapsedMode), b = radii(for: .expanded)
        return (IslandModel.lerp(a.top, b.top, p), IslandModel.lerp(a.bottom, b.bottom, p))
    }

    /// 0 = still the 22 pt circle, 1 = fully expanded panel.
    var circleMorphProgress: CGFloat {
        if expandFromCircle == nil { return isExpanded ? 1 : 0 }
        if let p = dragProgress { return p }
        return isExpanded ? 1 : 0
    }

    /// Size of the panel that grows out of (or shrinks back into) a circle.
    var circleMorphSize: CGSize {
        let circle = CGSize(width: IslandModel.satelliteSize, height: IslandModel.satelliteSize)
        let open = size(for: .expanded)
        let p = circleMorphProgress
        return CGSize(width: IslandModel.lerp(circle.width, open.width, p),
                      height: IslandModel.lerp(circle.height, open.height, p))
    }

    var circleMorphRadii: (top: CGFloat, bottom: CGFloat) {
        let r = IslandModel.satelliteSize / 2
        let open = radii(for: .expanded)
        let p = circleMorphProgress
        return (IslandModel.lerp(r, open.top, p), IslandModel.lerp(r, open.bottom, p))
    }

    /// Offset of the morphing panel from the top-center of the island canvas.
    /// At progress 0 the panel is centered on the source circle; at 1 it sits
    /// in the usual expanded position (centered on the notch).
    var islandOffset: CGSize {
        guard let rect = expandFromCircle else { return .zero }
        let p = circleMorphProgress
        let dx = rect.midX - geometry.centerX
        let dy = (geometry.compactHeight - IslandModel.satelliteSize) / 2
        return CGSize(width: dx * (1 - p), height: dy * (1 - p))
    }

    /// Screen rect of the panel that's morphing from a circle (for hit testing).
    func circleMorphScreenRect() -> CGRect? {
        guard expandFromCircle != nil else { return nil }
        let s = circleMorphSize
        let off = islandOffset
        return CGRect(x: geometry.centerX + off.width - s.width / 2,
                      y: geometry.screenFrame.maxY - geometry.topOffset - off.height - s.height,
                      width: s.width, height: s.height)
    }

    /// Same spring as a notification pop-out. Reduce Motion falls back to a fade.
    static var circleMorphAnimation: Animation {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return .easeInOut(duration: 0.22)
        }
        return .spring(response: 0.42, dampingFraction: 0.76)
    }

    /// A vertical two-finger swipe started on the island.
    func beginDrag() {
        guard cleanRemaining == nil, dragProgress == nil else { return }
        if !isExpanded {
            if let tab = preferredTab?() { selectedTab = tab }
            if !visibleTabs.contains(selectedTab) { selectedTab = visibleTabs.first ?? .settings }
        }
        dragProgress = isExpanded ? 1 : 0
    }

    /// Follows the fingers (no animation: it tracks every scroll event).
    func updateDrag(_ progress: CGFloat) {
        guard dragProgress != nil else { return }
        let clamped = min(1, max(0, progress))
        if dragProgress != clamped { dragProgress = clamped }
    }

    /// Fingers lifted: snap open or closed by position and speed
    /// (velocity in progress units per second, positive = opening).
    func endDrag(velocity: CGFloat) {
        guard let p = dragProgress else { return }
        let open: Bool
        if velocity > 2.5 { open = true } else if velocity < -2.5 { open = false } else { open = p >= 0.5 }
        withAnimation(.spring(response: 0.42, dampingFraction: open ? 0.74 : 0.86)) {
            dragProgress = nil
            if open {
                if !isExpanded { expand() }
            } else if isExpanded {
                collapse()
            }
        }
    }

    /// The pill's current rectangle in screen coordinates (used for hit testing).
    func pillScreenRect() -> CGRect {
        let g = geometry
        let s = displayedSize
        return CGRect(x: g.centerX - s.width / 2,
                      y: g.screenFrame.maxY - g.topOffset - s.height,
                      width: s.width,
                      height: s.height)
    }

    // MARK: State changes

    func toggleExpanded() {
        if isExpanded { collapse() } else { expand() }
    }

    func expand(tab: IslandTab? = nil, satellite: IslandSatellite? = nil) {
        guard cleanRemaining == nil else { return }
        morphCleanupTask?.cancel()
        if let satellite {
            if expandFromCircle == nil,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               let rect = satelliteFrames().first(where: { $0.0.id == satellite.id })?.1 {
                expandFromCircle = rect
            }
        } else {
            expandFromCircle = nil
        }
        if let tab {
            selectedTab = tab
            focusedSatellite = satellite
        } else if let preferred = preferredTab?() {
            selectedTab = preferred
            focusedSatellite = preferred == .activity ? pillActivity : nil
        }
        if !visibleTabs.contains(selectedTab) { selectedTab = visibleTabs.first ?? .settings }
        dismissTask?.cancel()
        hudTask?.cancel()
        hud = nil
        notificationTask?.cancel()
        notification = nil
        notificationExpanded = false
        isTypingReply = false
        currentActivity = nil
        isExpanded = true
    }

    func collapse() {
        if !isExpanded, notification != nil {
            // Esc / swipe up on a notification: close the card, then the banner.
            if notificationExpanded { collapseNotificationCard() } else { dismissNotification() }
            return
        }
        guard isExpanded else { return }
        isExpanded = false
        finishCircleMorphAfterClose()
    }

    /// After the shrink-back animation, drop the circle origin so the main
    /// island is just the pill again and the static circle can reappear.
    private func finishCircleMorphAfterClose() {
        morphCleanupTask?.cancel()
        guard expandFromCircle != nil else {
            focusedSatellite = nil
            return
        }
        morphCleanupTask = Task { @MainActor [weak self] in
            let ns: UInt64 = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                ? 220_000_000 : 500_000_000
            try? await Task.sleep(nanoseconds: ns)
            guard let self, !Task.isCancelled, !self.isExpanded else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.expandFromCircle = nil
                self.focusedSatellite = nil
            }
        }
    }

    func post(_ activity: LiveActivity, showPop: Bool = true, duration: TimeInterval = 3.5) {
        recent.insert(activity, at: 0)
        if recent.count > IslandModel.maxRecent {
            recent.removeLast(recent.count - IslandModel.maxRecent)
        }
        guard showPop else { return }
        // Don't interrupt the expanded view; the event is still in "Recent".
        guard !isExpanded, isVisible else { return }
        currentActivity = activity
        let id = activity.id
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            let ns = UInt64(max(0.4, duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            self?.dismissActivity(id)
        }
    }

    /// Shows the volume/brightness level for about 1.5 s (restarted by each change).
    func showHUD(_ kind: HUDKind, level: Double, muted: Bool = false) {
        guard isVisible, !isExpanded else { return }
        let state = HUDState(kind: kind, level: min(1, max(0, level)), muted: muted)
        if hud?.kind != kind {
            let name: String
            switch kind {
            case .volume: name = "volume"
            case .brightness: name = "brightness"
            case .keyboard: name = "keyboard"
            }
            AppLog.write("HUD \(name) \(Int((state.level * 100).rounded()))%")
        }
        if hud != state { hud = state }
        hudTask?.cancel()
        hudTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.hud = nil
        }
    }

    func bumpNudge(_ direction: CGFloat) {
        nudge = direction
        nudgeTask?.cancel()
        nudgeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            self?.nudge = 0
        }
    }

    /// Pops a notification from another app. Stays ~5 s (calls ~25 s), and
    /// longer while the pointer is over it.
    /// When true, app and message pop-outs are held back (Focus session).
    /// Calls still come through.
    @Published var notificationsMuted = false

    func showNotification(_ item: IslandNotification) {
        guard isVisible, cleanRemaining == nil else { return }
        // Don't replace a card someone is reading or typing into.
        if notificationExpanded || isTypingReply { return }
        if notificationsMuted, item.kind != .call {
            AppLog.write("notifications: held back (Focus) \(item.appName)")
            post(LiveActivity(symbol: item.kind == .message ? "message.fill" : "bell.fill",
                              tint: .orange, title: item.title,
                              subtitle: item.body.isEmpty ? item.appName : item.body,
                              artwork: item.icon), showPop: false)
            return
        }
        // A pop-out replaces the open panel (the Dynamic Island behaviour).
        if isExpanded { isExpanded = false }
        var item = item
        if item.tint == nil { item.tint = NotificationTint.color(for: item) }
        if let tint = item.tint { lastNotificationTint = tint }
        notification = item
        notificationExpanded = false
        hud = nil
        scheduleNotificationDismiss()
        // Arrival pulse: the glow starts bright and settles.
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            notificationGlowBoost = 1
            let id = item.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.notification?.id == id else { return }
                    withAnimation(.easeOut(duration: 1.4)) { self.notificationGlowBoost = 0 }
                }
            }
        } else {
            notificationGlowBoost = 0
        }
    }

    /// Auto-dismiss after ~5 s (calls ~25 s). Paused while hovering, while the
    /// card is pulled down, and while typing a reply.
    private func scheduleNotificationDismiss() {
        guard let item = notification else { return }
        let id = item.id
        let seconds: UInt64 = item.kind == .call ? 25 : 5
        notificationTask?.cancel()
        notificationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            while let self, !Task.isCancelled,
                  self.isHovering || self.notificationExpanded || self.isTypingReply {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, self?.notification?.id == id else { return }
            self?.dismissNotification()
        }
    }

    /// The database row for a notification shown from its banner arrived:
    /// keep its chat id so replies can go straight to Messages.
    func updateNotificationTitle(_ title: String, for id: UUID) {
        guard notification?.id == id, notification?.title != title, !title.isEmpty else { return }
        notification?.title = title
    }

    func setReplyTarget(_ target: String, for id: UUID) {
        guard notification?.id == id else { return }
        notification?.replyTarget = target
    }

    /// Swipe down on a notification: open it into the interactive card.
    func expandNotificationCard() {
        guard notification != nil, !notificationExpanded else { return }
        notificationExpanded = true
        AppLog.write("Notification card expanded")
    }

    /// Swipe up / Esc on the card: back to the small banner, which then times out.
    func collapseNotificationCard() {
        guard notificationExpanded else { return }
        notificationExpanded = false
        isTypingReply = false
        scheduleNotificationDismiss()
    }

    func dismissNotification() {
        notificationTask?.cancel()
        notification = nil
        notificationExpanded = false
        isTypingReply = false
    }

    func performNotificationAction(_ action: IslandNotificationAction) {
        guard let item = notification else { return }
        dismissNotification()
        if action == .dismiss {
            onNotificationAction?(item, .dismiss)
            return
        }
        onNotificationAction?(item, action)
    }

    func clearRecent() {
        recent.removeAll()
    }

    private func dismissActivity(_ id: UUID) {
        if currentActivity?.id == id { currentActivity = nil }
    }
}
