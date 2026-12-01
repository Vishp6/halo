import AppKit
import SwiftUI

/// A small circle that sits beside the notch, like the iPhone Dynamic
/// Island's split bubble: privacy dots, a running timer, a download, and so on.
struct IslandSatellite: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case focus, timer
        case privacyMic, privacyCamera, privacyScreen
        case progress
        case calendar
        case ride, sports, flight
        case bluetooth
    }

    var id: String
    var kind: Kind
    var symbol: String
    var tint: NSColor
    var title: String
    var subtitle: String
    var progress: CGFloat? = nil
    var appName: String? = nil
    /// Preferred side of the notch. Privacy and progress on the left;
    /// timer, calendar and live activities on the right.
    var side: Side = .right
    enum Side { case left, right }
}

extension IslandModel {
    static let satelliteSize: CGFloat = 30
    static let satelliteGap: CGFloat = 6

    /// Screen rectangles of every satellite, used for hit testing.
    func satelliteScreenRects() -> [CGRect] {
        satelliteFrames().map(\.1)
    }

    /// The pill plus every satellite, with a little padding.
    func hitTestRect() -> CGRect {
        var rect = pillScreenRect().insetBy(dx: -4, dy: -4)
        for r in satelliteScreenRects() { rect = rect.union(r.insetBy(dx: -4, dy: -4)) }
        return rect
    }

    /// Frames in screen coordinates, in drawing order.
    func satelliteFrames() -> [(IslandSatellite, CGRect)] {
        guard !satellites.isEmpty else { return [] }
        let g = geometry
        let pill = displayedSize
        let size = IslandModel.satelliteSize
        let gap = IslandModel.satelliteGap
        let y = g.screenFrame.maxY - g.topOffset - size - max(0, (g.compactHeight - size) / 2)
        let leftItems = satellites.filter { $0.side == .left }
        let rightItems = satellites.filter { $0.side == .right }
        var result: [(IslandSatellite, CGRect)] = []
        var leftX = g.centerX - pill.width / 2 - gap - size
        for item in leftItems.reversed() {
            result.insert((item, CGRect(x: leftX, y: y, width: size, height: size)), at: 0)
            leftX -= size + gap
        }
        var rightX = g.centerX + pill.width / 2 + gap
        for item in rightItems {
            result.append((item, CGRect(x: rightX, y: y, width: size, height: size)))
            rightX += size + gap
        }
        return result
    }

    func satellite(at screenPoint: NSPoint) -> IslandSatellite? {
        satelliteFrames().last { $0.1.insetBy(dx: -4, dy: -4).contains(screenPoint) }?.0
    }

    /// Clicking a satellite opens the matching tab, or a short live activity.
    func selectSatellite(_ item: IslandSatellite) {
        switch item.kind {
        case .focus, .timer:
            selectedTab = .timer
            expand()
        case .progress, .calendar, .ride, .sports, .flight, .bluetooth,
             .privacyMic, .privacyCamera, .privacyScreen:
            post(LiveActivity(symbol: item.symbol, tint: Color(nsColor: item.tint),
                              title: item.title, subtitle: item.subtitle.isEmpty ? (item.appName ?? "") : item.subtitle))
        }
    }
}

/// One standalone circle beside the notch.
struct SatelliteView: View {
    let item: IslandSatellite
    var diameter: CGFloat = IslandModel.satelliteSize

    var body: some View {
        let color = Color(nsColor: item.tint)
        ZStack {
            Circle().fill(Color.black)
            // Quiet track so the circle reads as a bubble, not a glowing halo.
            Circle().stroke(color.opacity(0.22), lineWidth: 1.25)
            if let progress = item.progress {
                Circle()
                    .trim(from: 0, to: max(0.03, min(1, progress)))
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: item.symbol)
                .font(.system(size: diameter * 0.34, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: diameter, height: diameter)
        .help(item.subtitle.isEmpty ? item.title : "\(item.title): \(item.subtitle)")
        .accessibilityLabel(item.title)
    }

}
