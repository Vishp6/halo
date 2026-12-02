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
    static let satelliteSize: CGFloat = 22
    static let satelliteGap: CGFloat = 8
    static let satelliteHitPadding: CGFloat = 6

    /// Screen rectangles of every satellite, used for hit testing.
    func satelliteScreenRects() -> [CGRect] {
        satelliteFrames().map(\.1)
    }

    /// The pill plus every satellite, with a little padding.
    func hitTestRect() -> CGRect {
        var rect = pillScreenRect().insetBy(dx: -4, dy: -4)
        let pad = IslandModel.satelliteHitPadding
        if let morph = circleMorphScreenRect() {
            rect = rect.union(morph.insetBy(dx: -4, dy: -4))
        }
        if !isExpanded {
            for r in satelliteScreenRects() { rect = rect.union(r.insetBy(dx: -pad, dy: -pad)) }
        }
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
        let pad = IslandModel.satelliteHitPadding
        return satelliteFrames().last { item, rect in
            if item.id == focusedSatellite?.id, expandFromCircle != nil { return false }
            return rect.insetBy(dx: -pad, dy: -pad).contains(screenPoint)
        }?.0
    }

    func tab(for item: IslandSatellite) -> IslandTab {
        switch item.kind {
        case .focus, .timer: return .timer
        case .progress, .calendar, .ride, .sports, .flight, .bluetooth,
             .privacyMic, .privacyCamera, .privacyScreen:
            return .activity
        }
    }

    /// Clicking a satellite opens that activity's own expanded panel,
    /// spring-morphing out of the circle itself. Reduce Motion just fades.
    func selectSatellite(_ item: IslandSatellite) {
        AppLog.write("island: opened \(item.title) from its circle")
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            expandFromCircle = nil
            withAnimation(.easeInOut(duration: 0.22)) {
                expand(tab: tab(for: item), satellite: item)
            }
            return
        }
        let rect = satelliteFrames().first(where: { $0.0.id == item.id })?.1
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            focusedSatellite = item
            expandFromCircle = rect
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                withAnimation(IslandModel.circleMorphAnimation) {
                    self.expand(tab: self.tab(for: item), satellite: item)
                }
            }
        }
    }
}

/// One standalone circle beside the notch.
struct SatelliteView: View {
    let item: IslandSatellite
    var diameter: CGFloat = IslandModel.satelliteSize
    var highlighted = false

    var body: some View {
        let color = Color(nsColor: item.tint)
        let pad = IslandModel.satelliteHitPadding
        ZStack {
            Circle().fill(Color.black)
            // Flat track — no glow, blur or shadow.
            Circle().stroke(color.opacity(0.28), lineWidth: 1)
            if let progress = item.progress {
                Circle()
                    .trim(from: 0, to: max(0.03, min(1, progress)))
                    .stroke(color, style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: item.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(highlighted ? 1.08 : 1)
        .animation(.easeOut(duration: 0.12), value: highlighted)
        .padding(pad)
        .contentShape(Circle())
        .help(item.subtitle.isEmpty ? item.title : "\(item.title): \(item.subtitle)")
        .accessibilityLabel(item.title)
    }

}
