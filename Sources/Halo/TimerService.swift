import Foundation
import CoreGraphics
import Combine

/// A single countdown timer. It ticks once a second only while running and
/// the screen is on; a one-shot task fires the finish exactly on time.
@MainActor
final class TimerService: ObservableObject {
    enum State: Equatable {
        case idle
        case running
        case paused
    }

    static let presets: [Int] = [1, 5, 10, 25]

    @Published private(set) var state: State = .idle
    @Published private(set) var remaining: TimeInterval = 0
    @Published private(set) var total: TimeInterval = 0
    @Published private(set) var lastDuration: TimeInterval = 5 * 60
    /// A Focus / Pomodoro session: notification pop-outs are muted until it
    /// ends (calls still come through).
    @Published private(set) var isFocus = false

    /// Called with the timer's full length when it reaches zero.
    var onFinish: (@MainActor (_ total: TimeInterval, _ wasFocus: Bool) -> Void)?

    private var endDate: Date?
    private var ticker: AnyCancellable?
    private var finishTask: Task<Void, Never>?
    /// Held only while a timer runs, so App Nap can't delay the finish alert.
    /// When no timer runs the app holds no assertion and can nap normally.
    private var activityToken: NSObjectProtocol?
    private var systemActive = true

    var fraction: CGFloat {
        guard total > 0 else { return 0 }
        return CGFloat(max(0, min(1, remaining / total)))
    }

    func start(minutes: Int, focus: Bool = false) {
        let duration = TimeInterval(max(1, minutes) * 60)
        total = duration
        remaining = duration
        lastDuration = duration
        isFocus = focus
        run()
    }

    func startFocus(minutes: Int = 25) { start(minutes: minutes, focus: true) }

    /// Resume a session after a relaunch, keeping the same remaining time and
    /// total so the countdown ring stays in the right place.
    func start(remaining: TimeInterval, total: TimeInterval, focus: Bool) {
        let total = max(1, total)
        self.total = total
        self.remaining = min(max(0, remaining), total)
        lastDuration = total
        isFocus = focus
        if self.remaining > 0 { run() } else { reset() }
    }

    /// Lengthen a running or paused session without restarting it.
    func add(minutes: Int) {
        guard state != .idle else { return }
        let extra = TimeInterval(max(1, minutes) * 60)
        remaining += extra
        total += extra
        if state == .running { run() }
    }

    func toggle() {
        switch state {
        case .running: pause()
        case .paused: run()
        case .idle: start(minutes: Int(lastDuration / 60))
        }
    }

    func pause() {
        guard state == .running, let endDate else { return }
        remaining = max(0, endDate.timeIntervalSinceNow)
        self.endDate = nil
        stopRunning()
        state = .paused
    }

    func reset() {
        stopRunning()
        endDate = nil
        state = .idle
        remaining = 0
        total = 0
        isFocus = false
    }

    /// Display ticks pause while the screen is locked/asleep; the finish
    /// alert still fires on time.
    func setSystemActive(_ active: Bool) {
        guard active != systemActive else { return }
        systemActive = active
        if active { tick() }
        updateTicker()
    }

    private func run() {
        guard remaining > 0 else { return }
        let end = Date().addingTimeInterval(remaining)
        endDate = end
        state = .running
        if activityToken == nil {
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Countdown timer running")
        }
        finishTask?.cancel()
        let delay = max(0, end.timeIntervalSinceNow)
        finishTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.tick()
        }
        updateTicker()
    }

    private func stopRunning() {
        ticker = nil
        finishTask?.cancel()
        finishTask = nil
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func updateTicker() {
        guard state == .running, systemActive else {
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        ticker = Timer.publish(every: 1.0, tolerance: 0.2, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.tick()
            }
    }

    private func tick() {
        guard state == .running, let endDate else { return }
        let left = endDate.timeIntervalSinceNow
        if left <= 0.05 {
            finish()
            return
        }
        // Only publish when the visible second changes, to avoid extra redraws.
        if Int(left.rounded(.up)) != Int(remaining.rounded(.up)) {
            remaining = left
        }
    }

    private func finish() {
        let finishedTotal = total
        let wasFocus = isFocus
        reset()
        onFinish?(finishedTotal, wasFocus)
    }
}
