import AppKit
import SwiftUI

/// The colour a notification glows in: Messages and calls green, other apps
/// the dominant colour of their icon (cached per app).
enum NotificationTint {
    @MainActor private static var cache: [String: NSColor] = [:]

    @MainActor
    static func color(for item: IslandNotification) -> NSColor {
        if item.kind == .message || item.kind == .call { return .systemGreen }
        let key = item.bundleID ?? item.appName
        if let hit = cache[key] { return hit }
        let color = item.icon.flatMap(dominant) ?? NSColor(white: 0.85, alpha: 1)
        cache[key] = color
        return color
    }

    /// Most common saturated hue in a 24×24 render of the icon, brightened a
    /// little so it reads as a glow. Nil for grey/monochrome icons.
    static func dominant(_ image: NSImage) -> NSColor? {
        let side = 24
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return nil }

        let binCount = 12
        var weight = [Double](repeating: 0, count: binCount)
        var red = weight, green = weight, blue = weight
        for i in 0..<(side * side) {
            let a = Double(data[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            let r = Double(data[i * 4]) / 255 / a
            let g = Double(data[i * 4 + 1]) / 255 / a
            let b = Double(data[i * 4 + 2]) / 255 / a
            let maxC = max(r, g, b), minC = min(r, g, b)
            let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
            guard saturation > 0.25, maxC > 0.2 else { continue }
            var hue: Double
            let d = maxC - minC
            if maxC == r { hue = (g - b) / d } else if maxC == g { hue = 2 + (b - r) / d } else { hue = 4 + (r - g) / d }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let bin = min(binCount - 1, Int(hue * Double(binCount)))
            let w = saturation * maxC
            weight[bin] += w
            red[bin] += r * w
            green[bin] += g * w
            blue[bin] += b * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 4 else { return nil }
        let color = NSColor(deviceRed: red[best] / weight[best], green: green[best] / weight[best],
                            blue: blue[best] / weight[best], alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, alpha: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &v, alpha: &alpha)
        return NSColor(deviceHue: h, saturation: max(s, 0.55), brightness: max(v, 0.9), alpha: 1)
    }
}

/// Notification content arriving: a slight blur and scale that clears as it
/// fades in (after the shape has started to grow).
struct PopContentModifier: ViewModifier {
    var amount: CGFloat

    func body(content: Content) -> some View {
        content
            .blur(radius: 6 * amount)
            .opacity(Double(1 - amount))
            .scaleEffect(1 - 0.05 * amount, anchor: .top)
    }
}

extension AnyTransition {
    @MainActor
    static var notificationContent: AnyTransition {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return .opacity.animation(.easeInOut(duration: 0.2))
        }
        return .asymmetric(
            insertion: .modifier(active: PopContentModifier(amount: 1), identity: PopContentModifier(amount: 0))
                .animation(.easeOut(duration: 0.28).delay(0.09)),
            removal: .opacity.animation(.easeIn(duration: 0.12)))
    }
}
