import EventKit
import Foundation
import Combine
import AppKit

/// Countdown to the next calendar event, shown as a circle beside the notch.
/// Access is requested only from the Setup window or Settings — never at launch.
@MainActor
final class CalendarService: ObservableObject {
    @Published private(set) var next: EKEvent?
    @Published private(set) var authorized = false
    static weak var shared: CalendarService?

    var satellites: [IslandSatellite] {
        guard let event = next else { return [] }
        let remaining = event.startDate.timeIntervalSinceNow
        guard remaining > 0 else { return [] }
        let minutes = Int(remaining / 60)
        let label: String
        if minutes >= 60 {
            label = "\(minutes / 60)h \(minutes % 60)m"
        } else {
            label = "\(max(1, minutes))m"
        }
        return [IslandSatellite(id: "calendar.next", kind: .calendar,
                                symbol: "calendar", tint: .systemRed,
                                title: event.title ?? "Event",
                                subtitle: "Starts in \(label)",
                                progress: nil, side: .right)]
    }

    private let store = EKEventStore()
    private var timer: AnyCancellable?
    private var started = false

    static func status() -> Bool {
        let current = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            return current == .fullAccess || current == .authorized
        }
        return current == .authorized
    }

    func start() {
        guard !started else { return }
        started = true
        authorized = CalendarService.status()
        guard authorized else { return }
        refresh()
        timer = Timer.publish(every: 30, tolerance: 5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        started = false
        timer = nil
        next = nil
    }

    /// Called from the Setup / Settings Grant button. May show a system prompt.
    func requestAccess(_ done: @escaping (Bool) -> Void) {
        let finish: (Bool) -> Void = { [weak self] ok in
            DispatchQueue.main.async {
                self?.authorized = ok
                if ok {
                    self?.started = false
                    self?.start()
                }
                done(ok)
            }
        }
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents { ok, _ in finish(ok) }
        } else {
            store.requestAccess(to: .event) { ok, _ in finish(ok) }
        }
    }

    private func refresh() {
        authorized = CalendarService.status()
        guard authorized else { next = nil; return }
        let start = Date()
        let end = start.addingTimeInterval(12 * 3600)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate > start }
            .sorted { $0.startDate < $1.startDate }
        next = events.first
    }
}
