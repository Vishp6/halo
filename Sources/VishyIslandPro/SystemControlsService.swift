import AppKit
import Combine
import CoreAudio
import AudioToolbox
import CoreGraphics

/// Output volume, built-in display brightness and keyboard backlight for the
/// Controls tab.
/// Nothing is read or listened to unless the Controls tab is open:
/// - Volume/mute use CoreAudio property listeners (push, no polling).
/// - Brightness has no public API on Apple Silicon. It goes through the
///   private DisplayServices framework, loaded with dlopen so the app still
///   works without it, and is re-read every 2 s only while the tab is open
///   (brightness keys don't post a notification).
@MainActor
final class SystemControlsService: ObservableObject {
    @Published private(set) var hasVolume = false
    @Published private(set) var volume: Float = 0
    @Published private(set) var isMuted = false
    @Published private(set) var hasBrightness = false
    @Published private(set) var brightness: Float = 0
    @Published private(set) var hasKeyboardBacklight = false
    @Published private(set) var keyboardBrightness: Float = 0

    // Slider values the Controls page binds to directly. Moving a slider
    // writes the hardware; hardware changes update the slider (without
    // writing back, thanks to `syncing`).
    @Published var volumeSlider: Double = 0 {
        didSet { if !syncing { setVolume(Float(volumeSlider)) } }
    }
    @Published var brightnessSlider: Double = 0 {
        didSet { if !syncing { setBrightness(Float(brightnessSlider)) } }
    }
    @Published var keyboardSlider: Double = 0 {
        didSet { if !syncing { setKeyboardBrightness(Float(keyboardSlider)) } }
    }
    private var syncing = false
    private var keyboard: KeyboardBacklight?
    private var keyboardChecked = false

    private var isOpen = false
    private var hudMonitoring = false
    private var audioMonitoring = false
    private var brightnessRegistered = false
    private var reportedVolume: Float?
    private var reportedMute: Bool?
    private var reportedBrightness: Float?
    private var lastBrightnessKey = Date.distantPast
    private var lastBrightnessEvent = Date.distantPast
    private var burstBase: Float?

    /// Called when the volume or mute state changes (not on the first read).
    var onVolumeChange: (@MainActor (Float, Bool) -> Void)?
    /// Called when the display brightness changes because of the user
    /// (a brightness key or a big jump), not slow auto-brightness drift.
    var onBrightnessChange: (@MainActor (Float) -> Void)?
    private var deviceID: AudioObjectID = 0
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var brightnessTicker: AnyCancellable?

    func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        updateMonitoring()
        if open {
            if !keyboardChecked {
                keyboardChecked = true
                keyboard = KeyboardBacklight()
            }
            readBrightness()
            readKeyboard()
            // Keyboard backlight has no change notification; check it every
            // 2 s, only while the Controls tab is open.
            brightnessTicker = Timer.publish(every: 2.0, tolerance: 0.5, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] _ in
                    self?.readKeyboard()
                }
        } else {
            brightnessTicker = nil
        }
    }

    /// Volume/brightness HUDs need change events even when the tab is closed.
    /// Both are push-based (CoreAudio listeners, DisplayServices
    /// notifications), so this costs nothing while nothing changes.
    func setHUDMonitoring(_ enabled: Bool) {
        guard enabled != hudMonitoring else { return }
        hudMonitoring = enabled
        updateMonitoring()
    }

    /// A brightness key was pressed (from the systemDefined event monitor).
    func noteBrightnessKey() {
        lastBrightnessKey = Date()
    }

    private func updateMonitoring() {
        let wantAudio = isOpen || hudMonitoring
        if wantAudio && !audioMonitoring {
            audioMonitoring = true
            bindDefaultDevice()
            installDefaultDeviceListener()
        } else if !wantAudio && audioMonitoring {
            audioMonitoring = false
            removeDefaultDeviceListener()
            unbindDevice()
        }
        if wantAudio && !brightnessRegistered {
            brightnessRegistered = DisplayBrightness.registerForChanges(observer: self)
            readBrightness()
        }
    }

    /// From the DisplayServices brightness-change callback.
    func brightnessDidChange() {
        guard isOpen || hudMonitoring else { return }
        readBrightness()
    }

    // MARK: Key steps (used when replacing the system HUD)

    private static let normalStep: Float = 1.0 / 16
    private static let fineStep: Float = 1.0 / 64

    /// Raises or lowers the default output volume (AirPods included). Unmutes
    /// on volume-up. Returns nil if the device can't be changed, so the key
    /// can be passed through to macOS.
    func bumpVolume(up: Bool, fine: Bool) -> (level: Float, muted: Bool)? {
        if deviceID == 0 { bindDefaultDevice() }
        guard hasVolume else { return nil }
        if up, isMuted { setMuted(false) }
        let step = fine ? Self.fineStep : Self.normalStep
        let next = min(1, max(0, volume + (up ? step : -step)))
        if abs(next - volume) > 0.0005 { setVolume(next) }
        return (volume, isMuted)
    }

    func toggleMute() -> (level: Float, muted: Bool)? {
        if deviceID == 0 { bindDefaultDevice() }
        guard deviceID != 0 else { return nil }
        setMuted(!isMuted)
        return (volume, isMuted)
    }

    func bumpBrightness(up: Bool, fine: Bool) -> Float? {
        if !hasBrightness, let value = DisplayBrightness.get() {
            hasBrightness = true
            brightness = value
        }
        guard hasBrightness else { return nil }
        let step = fine ? Self.fineStep : Self.normalStep
        let next = min(1, max(0, brightness + (up ? step : -step)))
        if DisplayBrightness.set(next) {
            brightness = next
            syncSlider(\.brightnessSlider, Double(next))
            return next
        }
        return nil
    }

    func bumpKeyboard(up: Bool, fine: Bool, toggle: Bool = false) -> Float? {
        if !keyboardChecked {
            keyboardChecked = true
            keyboard = KeyboardBacklight()
        }
        guard let keyboard, let current = keyboard.get() else { return nil }
        hasKeyboardBacklight = true
        let next: Float
        if toggle {
            next = current > 0.01 ? 0 : 1
        } else {
            let step = fine ? Self.fineStep : Self.normalStep
            next = min(1, max(0, current + (up ? step : -step)))
        }
        if keyboard.set(next) {
            keyboardBrightness = next
            syncSlider(\.keyboardSlider, Double(next))
            return next
        }
        return nil
    }

    // MARK: Volume

    func setVolume(_ value: Float) {
        let clamped = min(1, max(0, value))
        guard hasVolume, deviceID != 0, abs(clamped - volume) > 0.005 else { return }
        var newValue = Float32(clamped)
        var address = AudioSystem.volumeAddress
        let size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &newValue)
        if status == 0 {
            volume = clamped
            if isMuted && clamped > 0 { setMuted(false) }
        }
        syncSlider(\.volumeSlider, Double(clamped))
    }

    func setMuted(_ muted: Bool) {
        guard deviceID != 0 else { return }
        var address = AudioSystem.muteAddress
        guard AudioObjectHasProperty(deviceID, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        if status == 0 { isMuted = muted }
    }

    private func bindDefaultDevice() {
        unbindDevice()
        guard let device = AudioSystem.defaultOutputDevice() else {
            hasVolume = false
            return
        }
        deviceID = device
        readVolume()

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            Task { @MainActor in
                self.readVolume()
            }
        }
        var volumeAddress = AudioSystem.volumeAddress
        if AudioObjectHasProperty(device, &volumeAddress) {
            AudioObjectAddPropertyListenerBlock(device, &volumeAddress, DispatchQueue.main, listener)
        }
        var muteAddress = AudioSystem.muteAddress
        if AudioObjectHasProperty(device, &muteAddress) {
            AudioObjectAddPropertyListenerBlock(device, &muteAddress, DispatchQueue.main, listener)
        }
        volumeListener = listener
    }

    private func unbindDevice() {
        if let listener = volumeListener, deviceID != 0 {
            var volumeAddress = AudioSystem.volumeAddress
            AudioObjectRemovePropertyListenerBlock(deviceID, &volumeAddress, DispatchQueue.main, listener)
            var muteAddress = AudioSystem.muteAddress
            AudioObjectRemovePropertyListenerBlock(deviceID, &muteAddress, DispatchQueue.main, listener)
        }
        volumeListener = nil
        deviceID = 0
    }

    private func installDefaultDeviceListener() {
        guard defaultDeviceListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            Task { @MainActor in
                if self.audioMonitoring { self.bindDefaultDevice() }
            }
        }
        var address = AudioSystem.defaultDeviceAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
        defaultDeviceListener = listener
    }

    private func removeDefaultDeviceListener() {
        guard let listener = defaultDeviceListener else { return }
        var address = AudioSystem.defaultDeviceAddress
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
        defaultDeviceListener = nil
    }

    private func readVolume() {
        guard deviceID != 0 else { return }
        if let value = AudioSystem.readVolume(deviceID) {
            if !hasVolume { hasVolume = true }
            if abs(value - volume) > 0.001 { volume = value }
            syncSlider(\.volumeSlider, Double(value))
        } else if hasVolume {
            hasVolume = false
        }
        let muted = AudioSystem.readMute(deviceID)
        if muted != isMuted { isMuted = muted }

        if let reportedVolume, let reportedMute,
           abs(reportedVolume - volume) > 0.001 || reportedMute != isMuted {
            onVolumeChange?(volume, isMuted)
        }
        reportedVolume = volume
        reportedMute = isMuted
    }

    // MARK: Brightness

    func setBrightness(_ value: Float) {
        let clamped = min(1, max(0, value))
        guard hasBrightness, abs(clamped - brightness) > 0.005 else { return }
        if DisplayBrightness.set(clamped) { brightness = clamped }
    }

    func setKeyboardBrightness(_ value: Float) {
        let clamped = min(1, max(0, value))
        guard hasKeyboardBacklight, let keyboard, abs(clamped - keyboardBrightness) > 0.005 else { return }
        if keyboard.set(clamped) { keyboardBrightness = clamped }
    }

    private func syncSlider(_ keyPath: ReferenceWritableKeyPath<SystemControlsService, Double>, _ value: Double) {
        guard abs(self[keyPath: keyPath] - value) > 0.004 else { return }
        syncing = true
        self[keyPath: keyPath] = value
        syncing = false
    }

    private func readBrightness() {
        if let value = DisplayBrightness.get() {
            if !hasBrightness { hasBrightness = true }
            if abs(value - brightness) > 0.001 { brightness = value }
            syncSlider(\.brightnessSlider, Double(value))
            if let reportedBrightness {
                let now = Date()
                // Changes less than 0.4 s apart belong to one "burst" (macOS
                // ramps brightness in small steps after a key press).
                if now.timeIntervalSince(lastBrightnessEvent) > 0.4 { burstBase = reportedBrightness }
                lastBrightnessEvent = now
                let delta = abs(value - reportedBrightness)
                let burstDelta = abs(value - (burstBase ?? reportedBrightness))
                let fromKey = now.timeIntervalSince(lastBrightnessKey) < 1.5
                // A key press moves ~6%; slow auto-brightness drift is ignored.
                if delta > 0.0005 && (fromKey || burstDelta >= 0.05) {
                    onBrightnessChange?(value)
                }
            }
            reportedBrightness = value
        } else if hasBrightness {
            hasBrightness = false
        }
    }

    private func readKeyboard() {
        if let keyboard, let value = keyboard.get() {
            if !hasKeyboardBacklight { hasKeyboardBacklight = true }
            if abs(value - keyboardBrightness) > 0.001 { keyboardBrightness = value }
            syncSlider(\.keyboardSlider, Double(value))
        } else if hasKeyboardBacklight {
            hasKeyboardBacklight = false
        }
    }
}

// MARK: - CoreAudio helpers

enum AudioSystem {
    static var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static var defaultDeviceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = defaultDeviceAddress
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == 0 && device != 0 ? device : nil
    }

    static func readVolume(_ device: AudioObjectID) -> Float? {
        var address = volumeAddress
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return status == 0 ? Float(value) : nil
    }

    static func readMute(_ device: AudioObjectID) -> Bool {
        var address = muteAddress
        guard AudioObjectHasProperty(device, &address) else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return status == 0 && value != 0
    }
}

// MARK: - Display brightness (private DisplayServices, optional)

enum DisplayBrightness {
    private typealias GetFunction = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFunction = @convention(c) (UInt32, Float) -> Int32

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) else {
            return nil
        }
        return dlsym(handle, name)
    }

    /// The built-in display if there is one, otherwise the main display.
    private static func targetDisplay() -> CGDirectDisplayID {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return CGMainDisplayID() }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return CGMainDisplayID() }
        return displays.first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }

    static func get() -> Float? {
        guard let pointer = symbol("DisplayServicesGetBrightness") else { return nil }
        let function = unsafeBitCast(pointer, to: GetFunction.self)
        var value: Float = 0
        return function(targetDisplay(), &value) == 0 ? value : nil
    }

    private typealias RegisterFunction = @convention(c) (UInt32, UnsafeRawPointer?, CFNotificationCallback?) -> Int32

    /// Asks DisplayServices to call us when the built-in display's brightness
    /// changes (keys, Control Center, auto-brightness). Push-based, no polling.
    @MainActor
    static func registerForChanges(observer: SystemControlsService) -> Bool {
        guard let pointer = symbol("DisplayServicesRegisterForBrightnessChangeNotifications") else { return false }
        let function = unsafeBitCast(pointer, to: RegisterFunction.self)
        let context = UnsafeRawPointer(Unmanaged.passUnretained(observer).toOpaque())
        return function(targetDisplay(), context, brightnessChangedCallback) == 0
    }

    static func set(_ value: Float) -> Bool {
        guard let pointer = symbol("DisplayServicesSetBrightness") else { return false }
        let function = unsafeBitCast(pointer, to: SetFunction.self)
        return function(targetDisplay(), value) == 0
    }
}


// MARK: - Keyboard backlight (private CoreBrightness, optional)

/// Talks to CoreBrightness's KeyboardBrightnessClient, looked up at runtime
/// with NSClassFromString. If the class or its methods are missing (Mac
/// without a backlit keyboard, or a future macOS change), init returns nil
/// and the Controls tab hides the slider.
@MainActor
final class KeyboardBacklight {
    private typealias GetFunction = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetFunction = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private let client: NSObject
    private let keyboardID: UInt64
    private let getSelector = NSSelectorFromString("brightnessForKeyboard:")
    private let setSelector = NSSelectorFromString("setBrightness:forKeyboard:")

    init?() {
        if NSClassFromString("KeyboardBrightnessClient") == nil {
            _ = Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework")?.load()
        }
        guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = type.init()
        guard client.responds(to: getSelector), client.responds(to: setSelector) else { return nil }

        var id: UInt64 = 1
        let idsSelector = NSSelectorFromString("copyKeyboardBacklightIDs")
        if client.responds(to: idsSelector),
           let ids = client.perform(idsSelector)?.takeRetainedValue() as? [NSNumber],
           let first = ids.first {
            id = first.uint64Value
        }
        self.client = client
        self.keyboardID = id
        guard get() != nil else { return nil }
    }

    func get() -> Float? {
        let implementation = client.method(for: getSelector)
        let function = unsafeBitCast(implementation, to: GetFunction.self)
        let value = function(client, getSelector, keyboardID)
        guard value.isFinite, value >= 0, value <= 1.0001 else { return nil }
        return min(1, value)
    }

    func set(_ value: Float) -> Bool {
        let implementation = client.method(for: setSelector)
        let function = unsafeBitCast(implementation, to: SetFunction.self)
        return function(client, setSelector, value, keyboardID)
    }
}


/// C callback for DisplayServices brightness notifications. `observer` is the
/// SystemControlsService (it lives for the whole app run).
private func brightnessChangedCallback(_ center: CFNotificationCenter?,
                                       _ observer: UnsafeMutableRawPointer?,
                                       _ name: CFNotificationName?,
                                       _ object: UnsafeRawPointer?,
                                       _ userInfo: CFDictionary?) {
    guard let observer else { return }
    let service = Unmanaged<SystemControlsService>.fromOpaque(observer).takeUnretainedValue()
    Task { @MainActor in
        service.brightnessDidChange()
    }
}
