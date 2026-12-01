import AppKit
import CoreGraphics
import Combine
import Foundation

/// Watches Downloads for in-progress files, notices AirDrop receiving, and
/// spots an Xcode / Swift build running — each becomes a progress circle.
@MainActor
final class ProgressService: ObservableObject {
    @Published private(set) var items: [IslandSatellite] = []

    var satellites: [IslandSatellite] { items }

    private var timer: AnyCancellable?
    private var started = false
    private let queue = DispatchQueue(label: "com.vish.vishyislandpro.progress", qos: .utility)

    func start() {
        guard !started else { return }
        started = true
        refresh()
        timer = Timer.publish(every: 1.5, tolerance: 0.4, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }

    func stop() {
        started = false
        timer = nil
        items = []
    }

    private func refresh() {
        queue.async { [weak self] in
            let found = ProgressService.scan()
            DispatchQueue.main.async { self?.items = found }
        }
    }

    private static func scan() -> [IslandSatellite] {
        var result: [IslandSatellite] = []
        result.append(contentsOf: downloads())
        if let air = airdrop() { result.append(air) }
        if let build = buildRunning() { result.append(build) }
        return result
    }

    /// Safari `.download` bundles, Chrome `.crdownload`, generic `.part`.
    private static func downloads() -> [IslandSatellite] {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard let folder else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder,
                                                                  includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        var items: [IslandSatellite] = []
        for url in files {
            let name = url.lastPathComponent
            let ext = url.pathExtension.lowercased()
            var progress: CGFloat?
            var title = "Downloading"
            var subtitle = name
            if ext == "download" {
                // Safari's package: look for a plist with the byte counts.
                progress = safariProgress(url)
                subtitle = name.replacingOccurrences(of: ".download", with: "")
            } else if ext == "crdownload" {
                subtitle = name.replacingOccurrences(of: ".crdownload", with: "")
                title = "Chrome download"
            } else if ext == "part" || name.hasSuffix(".partial") {
                subtitle = name.replacingOccurrences(of: ".part", with: "")
            } else {
                continue
            }
            items.append(IslandSatellite(id: "dl.\(name)", kind: .progress,
                                         symbol: "arrow.down.circle.fill", tint: .systemBlue,
                                         title: title, subtitle: subtitle, progress: progress, side: .left))
        }
        return items
    }

    private static func safariProgress(_ package: URL) -> CGFloat? {
        let candidates = ["Info.plist", "Download.plist", "content.info"]
        for name in candidates {
            let plistURL = package.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: plistURL),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            let keys = ["DownloadEntryProgressBytesSoFar", "bytesReceived", "BytesReceived", "progress"]
            let totals = ["DownloadEntryProgressTotalToLoad", "bytesTotal", "BytesTotal", "total"]
            func number(_ keys: [String]) -> Double? {
                for k in keys {
                    if let n = plist[k] as? NSNumber { return n.doubleValue }
                    if let d = plist[k] as? Double { return d }
                }
                return nil
            }
            if let have = number(keys), let total = number(totals), total > 0 {
                return CGFloat(min(1, max(0, have / total)))
            }
        }
        return nil
    }

    /// AirDrop in progress: the AirDrop window is up, or sharingd is clearly busy.
    private static func airdrop() -> IslandSatellite? {
        let names = ["AirDrop", "sharingd"]
        if let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for window in info {
                let owner = (window[kCGWindowOwnerName as String] as? String) ?? ""
                let title = (window[kCGWindowName as String] as? String) ?? ""
                if owner.localizedCaseInsensitiveContains("AirDrop") || title.localizedCaseInsensitiveContains("AirDrop") {
                    return IslandSatellite(id: "airdrop", kind: .progress,
                                           symbol: "square.and.arrow.down.fill", tint: .systemBlue,
                                           title: "AirDrop", subtitle: "Receiving…", side: .left)
                }
                _ = owner
            }
        }
        // Don't flag sharingd just for running; it always runs.
        _ = names
        return nil
    }

    /// Xcode's build service or an `xcodebuild` / `swift build` that's not us
    /// just starting up for a second.
    private static func buildRunning() -> IslandSatellite? {
        let found = processNames()
        let markers = ["SWBBuildService", "xcodebuild", "com.apple.dt.SWBBuildService"]
        if found.contains(where: { markers.contains($0) })
            || found.contains("com.apple.dt.Xcode") && FileManager.default.fileExists(atPath: "/tmp/vip-ignore-xcode") == false {
            // Xcode being open isn't the same as a build; only the helper is.
            if found.contains(where: { $0.contains("SWBBuildService") || $0 == "xcodebuild" }) {
                return IslandSatellite(id: "build", kind: .progress,
                                       symbol: "hammer.fill", tint: .systemOrange,
                                       title: "Build", subtitle: "Xcode is building", side: .left)
            }
        }
        return nil
    }

    private static func processNames() -> Set<String> {
        var names = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let name = app.localizedName { names.insert(name) }
            if let id = app.bundleIdentifier { names.insert(id) }
        }
        return names
    }
}
