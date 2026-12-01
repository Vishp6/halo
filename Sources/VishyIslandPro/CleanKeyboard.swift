import AppKit
import SwiftUI
import ApplicationServices

/// "Clean Keyboard": blocks the keyboard and trackpad clicks/scrolls for a
/// minute so you can wipe them. A dim overlay shows a "Hold to unlock" ring;
/// it unlocks only when the pointer presses and holds on the ring for 1.5 s
/// (a wipe won't hold still on it). There's no key combo, since wiping would
/// press it. When the time runs out it always unlocks by itself.
///
/// It needs Accessibility permission: an active CGEventTap (HID level) swallows
/// key, modifier, media/brightness/volume key, click, scroll and gesture events
/// system-wide (pointer movement still passes, and so do clicks that start on
/// the ring). Without the tap it doesn't lock at all and says why.
@MainActor
final class CleanKeyboardController: ObservableObject {
    nonisolated static let defaultSeconds = 60

    @Published private(set) var isActive = false
    @Published private(set) var remaining = 0
    @Published private(set) var usingEventTap = false

    private let model: IslandModel
    private var windows: [NSWindow] = []
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var localMonitor: Any?
    private var ticker: Timer?
    private var endDate = Date()
    private var savedPresentation: NSApplication.PresentationOptions = []
    /// Hold ring, in CoreGraphics global coordinates (top-left origin).
    private var ringCenter = CGPoint.zero
    private var ringRadius: CGFloat = 80
    private var pressStartedOnRing = false

    init(model: IslandModel) {
        self.model = model
    }

    func start(seconds: Int = CleanKeyboardController.defaultSeconds) {
        guard !isActive else { return }
        model.collapse()
        // Only lock when the system-wide event tap really exists. Without
        // Accessibility it can't block other apps, so say so instead of
        // pretending.
        guard installTap() else {
            usingEventTap = false
            AppLog.write("clean keyboard: not started, event tap unavailable (Accessibility: \(AXIsProcessTrusted()))")
            model.post(LiveActivity(symbol: "exclamationmark.triangle.fill", tint: .orange,
                                    title: "Clean Keyboard needs Accessibility",
                                    subtitle: "Turn on Vishy Island Pro in Privacy & Security > Accessibility"))
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            NotificationMonitor.openPrivacyPane("Privacy_Accessibility")
            return
        }
        usingEventTap = true
        isActive = true
        remaining = seconds
        endDate = Date().addingTimeInterval(TimeInterval(seconds))
        model.cleanRemaining = seconds
        showOverlays()
        focusOverlay()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        ticker?.tolerance = 0.1
        AppLog.write("clean keyboard: started \(seconds)s (event tap: \(usingEventTap))")
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        ticker?.invalidate()
        ticker = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapSource = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        if NSApp.presentationOptions != savedPresentation {
            NSApp.presentationOptions = savedPresentation
        }
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        pressStartedOnRing = false
        model.cleanRemaining = nil
        NSSound(named: NSSound.Name("Tink"))?.play()
        AppLog.write("clean keyboard: unlocked")
    }

    private func tick() {
        let left = max(0, Int(endDate.timeIntervalSinceNow.rounded(.up)))
        remaining = left
        model.cleanRemaining = left
        if left <= 0 { stop() }   // failsafe: always unlock at the end
    }

    // MARK: Overlay

    private func showOverlays() {
        let main = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens.first
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for screen in NSScreen.screens {
            let isMain = screen == main
            let window = CleanOverlayWindow(contentRect: screen.frame, styleMask: [.borderless],
                                            backing: .buffered, defer: false)
            window.level = .statusBar   // the island (statusBar + 1) stays above to show the countdown
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            let view = CleanOverlayView(controller: self, showsRing: isMain, ringDiameter: ringRadius * 2)
            let host = CleanHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: screen.frame.size)
            window.contentView = host
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
            if isMain {
                // The ring sits at the centre of this screen.
                ringCenter = CGPoint(x: screen.frame.midX, y: primaryHeight - screen.frame.midY)
            }
        }
    }

    // MARK: Event tap (Accessibility)

    private func installTap() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if tap != nil { return true }
        var mask: CGEventMask = 0
        // clicks, drags, keys, modifiers, media keys, scroll, other buttons, gestures
        for type: UInt64 in [1, 2, 3, 4, 6, 7, 10, 11, 12, 14, 22, 25, 26, 27, 18, 19, 20, 29, 30, 31, 32, 34] {
            mask |= (1 << type)
        }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // Active filter (.defaultTap, not .listenOnly) at the HID level, so it
        // sees hardware keys before any app; session level as a backup.
        guard let port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: cleanTapCallback, userInfo: refcon)
                ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: mask, callback: cleanTapCallback, userInfo: refcon) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(port)
            return false
        }
        tap = port
        tapSource = source
        return true
    }

    /// Decides whether an event gets through while locked.
    func shouldPass(_ type: CGEventType, at location: CGPoint) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap, isActive { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        case .leftMouseDown:
            let dx = location.x - ringCenter.x
            let dy = location.y - ringCenter.y
            pressStartedOnRing = (dx * dx + dy * dy).squareRoot() <= ringRadius + 4
            return pressStartedOnRing
        case .leftMouseDragged:
            return pressStartedOnRing
        case .leftMouseUp:
            let pass = pressStartedOnRing
            pressStartedOnRing = false
            return pass
        default:
            return false
        }
    }

    // MARK: Second layer: the overlay takes focus and eats keys too

    private func focusOverlay() {
        savedPresentation = NSApp.presentationOptions
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        windows.first(where: { ($0.contentView as? CleanHostingView)?.rootView.showsRing == true })?
            .makeKeyAndOrderFront(nil)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .scrollWheel, .systemDefined]) { _ in
            nil
        }
    }
}

private func cleanTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                              _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<CleanKeyboardController>.fromOpaque(refcon).takeUnretainedValue()
    let location = event.location
    let pass = MainActor.assumeIsolated { controller.shouldPass(type, at: location) }
    return pass ? Unmanaged.passUnretained(event) : nil
}

final class CleanOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func flagsChanged(with event: NSEvent) {}
    override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class CleanHostingView: NSHostingView<CleanOverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class HoldState: ObservableObject {
    @Published var progress: CGFloat = 0
    @Published private(set) var pressing = false
    private var task: Task<Void, Never>?

    func begin(onComplete: @escaping @MainActor () -> Void) {
        guard !pressing else { return }
        pressing = true
        withAnimation(.linear(duration: 1.5)) { progress = 1 }
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled, self.pressing else { return }
            self.pressing = false
            onComplete()
        }
    }

    func cancel() {
        guard pressing else { return }
        pressing = false
        task?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { progress = 0 }
    }
}

@MainActor
struct CleanOverlayView: View {
    @ObservedObject var controller: CleanKeyboardController
    let showsRing: Bool
    let ringDiameter: CGFloat
    @StateObject private var hold = HoldState()

    var body: some View {
        ZStack {
            Color.black.opacity(0.78)
            if showsRing {
                // The ring sits exactly in the middle of the screen: the event
                // tap lets clicks through only around the screen's center
                // (ringCenter), so the texts are overlays that don't move it.
                ring
                    .overlay(alignment: .top) {
                        VStack(spacing: 8) {
                            Image(systemName: "keyboard")
                                .font(.system(size: 34, weight: .semibold))
                            Text("Cleaning mode")
                                .font(.system(size: 30, weight: .bold))
                            Text("Keyboard and trackpad clicks are blocked. Unlocks by itself in \(Format.clock(TimeInterval(controller.remaining))).")
                                .font(.system(size: 15))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                        .frame(width: 640)
                        .fixedSize()
                        .alignmentGuide(.top) { $0[.bottom] + 26 }
                    }
                    .overlay(alignment: .bottom) {
                        Text("Press and hold the ring for 1.5 seconds to unlock")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(width: 640)
                            .fixedSize()
                            .alignmentGuide(.bottom) { $0[.top] - 26 }
                    }
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.white)
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var ring: some View {
        let radius = ringDiameter / 2
        return ZStack {
            Circle().fill(Color.white.opacity(hold.pressing ? 0.16 : 0.08))
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 10)
            Circle()
                .trim(from: 0, to: hold.progress)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 6) {
                Image(systemName: hold.progress > 0.99 ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 26, weight: .semibold))
                Text("Hold to unlock")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .frame(width: ringDiameter, height: ringDiameter)
        .scaleEffect(hold.pressing ? 0.96 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hold.pressing)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    let dx = value.location.x - radius
                    let dy = value.location.y - radius
                    let inside = (dx * dx + dy * dy).squareRoot() <= radius
                    if inside {
                        hold.begin { controller.stop() }
                    } else {
                        hold.cancel()   // slid off the ring: start over
                    }
                }
                .onEnded { _ in hold.cancel() }
        )
    }
}
