import AppKit
import SwiftUI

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
        }
    }
}

enum IslandTab: String, CaseIterable, Identifiable {
    case media, library, timer, apps, clipboard, controls, battery, recent, settings

    var id: String { rawValue }

    var symbol: String {
        switch self {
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

enum IslandNotificationAction {
    case open
    case accept
    case decline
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
    static let panelWidth: CGFloat = 640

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

    var visibleTabs: [IslandTab] {
        IslandTab.allCases.filter { tab in
            tab == .settings || (!hiddenTabs.contains(tab) && (tab != .apps || quickAppsEnabled))
        }
    }
    @Published private(set) var currentActivity: LiveActivity?
    @Published private(set) var recent: [LiveActivity] = []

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
        let compactWidth = g.centerGap + 2 * g.sideWidth + 2 * (g.hasNotch ? 6 : 6)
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
            let tall = notification?.kind == .call ? 84.0 : 74.0
            return CGSize(width: max(compactWidth + 60, 420), height: g.compactHeight + tall)
        case .expanded:
            return CGSize(width: max(compactWidth + 80, 540), height: g.compactHeight + 186)
        }
    }

    /// The pill's current rectangle in screen coordinates (used for hit testing).
    func pillScreenRect() -> CGRect {
        let g = geometry
        let s = size(for: mode)
        return CGRect(x: g.centerX - s.width / 2,
                      y: g.screenFrame.maxY - g.topOffset - s.height,
                      width: s.width,
                      height: s.height)
    }

    // MARK: State changes

    func toggleExpanded() {
        if isExpanded { collapse() } else { expand() }
    }

    func expand() {
        guard cleanRemaining == nil else { return }
        if let tab = preferredTab?() { selectedTab = tab }
        if !visibleTabs.contains(selectedTab) { selectedTab = visibleTabs.first ?? .settings }
        dismissTask?.cancel()
        hudTask?.cancel()
        hud = nil
        notificationTask?.cancel()
        notification = nil
        currentActivity = nil
        isExpanded = true
    }

    func collapse() {
        guard isExpanded else { return }
        isExpanded = false
    }

    func post(_ activity: LiveActivity, showPop: Bool = true) {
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
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            self?.dismissActivity(id)
        }
    }

    /// Shows the volume/brightness level for about 1.5 s (restarted by each change).
    func showHUD(_ kind: HUDKind, level: Double, muted: Bool = false) {
        guard isVisible, !isExpanded else { return }
        let state = HUDState(kind: kind, level: min(1, max(0, level)), muted: muted)
        if hud?.kind != kind {
            AppLog.write("HUD \(kind == .volume ? "volume" : "brightness") \(Int((state.level * 100).rounded()))%")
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

    /// Pops a notification from another app. Stays ~4 s (calls ~25 s), and
    /// longer while the pointer is over it.
    func showNotification(_ item: IslandNotification) {
        guard isVisible, !isExpanded, cleanRemaining == nil else { return }
        notification = item
        hud = nil
        let id = item.id
        let seconds: UInt64 = item.kind == .call ? 25 : 4
        notificationTask?.cancel()
        notificationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            while let self, !Task.isCancelled, self.isHovering {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, self?.notification?.id == id else { return }
            self?.notification = nil
        }
    }

    func dismissNotification() {
        notificationTask?.cancel()
        notification = nil
    }

    func performNotificationAction(_ action: IslandNotificationAction) {
        guard let item = notification else { return }
        dismissNotification()
        onNotificationAction?(item, action)
    }

    func clearRecent() {
        recent.removeAll()
    }

    private func dismissActivity(_ id: UUID) {
        if currentActivity?.id == id { currentActivity = nil }
    }
}
