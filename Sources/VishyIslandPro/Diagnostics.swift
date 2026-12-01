import AppKit

/// Tiny append-only log at ~/Library/Logs/VishyIslandPro.log. Only written on
/// rare events (song change, permission problems), never per frame.
enum AppLog {
    private static let lock = NSLock()

    static func write(_ message: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/VishyIslandPro.log")
        let formatter = ISO8601DateFormatter()
        let line = "\(formatter.string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

/// `Vishy Island Pro.app/Contents/MacOS/VishyIslandPro --diagnose` prints what
/// this Mac supports and exits. It doesn't touch Music or Spotify.
enum Diagnostics {
    @MainActor
    static func run() {
        var lines: [String] = []
        let g = IslandGeometry.current()
        lines.append("notch: \(g.hasNotch ? "yes" : "no")  width=\(Int(g.notchWidth)) height=\(Int(g.notchHeight)) screen=\(Int(g.screenFrame.width))x\(Int(g.screenFrame.height))")

        if let device = AudioSystem.defaultOutputDevice() {
            let volume = AudioSystem.readVolume(device).map { String(format: "%.0f%%", $0 * 100) } ?? "not readable"
            lines.append("volume: \(volume)  muted=\(AudioSystem.readMute(device))")
        } else {
            lines.append("volume: no default output device")
        }

        let brightness = DisplayBrightness.get().map { String(format: "%.0f%%", $0 * 100) } ?? "not available"
        lines.append("display brightness: \(brightness)")

        if let keyboard = KeyboardBacklight() {
            let value = keyboard.get().map { String(format: "%.0f%%", $0 * 100) } ?? "not readable"
            lines.append("keyboard backlight: \(value)")
        } else {
            lines.append("keyboard backlight: not available")
        }

        let battery = BatteryService.read()
        lines.append("battery: \(battery.hasBattery ? "\(battery.percent)% plugged=\(battery.isPluggedIn) charging=\(battery.isCharging)" : "none")")

        let apps = QuickAppsService()
        lines.append("quick apps: \(apps.apps.map { $0.name }.joined(separator: ", "))")

        print(lines.joined(separator: "\n"))
        fflush(stdout)
    }
}
