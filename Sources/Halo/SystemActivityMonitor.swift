import AppKit
import Combine

/// Tracks whether anyone can actually see the screen. When the displays are
/// asleep, the Mac is sleeping, the screen is locked, or another user session
/// is active, `isActive` turns false and every timer, poll and animation in
/// the app pauses.
@MainActor
final class SystemActivityMonitor: ObservableObject {
    @Published private(set) var isActive = true

    private var screensAsleep = false
    private var systemAsleep = false
    private var screenLocked = false
    private var sessionInactive = false
    private var cancellables = Set<AnyCancellable>()
    private var started = false

    func start() {
        guard !started else { return }
        started = true

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.screensAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.screensAsleep = false }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.systemAsleep = true }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.systemAsleep = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.sessionInactive = true }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.sessionInactive = false }

        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.screenLocked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.screenLocked = false }
    }

    private func observe(_ center: NotificationCenter,
                         _ name: Notification.Name,
                         _ change: @escaping @MainActor (SystemActivityMonitor) -> Void) {
        center.publisher(for: name)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                change(self)
                self.update()
            }
            .store(in: &cancellables)
    }

    private func update() {
        let active = !(screensAsleep || systemAsleep || screenLocked || sessionInactive)
        if active != isActive { isActive = active }
    }
}
