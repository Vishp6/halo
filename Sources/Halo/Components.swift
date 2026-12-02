import SwiftUI
import AppKit

extension BatteryStatus {
    var tint: Color {
        if isCharging || (isPluggedIn && isCharged) { return .green }
        if percent <= 20 { return .red }
        return .white
    }

    var isLow: Bool { hasBattery && !isPluggedIn && percent <= 20 }

    var stateDescription: String {
        if isPluggedIn && (isCharged || percent >= 100) { return "Fully charged" }
        if isCharging { return "Charging" }
        if isPluggedIn { return "Plugged in, not charging" }
        return "On battery"
    }

    var timeDescription: String? {
        if isCharging {
            if let minutes = minutesToFull { return "\(Format.hoursMinutes(minutes)) until full" }
            return "Calculating time until full..."
        }
        if !isPluggedIn {
            if let minutes = minutesToEmpty { return "\(Format.hoursMinutes(minutes)) remaining" }
            return "Calculating time remaining..."
        }
        return nil
    }
}

/// Album art with a crossfade when the song (key) changes.
@MainActor
struct ArtworkView: View {
    let image: NSImage?
    var size: CGFloat
    var cornerRadius: CGFloat
    var key: String = ""

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .id(key)
                    .transition(.opacity)
            } else {
                ZStack {
                    LinearGradient(colors: [Color.pink.opacity(0.85), Color.purple.opacity(0.85)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(Color.white)
                }
                .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

@MainActor
struct ActivityIcon: View {
    let activity: LiveActivity
    let size: CGFloat

    var body: some View {
        if let artwork = activity.artwork {
            ArtworkView(image: artwork, size: size, cornerRadius: size * 0.25)
        } else {
            ZStack {
                Circle().fill(activity.tint.opacity(0.2))
                Image(systemName: activity.symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(activity.tint)
            }
            .frame(width: size, height: size)
        }
    }
}

/// Equalizer bars. The motion is a set of looping Core Animation keyframe
/// animations (cubic-smoothed, different length per bar), so the window
/// server renders it at full display rate and the app itself does no
/// per-frame work. Animations are removed (zero cost) whenever `isPlaying`
/// is false, which the caller sets when music is paused or the island
/// can't be seen.
@MainActor
struct WaveformView: NSViewRepresentable {
    let isPlaying: Bool
    var color: NSColor = .white

    func makeNSView(context: Context) -> WaveformLayerView {
        WaveformLayerView(frame: NSRect(x: 0, y: 0, width: 25, height: 18))
    }

    func updateNSView(_ view: WaveformLayerView, context: Context) {
        view.update(playing: isPlaying, color: color)
    }
}

final class WaveformLayerView: NSView {
    private var bars: [CALayer] = []
    private var playing = false
    private static let barWidth: CGFloat = 3
    private static let count = 5
    /// Normalized heights per bar; each bar loops through its own pattern.
    private static let patterns: [[CGFloat]] = [
        [0.35, 0.9, 0.5, 1.0, 0.3, 0.75, 0.45, 0.35],
        [0.7, 0.4, 1.0, 0.55, 0.85, 0.3, 0.95, 0.7],
        [0.5, 1.0, 0.35, 0.8, 0.6, 1.0, 0.4, 0.5],
        [0.9, 0.45, 0.75, 0.3, 1.0, 0.6, 0.8, 0.9],
        [0.4, 0.7, 0.95, 0.5, 0.65, 0.35, 0.85, 0.4]
    ]
    private static let durations: [CFTimeInterval] = [1.9, 1.6, 2.2, 1.75, 2.05]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        for _ in 0..<WaveformLayerView.count {
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.cgColor
            bar.cornerRadius = WaveformLayerView.barWidth / 2
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 25, height: 18) }

    override func layout() {
        super.layout()
        layoutBars()
    }

    private func layoutBars() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let count = CGFloat(WaveformLayerView.count)
        let width = WaveformLayerView.barWidth
        let spacing = max(1, (bounds.width - count * width) / (count - 1))
        let restHeight = max(width, bounds.height * 0.2)
        for (index, bar) in bars.enumerated() {
            let x = CGFloat(index) * (width + spacing) + width / 2
            bar.position = CGPoint(x: x, y: bounds.midY)
            if bar.animation(forKey: "wave") == nil {
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: restHeight)
            } else {
                bar.bounds.size.width = width
            }
        }
        CATransaction.commit()
        if playing { restartAnimations() }
    }

    func update(playing: Bool, color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cgColor = color.cgColor
        for bar in bars { bar.backgroundColor = cgColor }
        CATransaction.commit()

        guard playing != self.playing else { return }
        self.playing = playing
        if playing {
            restartAnimations()
        } else {
            stopAnimations()
        }
    }

    private func restartAnimations() {
        let height = max(bounds.height, 1)
        for (index, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "wave")
            let pattern = WaveformLayerView.patterns[index % WaveformLayerView.patterns.count]
            let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
            animation.values = pattern.map { max(WaveformLayerView.barWidth, $0 * height) }
            animation.calculationMode = .cubic
            animation.duration = WaveformLayerView.durations[index % WaveformLayerView.durations.count]
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            animation.beginTime = CACurrentMediaTime() - Double(index) * 0.37
            bar.add(animation, forKey: "wave")
        }
    }

    private func stopAnimations() {
        let rest = max(WaveformLayerView.barWidth, bounds.height * 0.2)
        for bar in bars {
            let current = bar.presentation()?.bounds.size.height ?? rest
            bar.removeAnimation(forKey: "wave")
            bar.bounds.size.height = current
            let settle = CABasicAnimation(keyPath: "bounds.size.height")
            settle.fromValue = current
            settle.toValue = rest
            settle.duration = 0.35
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.bounds.size.height = rest
            CATransaction.commit()
            bar.add(settle, forKey: "settle")
        }
    }
}

/// Single-line text that scrolls smoothly when it doesn't fit, with a pause
/// at the start of each loop. The timeline only runs while scrolling is
/// needed and the island is visible.
@MainActor
struct MarqueeText: View {
    let text: String
    let size: CGFloat
    var weight: Font.Weight = .semibold
    var nsWeight: NSFont.Weight = .semibold
    let animate: Bool

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width
            let textWidth = ceil((text as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: nsWeight)
            ]).width) + 2
            if textWidth <= available {
                Text(text)
                    .font(.system(size: size, weight: weight))
                    .lineLimit(1)
                    .frame(width: available, alignment: .leading)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !animate)) { timeline in
                    let gap: CGFloat = 40
                    let cycle = textWidth + gap
                    let speed: CGFloat = 30
                    let hold = 1.8
                    let period = Double(cycle / speed) + hold
                    let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
                    let offset = phase < hold ? 0 : CGFloat(phase - hold) * speed
                    HStack(spacing: gap) {
                        Text(text)
                        Text(text)
                    }
                    .font(.system(size: size, weight: weight))
                    .lineLimit(1)
                    .fixedSize()
                    .offset(x: -offset)
                    .frame(width: available, alignment: .leading)
                }
                .clipped()
                .mask(
                    LinearGradient(stops: [
                        Gradient.Stop(color: .clear, location: 0),
                        Gradient.Stop(color: .black, location: 0.04),
                        Gradient.Stop(color: .black, location: 0.9),
                        Gradient.Stop(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                )
            }
        }
        .frame(height: ceil(size * 1.32))
    }
}

/// Progress bar you can drag to seek. It grows a little while dragging.
@MainActor
struct ScrubBar: View {
    let fraction: Double
    let tint: Color
    let onSeek: (Double) -> Void

    @GestureState private var dragFraction: Double? = nil

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let shown = min(max(dragFraction ?? fraction, 0), 1)
            let active = dragFraction != nil
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule()
                    .fill(tint)
                    .frame(width: max(active ? 8 : 5, width * CGFloat(shown)))
            }
            .frame(height: active ? 8 : 5)
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragFraction) { value, state, _ in
                        state = Double(min(max(value.location.x / width, 0), 1))
                    }
                    .onEnded { value in
                        onSeek(Double(min(max(value.location.x / width, 0), 1)))
                    }
            )
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: active)
        }
        .frame(height: 14)
    }
}

/// Springy press feedback for icon buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

@MainActor
struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule()
                    .fill(Color.white)
                    .frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}

@MainActor
struct BatteryGlyph: View {
    let percent: Int
    var charging: Bool = false
    var width: CGFloat = 22

    var body: some View {
        let height = width * 0.48
        let pad = max(1.5, width * 0.07)
        let fraction = CGFloat(max(0, min(100, percent))) / 100
        HStack(spacing: max(1, width * 0.04)) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.28, style: .continuous)
                    .stroke(Color.white.opacity(0.45), lineWidth: max(1, width * 0.04))
                RoundedRectangle(cornerRadius: height * 0.16, style: .continuous)
                    .fill(fillColor)
                    .frame(width: max(1.5, (width - 2 * pad) * fraction))
                    .padding(pad)
            }
            .frame(width: width, height: height)
            .overlay {
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: height * 0.75, weight: .bold))
                        .foregroundStyle(Color.white)
                        .shadow(color: Color.black.opacity(0.6), radius: 1)
                }
            }
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.45))
                .frame(width: max(1.5, width * 0.06), height: height * 0.36)
        }
    }

    private var fillColor: Color {
        if charging { return .green }
        if percent <= 20 { return .red }
        return .white
    }
}

@MainActor
struct ControlButton: View {
    let symbol: String
    var size: CGFloat = 14
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .id(symbol)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
                .frame(width: size * 2.1, height: size * 1.7)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: symbol)
    }
}

@MainActor
struct PillButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .white
    var highlighted: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(tint.opacity(highlighted ? 0.32 : 0.14)))
            .foregroundStyle(tint)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}
