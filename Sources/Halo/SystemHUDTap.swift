import AppKit
import CoreGraphics

/// Swallows the volume, brightness and keyboard-light keys so macOS doesn't
/// draw its own HUD, applies the change, and lets the island show its HUD
/// instead. Needs Accessibility (already used for notifications). If the tap
/// can't be created, keys pass through and the system HUD still appears.
@MainActor
final class SystemHUDTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private weak var controls: SystemControlsService?
    private var show: ((HUDKind, Double, Bool) -> Void)?
    private var want: () -> Bool = { false }

    var isActive: Bool { tap != nil }

    func start(controls: SystemControlsService,
               enabled: @escaping () -> Bool,
               show: @escaping (HUDKind, Double, Bool) -> Void) {
        self.controls = controls
        self.want = enabled
        self.show = show
        guard enabled() else { stop(); return }
        if tap != nil { return }
        guard AXIsProcessTrusted() else {
            AppLog.write("hud tap: Accessibility is off, leaving the system HUD")
            return
        }
        let mask = CGEventMask(1) << CGEventType(rawValue: 14)!.rawValue // systemDefined
        let info = Unmanaged.passUnretained(self).toOpaque()
        let port = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                     place: .headInsertEventTap,
                                     options: .defaultTap,
                                     eventsOfInterest: mask,
                                     callback: systemHUDTapCallback,
                                     userInfo: info)
            ?? CGEvent.tapCreate(tap: .cghidEventTap,
                                 place: .headInsertEventTap,
                                 options: .defaultTap,
                                 eventsOfInterest: mask,
                                 callback: systemHUDTapCallback,
                                 userInfo: info)
        guard let port else {
            AppLog.write("hud tap: could not create, leaving the system HUD")
            return
        }
        tap = port
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        AppLog.write("hud tap: replacing the system volume, brightness and keyboard HUD")
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
    }

    func reenable() {
        if let tap, want() { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Returns true when the event was applied and should be swallowed.
    func handle(_ event: CGEvent) -> Bool {
        guard want() else { return false }
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
        let key = Int((ns.data1 & 0xFFFF_0000) >> 16)
        let state = Int((ns.data1 & 0x0000_FF00) >> 8)
        // 0x0A = key down (and repeats), 0x0B = key up.
        let isDown = state == 0x0A
        let isUp = state == 0x0B
        guard isDown || isUp else { return false }
        let handled = Set([0, 1, 2, 3, 7, 21, 22, 23])
        guard handled.contains(key) else { return false }
        // Swallow the matching key-up so the system HUD doesn't appear then.
        if isUp { return true }
        let fine = ns.modifierFlags.contains(.option) && ns.modifierFlags.contains(.shift)
        guard let controls else { return false }
        switch key {
        case 0, 1: // sound up / down
            guard let result = controls.bumpVolume(up: key == 0, fine: fine) else { return false }
            show?(.volume, Double(result.level), result.muted)
            return true
        case 7: // mute
            guard let result = controls.toggleMute() else { return false }
            show?(.volume, Double(result.level), result.muted)
            return true
        case 2, 3: // brightness up / down
            guard let level = controls.bumpBrightness(up: key == 2, fine: fine) else { return false }
            show?(.brightness, Double(level), false)
            return true
        case 21, 22, 23: // keyboard illumination up / down / toggle
            guard let level = controls.bumpKeyboard(up: key == 21, fine: fine, toggle: key == 23) else { return false }
            show?(.keyboard, Double(level), false)
            return true
        default:
            return false
        }
    }
}

private func systemHUDTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                  _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<SystemHUDTap>.fromOpaque(refcon).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { tap.reenable() }
        return Unmanaged.passUnretained(event)
    }
    // systemDefined == 14
    guard type.rawValue == 14 else { return Unmanaged.passUnretained(event) }
    let swallowed = MainActor.assumeIsolated { tap.handle(event) }
    return swallowed ? nil : Unmanaged.passUnretained(event)
}
