import Foundation
import Combine
import IOKit.ps

struct BatteryStatus: Equatable {
    var hasBattery = false
    var percent = 100
    var isCharging = false
    var isPluggedIn = false
    var isCharged = false
    var minutesToEmpty: Int?
    var minutesToFull: Int?
}

/// C callback for IOPSNotificationCreateRunLoopSource. Must be a plain
/// global function so it can be passed as a @convention(c) pointer.
private func powerSourceChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let service = Unmanaged<BatteryService>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in
        service.refresh()
    }
}

/// Battery state from IOKit's power-source API. Updates are pushed by IOKit
/// (IOPSNotificationCreateRunLoopSource) whenever percent, charging state or
/// the time estimate changes. There is no polling timer.
@MainActor
final class BatteryService: ObservableObject {
    enum Event {
        case pluggedIn(Int)
        case unplugged(Int)
        case low(Int)
    }

    @Published private(set) var status = BatteryStatus()
    var onEvent: (@MainActor (Event) -> Void)?

    private var runLoopSource: CFRunLoopSource?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        status = BatteryService.read()

        // The service lives for the whole app run, so an unretained pointer is safe.
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource(powerSourceChanged, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }

    }

    /// Stops/starts listening to power-source changes.
    func setEnabled(_ value: Bool) {
        guard started else { return }
        if value, runLoopSource == nil {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource(powerSourceChanged, context)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
                runLoopSource = source
            }
            refresh()
        } else if !value, let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = nil
        }
    }

    /// Called when the screen wakes / unlocks, in case anything changed while
    /// we weren't listening closely. No polling otherwise.
    func setSystemActive(_ active: Bool) {
        if active && started { refresh() }
    }

    func refresh() {
        let new = BatteryService.read()
        let old = status
        guard new != old else { return }
        status = new
        guard new.hasBattery, old.hasBattery else { return }

        if new.isPluggedIn != old.isPluggedIn {
            onEvent?(new.isPluggedIn ? .pluggedIn(new.percent) : .unplugged(new.percent))
        }
        if !new.isPluggedIn {
            if new.percent <= 10 && old.percent > 10 {
                onEvent?(.low(new.percent))
            } else if new.percent <= 20 && old.percent > 20 {
                onEvent?(.low(new.percent))
            }
        }
    }

    nonisolated static func read() -> BatteryStatus {
        var result = BatteryStatus()
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() else {
            return result
        }
        for source in (list as NSArray) {
            guard let descriptionRef = IOPSGetPowerSourceDescription(info, source as CFTypeRef)?.takeUnretainedValue(),
                  let description = descriptionRef as NSDictionary as? [String: Any] else {
                continue
            }
            if let type = description["Type"] as? String, type != "InternalBattery" {
                continue
            }
            let current = description["Current Capacity"] as? Int ?? 0
            let maxCapacity = description["Max Capacity"] as? Int ?? 100
            let percent: Int
            if maxCapacity > 0 {
                percent = Int((Double(current) / Double(maxCapacity) * 100).rounded())
            } else {
                percent = current
            }
            let toEmpty = description["Time to Empty"] as? Int ?? -1
            let toFull = description["Time to Full Charge"] as? Int ?? -1

            result.hasBattery = true
            result.percent = min(100, max(0, percent))
            result.isCharging = description["Is Charging"] as? Bool ?? false
            result.isPluggedIn = (description["Power Source State"] as? String) == "AC Power"
            result.isCharged = description["Is Charged"] as? Bool ?? false
            result.minutesToEmpty = toEmpty > 0 ? toEmpty : nil
            result.minutesToFull = toFull > 0 ? toFull : nil
            break
        }
        return result
    }
}
