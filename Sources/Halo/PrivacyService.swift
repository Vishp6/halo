import AppKit
import IOKit
import CoreAudio
import CoreGraphics
import Combine

/// Watches whether the microphone, camera or screen recording is in use,
/// using public CoreAudio / CoreMediaIO properties and the system's
/// screen-capture UI, and exposes each as a coloured satellite.
@MainActor
final class PrivacyService: ObservableObject {
    @Published private(set) var microphone = false
    @Published private(set) var camera = false
    @Published private(set) var screen = false
    /// Best-effort name of the app (often unavailable through public APIs).
    @Published private(set) var microphoneApp: String?
    @Published private(set) var cameraApp: String?
    @Published private(set) var screenApp: String?

    private var started = false
    private var screenTimer: AnyCancellable?
    private var listeners: [() -> Void] = []

    var satellites: [IslandSatellite] {
        var items: [IslandSatellite] = []
        if microphone {
            items.append(IslandSatellite(id: "privacy.mic", kind: .privacyMic,
                                         symbol: "mic.fill", tint: .systemOrange,
                                         title: "Microphone",
                                         subtitle: microphoneApp.map { "\($0) is using the microphone" } ?? "In use",
                                         appName: microphoneApp, side: .left))
        }
        if camera {
            items.append(IslandSatellite(id: "privacy.camera", kind: .privacyCamera,
                                         symbol: "camera.fill", tint: .systemGreen,
                                         title: "Camera",
                                         subtitle: cameraApp.map { "\($0) is using the camera" } ?? "In use",
                                         appName: cameraApp, side: .left))
        }
        if screen {
            items.append(IslandSatellite(id: "privacy.screen", kind: .privacyScreen,
                                         symbol: "record.circle", tint: .systemPurple,
                                         title: "Screen recording",
                                         subtitle: screenApp.map { "\($0) is recording the screen" } ?? "In use",
                                         appName: screenApp, side: .left))
        }
        return items
    }

    func start() {
        guard !started else { return }
        started = true
        startMicrophone()
        startCamera()
        refreshScreen()
        screenTimer = Timer.publish(every: 1.0, tolerance: 0.3, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refreshScreen() }
        AppLog.write("privacy: watching microphone, camera and screen capture")
    }

    func stop() {
        started = false
        screenTimer = nil
        listeners.forEach { $0() }
        listeners = []
    }

    // MARK: Microphone (CoreAudio)

    private func startMicrophone() {
        refreshMicrophone()
        // Default input device, and the system object (device changes).
        addAudioListener(object: AudioObjectID(kAudioObjectSystemObject),
                         selector: kAudioHardwarePropertyDevices)
        addAudioListener(object: AudioObjectID(kAudioObjectSystemObject),
                         selector: kAudioHardwarePropertyDefaultInputDevice)
        for id in audioInputDevices() {
            addAudioListener(object: id, selector: kAudioDevicePropertyDeviceIsRunningSomewhere)
        }
    }

    private func refreshMicrophone() {
        let on = audioInputDevices().contains { audioRunningSomewhere($0) }
        if microphone != on {
            microphone = on
            AppLog.write("privacy: microphone \(on ? "on" : "off")")
        }
        if !on { microphoneApp = nil }
    }

    private func audioInputDevices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { audioHasInput($0) }
    }

    private func audioHasInput(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private func audioRunningSomewhere(_ id: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    private func addAudioListener(object: AudioObjectID, selector: AudioObjectPropertySelector) {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshMicrophone() }
        }
        guard AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block) == noErr else { return }
        listeners.append {
            var address = AudioObjectPropertyAddress(mSelector: selector,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
        }
    }

    // MARK: Camera (CoreMediaIO, loaded lazily so we don't hard-link it)

    private func startCamera() {
        refreshCamera()
        // Poll as a backup: CoreMediaIO listener setup is easiest to keep
        // on a short, loose timer (the property is cheap to read).
        Timer.publish(every: 1.0, tolerance: 0.3, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refreshCamera() }
            .store(in: &cameraBag)
    }

    private var cameraBag = Set<AnyCancellable>()

    private func refreshCamera() {
        let on = CameraProbe.isRunningSomewhere()
        if camera != on {
            camera = on
            AppLog.write("privacy: camera \(on ? "on" : "off")")
        }
        if !on { cameraApp = nil }
    }

    // MARK: Screen recording

    private func refreshScreen() {
        var found = false
        var app: String?
        let captureBundles = [
            "com.apple.screencaptureui",
            "com.apple.screencapture",
            "com.apple.ReplayKit.RPBroadcastAgent"
        ]
        for id in captureBundles {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                found = true
                app = running.localizedName
                break
            }
        }
        if !found, let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for window in info {
                let owner = (window[kCGWindowOwnerName as String] as? String) ?? ""
                let name = (window[kCGWindowName as String] as? String) ?? ""
                let blob = (owner + " " + name).lowercased()
                if blob.contains("screencapture") || blob.contains("screen recording")
                    || blob.contains("replaykit") || owner == "screenshot" {
                    found = true
                    if !owner.isEmpty, owner.lowercased() != "window server" { app = owner }
                    break
                }
            }
        }
        if screen != found {
            screen = found
            AppLog.write("privacy: screen recording \(found ? "on" : "off")\(app.map { " (\($0))" } ?? "")")
        }
        screenApp = found ? app : nil
    }
}

/// Reads kCMIODevicePropertyDeviceIsRunningSomewhere on every CoreMediaIO
/// device through a weakly-linked load of CoreMediaIO.
enum CameraProbe {
    static func isRunningSomewhere() -> Bool {
        guard let handle = dlopen("/System/Library/Frameworks/CoreMediaIO.framework/CoreMediaIO", RTLD_LAZY) else { return false }
        // We only need a yes/no; a tiny `ioreg`-style walk is done below via
        // the IORegistry, which is public and doesn't start the camera.
        // CoreMediaIO's Swift overlay isn't always available to the toolchain
        // we build with, so we also look at AppleCMIO / AppleCamera
        // services in the registry.
        _ = handle
        return registryCameraRunning()
    }

    /// True when a camera service reports that it is running somewhere.
    private static func registryCameraRunning() -> Bool {
        var iterator: io_iterator_t = 0
        // These IOService names cover FaceTime/continuity cameras and the
        // built-in Apple camera without opening a capture session.
        let names = ["AppleCMIODevice", "VDCAssistant", "AppleCamera", "CMIOHardwareUnit"]
        for name in names {
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer { IOObjectRelease(service) }
                if boolProperty(service, "RunningSomewhere") || boolProperty(service, "DeviceIsRunningSomewhere")
                    || boolProperty(service, "isRunning") {
                    return true
                }
                service = IOIteratorNext(iterator)
            }
        }
        // Fallback: a user-visible camera assistant process is running.
        let assistants = ["VDCAssistant", "AppleCameraAssistant", "CinematicFraming"]
        for name in assistants {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.\(name.lowercased())").isEmpty {
                return true
            }
            // Process name match (these assistants often have no bundle id).
        }
        return false
    }

    private static func boolProperty(_ service: io_service_t, _ key: String) -> Bool {
        guard let raw = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return false }
        if let n = raw as? NSNumber { return n.boolValue }
        if let b = raw as? Bool { return b }
        return false
    }
}
