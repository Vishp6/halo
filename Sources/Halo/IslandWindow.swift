import AppKit
import SwiftUI
import Combine

/// Borderless, non-activating panel that floats above the menu bar, on every
/// Space and over full-screen apps. Clicking it never steals focus from the
/// app you are using.
final class IslandPanel: NSPanel {
    var onEscape: (@MainActor () -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // Don't let AppKit push us below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onEscape?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Lets the first click on an inactive panel go straight to SwiftUI.
/// hitTest returns nil outside the pill and circles so those clicks pass
/// through to the menu bar or app behind, without toggling ignoresMouseEvents
/// (which missed the first click if no mouse-moved event had arrived yet).
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var shouldAcceptClick: ((NSPoint) -> Bool)?
    /// Return true if the screen-point click was handled (a satellite).
    var onMouseDown: ((NSPoint) -> Bool)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let shouldAcceptClick else { return super.hitTest(point) }
        // mouseLocation is screen y-up and stays correct even if this view is flipped.
        if shouldAcceptClick(NSEvent.mouseLocation) { return super.hitTest(point) }
        if let window {
            let screen = window.convertToScreen(NSRect(origin: convert(point, to: nil), size: .zero)).origin
            if shouldAcceptClick(screen) { return super.hitTest(point) }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        if let window, let onMouseDown {
            let screen = window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
            if onMouseDown(screen) { return }
        }
        super.mouseDown(with: event)
    }
}

/// Owns the panel, positions it over the notch and decides when it should
/// receive mouse events. The panel is a fixed transparent canvas; everything
/// outside the visible pill lets clicks pass through to the apps underneath.
@MainActor
final class IslandWindowController {
    private let model: IslandModel
    private let panel: IslandPanel
    private let systemActivity: SystemActivityMonitor
    private let nowPlaying: NowPlayingService
    private let prefs: Preferences
    private var monitors: [Any] = []
    private var hoverExpandTask: Task<Void, Never>?
    private var hoverCollapseTask: Task<Void, Never>?
    private var expandedByHover = false
    private var swipe = SwipeTracker()
    // Interactive vertical swipe (the island follows the fingers).
    private enum DragAxis { case vertical, horizontal }
    private var dragAxis: DragAxis?
    private var dragAccum = CGSize.zero
    private var dragging = false
    private var dragStart: CGFloat = 0
    private var dragSamples: [(time: TimeInterval, dy: CGFloat)] = []
    private var dragEligible = true
    /// Snaps the drag if the scroll stream stops without an "ended" event
    /// (e.g. the pointer left the island mid-swipe).
    private var dragWatchdog: Task<Void, Never>?
    /// Finger travel (points) for a full open/close.
    private static let dragDistance: CGFloat = 150
    private var cancellables = Set<AnyCancellable>()
    /// Short-lived poll that only runs while the pointer is over the pill,
    /// so we notice when it leaves even if no global event arrives.
    private var hoverWatch: AnyCancellable?
    private var hoverExpandTarget: String?

    init(model: IslandModel,
         nowPlaying: NowPlayingService,
         timer: TimerService,
         battery: BatteryService,
         clipboard: ClipboardService,
         controls: SystemControlsService,
         quickApps: QuickAppsService,
         library: MusicLibraryService,
         openSettings: @escaping () -> Void,
         systemActivity: SystemActivityMonitor,
         prefs: Preferences) {
        self.model = model
        self.systemActivity = systemActivity
        self.nowPlaying = nowPlaying
        self.prefs = prefs
        panel = IslandPanel(contentRect: NSRect(x: 0, y: 0, width: IslandGeometry.panelWidth, height: 240),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        // Click-through is handled by IslandHostingView.hitTest, not by
        // flipping ignoresMouseEvents (that swallowed the first click on a circle).
        panel.ignoresMouseEvents = false

        let root = IslandRootView(model: model, nowPlaying: nowPlaying, timer: timer, battery: battery,
                                  clipboard: clipboard, controls: controls, quickApps: quickApps,
                                  library: library, prefs: prefs, openSettings: openSettings)
        let host = IslandHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: IslandGeometry.panelWidth, height: 240)
        host.autoresizingMask = [.width, .height]
        host.shouldAcceptClick = { [weak model] screenPoint in
            model?.hitTestRect().contains(screenPoint) ?? false
        }
        host.onMouseDown = { [weak model] screenPoint in
            guard let model, !model.isExpanded else { return false }
            if let sat = model.satellite(at: screenPoint) {
                model.selectSatellite(sat)
                return true
            }
            return false
        }
        panel.contentView = host

        panel.onEscape = { [weak model] in
            model?.collapse()
        }
    }

    func start() {
        reposition()

        model.$isVisible
            .removeDuplicates()
            .sink { [weak self] visible in
                guard let self else { return }
                if visible {
                    self.reposition()
                    self.panel.orderFrontRegardless()
                } else {
                    self.model.collapse()
                    self.panel.orderOut(nil)
                }
                self.updateCanAnimate()
            }
            .store(in: &cancellables)

        // Stop animations when the island can't be seen: display off or
        // covered (occlusion), or screen locked / asleep (system activity).
        NotificationCenter.default
            .publisher(for: NSWindow.didChangeOcclusionStateNotification, object: panel)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateCanAnimate()
            }
            .store(in: &cancellables)

        systemActivity.$isActive
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateCanAnimate()
            }
            .store(in: &cancellables)

        // Re-check hit testing after any state change (size changes on expand etc).
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateMouseState()
            }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let geometry = IslandGeometry.current()
                if geometry != self.model.geometry { self.model.geometry = geometry }
                self.reposition()
            }
            .store(in: &cancellables)

        model.$isExpanded
            .removeDuplicates()
            .sink { [weak self] expanded in
                guard let self, !expanded else { return }
                self.expandedByHover = false
                self.hoverCollapseTask?.cancel()
                self.hoverCollapseTask = nil
            }
            .store(in: &cancellables)

        installMonitors()
    }

    private func updateCanAnimate() {
        let onScreen = panel.isVisible && panel.occlusionState.contains(.visible)
        let value = model.isVisible && onScreen && systemActivity.isActive
        if model.canAnimate != value { model.canAnimate = value }
        if !systemActivity.isActive { hoverWatch = nil }
    }

    private func reposition() {
        let g = model.geometry
        let height = g.panelHeight
        let frame = NSRect(x: g.centerX - IslandGeometry.panelWidth / 2,
                           y: g.screenFrame.maxY - height,
                           width: IslandGeometry.panelWidth,
                           height: height)
        panel.setFrame(frame, display: true)
    }

    private func installMonitors() {
        let moveMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]

        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: moveMask, handler: { [weak self] _ in
            guard let self else { return }
            // Monitors are called on the main thread; no Task per event.
            MainActor.assumeIsolated {
                self.updateMouseState()
            }
        }) {
            monitors.append(monitor)
        }

        if let monitor = NSEvent.addLocalMonitorForEvents(matching: moveMask, handler: { [weak self] event in
            if let self {
                MainActor.assumeIsolated {
                    self.updateMouseState()
                }
            }
            return event
        }) {
            monitors.append(monitor)
        }

        // Two-finger trackpad swipes over the island. Scroll events only reach
        // the panel while the pointer is over the pill, so this is idle otherwise.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            // While a swipe is moving the island, the lists inside it don't scroll.
            let consumed = MainActor.assumeIsolated { () -> Bool in
                self.handleScroll(event)
                return self.dragging
            }
            return consumed ? nil : event
        }) {
            monitors.append(monitor)
        }

        // Esc collapses while the panel has keyboard focus (after you click it).
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53, let self else { return event }
            Task { @MainActor in
                self.model.collapse()
            }
            return nil
        }) {
            monitors.append(monitor)
        }

        // A click anywhere else (in another app) collapses the island. A
        // notification card folds back into its banner (which then times out).
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                if self.model.isExpanded {
                    self.model.collapse()
                } else if self.model.notificationExpanded {
                    self.model.collapseNotificationCard()
                }
            }
        }) {
            monitors.append(monitor)
        }

        // A click in our own app but outside the pill (e.g. the menu bar icon).
        // Clicks on a standalone circle are handled here so they never fall
        // through to the island (or the app behind it).
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                if event.type == .leftMouseDown, !self.model.isExpanded {
                    let screen = self.panel.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
                    if let sat = self.model.satellite(at: screen) {
                        self.model.selectSatellite(sat)
                        return nil
                    }
                }
                self.collapseIfClickOutside()
                return event
            }
        }) {
            monitors.append(monitor)
        }
    }

    private func collapseIfClickOutside() {
        guard !model.hitTestRect().contains(NSEvent.mouseLocation) else { return }
        if model.isExpanded {
            model.collapse()
        } else if model.notificationExpanded {
            model.collapseNotificationCard()
        }
    }

    private func pointerInPill(_ point: NSPoint = NSEvent.mouseLocation) -> Bool {
        model.pillScreenRect().insetBy(dx: -4, dy: -4).contains(point)
    }

    private func updateMouseState() {
        guard panel.isVisible else {
            hoverWatch = nil
            return
        }
        let loc = NSEvent.mouseLocation
        let sat = model.isExpanded ? nil : model.satellite(at: loc)
        let inPill = pointerInPill(loc)
        let inside = inPill || sat != nil || (model.isExpanded && model.hitTestRect().contains(loc))
        // The pill only reacts to hover when the pointer is on the pill itself,
        // not when it's on a neighbouring circle.
        let pillHover = model.isExpanded ? inside : inPill
        if model.isHovering != pillHover {
            model.isHovering = pillHover
        }
        if model.hoveredSatellite?.id != sat?.id {
            model.hoveredSatellite = sat
        }
        updateHoverExpand(inPill: inPill, satellite: sat, inside: inside)
        if inside {
            if hoverWatch == nil {
                hoverWatch = Timer.publish(every: 0.15, tolerance: 0.05, on: .main, in: .common)
                    .autoconnect()
                    .sink { [weak self] _ in
                        self?.updateMouseState()
                    }
            }
        } else {
            hoverWatch = nil
        }
    }

    // MARK: Hover to expand

    private func updateHoverExpand(inPill: Bool, satellite: IslandSatellite?, inside: Bool) {
        guard prefs.hoverToExpand else {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            hoverExpandTarget = nil
            return
        }
        let target: String? = {
            if model.isExpanded { return "open" }
            if let satellite { return satellite.id }
            if inPill { return "pill" }
            return nil
        }()
        if let target, target != "open" {
            hoverCollapseTask?.cancel()
            hoverCollapseTask = nil
            guard !model.isExpanded, model.notification == nil, model.dragProgress == nil else { return }
            if hoverExpandTask != nil, hoverExpandTarget == target { return }
            hoverExpandTask?.cancel()
            hoverExpandTarget = target
            let sat = satellite
            hoverExpandTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard let self, !Task.isCancelled else { return }
                self.hoverExpandTask = nil
                self.hoverExpandTarget = nil
                guard !self.model.isExpanded, self.model.notification == nil,
                      self.model.dragProgress == nil else { return }
                if let sat, self.model.hoveredSatellite?.id == sat.id {
                    self.model.selectSatellite(sat)
                    self.expandedByHover = true
                } else if self.model.isHovering {
                    self.model.expand()
                    self.expandedByHover = true
                }
            }
        } else if !inside {
            hoverExpandTask?.cancel()
            hoverExpandTask = nil
            hoverExpandTarget = nil
            guard expandedByHover, model.isExpanded, hoverCollapseTask == nil else { return }
            hoverCollapseTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard let self, !Task.isCancelled else { return }
                self.hoverCollapseTask = nil
                if !self.model.hitTestRect().contains(NSEvent.mouseLocation)
                    && self.expandedByHover && self.model.dragProgress == nil {
                    self.model.collapse()
                }
            }
        }
    }

    // MARK: Swipes

    private func handleScroll(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        // Swiping a standalone circle shouldn't drag the main island open.
        if !model.isExpanded, model.satellite(at: NSEvent.mouseLocation) != nil, !pointerInPill() {
            return
        }
        // A notification: pull down to open the card, swipe up to close it.
        // Works even with the other gestures turned off. Inside the open card
        // only the header strip counts, so scrolling a long message is safe.
        if !model.isExpanded, model.notification != nil {
            if model.notificationExpanded {
                let rect = model.pillScreenRect()
                guard NSEvent.mouseLocation.y >= rect.maxY - model.geometry.compactHeight - 44 else {
                    swipe.reset()
                    return
                }
            }
            guard let direction = swipe.feed(event, allowVertical: true) else { return }
            AppLog.write("swipe \(direction) on notification")
            switch direction {
            case .down: model.expandNotificationCard()
            case .up: model.collapse()
            case .left, .right: break
            }
            return
        }
        guard prefs.gesturesEnabled else {
            if dragging { finishDrag() }
            return
        }
        // Momentum (after the fingers lift) never moves the island.
        guard event.momentumPhase.isEmpty else { return }
        let phase = event.phase
        if phase.contains(.mayBegin) || phase.contains(.began) {
            if dragging { finishDrag() }
            dragAxis = nil
            dragAccum = .zero
            dragSamples = []
            // While open, scrolling belongs to the page (lists, search
            // results...). Open/close swipes only start on the top header
            // strip beside the notch, so reaching the end of a list can never
            // close the island.
            dragEligible = !model.isExpanded || inHeaderStrip()
        }
        if model.isExpanded && !dragEligible && !dragging {
            swipe.reset()
            return
        }

        // Finger movement regardless of the natural-scrolling setting
        // (positive dy = fingers moving down = opening).
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let dx = event.scrollingDeltaX * sign
        let dy = event.scrollingDeltaY * sign

        if phase.contains(.began) || phase.contains(.changed) {
            dragAccum.width += dx
            dragAccum.height += dy
            if dragAxis == nil, abs(dragAccum.width) + abs(dragAccum.height) > 6 {
                dragAxis = abs(dragAccum.height) > abs(dragAccum.width) * 1.2 ? .vertical : .horizontal
                if dragAxis == .vertical, dragEligible, model.cleanRemaining == nil, model.notification == nil {
                    hoverExpandTask?.cancel()
                    hoverExpandTask = nil
                    model.beginDrag()
                    dragging = model.dragProgress != nil
                    dragStart = model.dragProgress ?? 0
                    if dragging { AppLog.write("drag began (\(model.isExpanded ? "closing" : "opening"))") }
                }
            }
            if dragging {
                dragWatchdog?.cancel()
                dragWatchdog = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard let self, !Task.isCancelled, self.dragging else { return }
                    self.finishDrag()
                }
                dragSamples.append((event.timestamp, dy))
                dragSamples.removeAll { event.timestamp - $0.time > 0.1 }
                model.updateDrag(dragStart + dragAccum.height / IslandWindowController.dragDistance)
            }
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            if dragging { finishDrag() }
            dragAxis = nil
        }

        // Horizontal swipes: previous / next song.
        guard dragAxis != .vertical, !dragging,
              let direction = swipe.feed(event, allowVertical: false) else { return }
        AppLog.write("swipe \(direction)")
        switch direction {
        case .left, .right:
            guard nowPlaying.info != nil else { return }
            nowPlaying.send(direction == .left ? .previous : .next)
            model.bumpNudge(direction == .left ? -1 : 1)
        case .down, .up:
            break
        }
    }

    /// Fingers lifted: snap by position and recent speed.
    private func finishDrag() {
        dragging = false
        dragWatchdog?.cancel()
        dragWatchdog = nil
        var velocity: CGFloat = 0
        if let first = dragSamples.first, let last = dragSamples.last {
            let dt = max(last.time - first.time, 1.0 / 60)
            velocity = dragSamples.reduce(0) { $0 + $1.dy } / CGFloat(dt) / IslandWindowController.dragDistance
        }
        dragSamples = []
        model.endDrag(velocity: velocity)
        AppLog.write("drag ended -> \(model.isExpanded ? "open" : "closed")")
    }

    private func inHeaderStrip() -> Bool {
        let rect = model.circleMorphScreenRect() ?? model.pillScreenRect()
        return NSEvent.mouseLocation.y >= rect.maxY - model.geometry.compactHeight
    }
}

enum SwipeDirection {
    case left, right, up, down
}

/// Turns a stream of trackpad scroll events into at most one swipe per
/// gesture (fingers down -> fingers up), ignoring momentum scrolling.
struct SwipeTracker {
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var fired = false
    private var lastFire = Date.distantPast

    mutating func reset() {
        dx = 0
        dy = 0
    }

    mutating func feed(_ event: NSEvent, allowVertical: Bool) -> SwipeDirection? {
        if !event.momentumPhase.isEmpty { return nil }
        let phase = event.phase
        if phase.contains(.began) || phase.contains(.mayBegin) {
            dx = 0
            dy = 0
            fired = false
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            dx = 0
            dy = 0
            fired = false
            return nil
        }
        guard !fired else { return nil }

        // Convert to finger movement regardless of the natural-scrolling setting.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        dx += event.scrollingDeltaX * sign
        dy += event.scrollingDeltaY * sign // positive = fingers moving down

        guard Date().timeIntervalSince(lastFire) > 0.35 else { return nil }
        let horizontal = abs(dx) > 55 && abs(dx) > abs(dy) * 1.4
        let vertical = allowVertical && abs(dy) > 38 && abs(dy) > abs(dx) * 1.4
        guard horizontal || vertical else { return nil }

        fired = true
        lastFire = Date()
        if horizontal { return dx < 0 ? .left : .right }
        return dy > 0 ? .down : .up
    }
}
