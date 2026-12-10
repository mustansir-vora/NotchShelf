import SwiftUI

/// The notch outline: concave "ears" where it meets the top of the screen and rounded
/// bottom corners. With `earRadius == 0` it becomes a rounded rectangle (the pill used on
/// Macs without a notch).
struct NotchShape: Shape {
    var earRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(earRadius, bottomRadius) }
        set {
            earRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = max(0, min(earRadius, rect.width / 4))
        let bottom = max(0, min(bottomRadius, rect.height / 2, (rect.width - 2 * ear) / 2))

        if ear < 0.5 {
            return Path(roundedRect: rect, cornerRadius: bottom, style: .continuous)
        }

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
                          control: CGPoint(x: rect.minX + ear, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX + ear + bottom, y: rect.maxY),
                          control: CGPoint(x: rect.minX + ear, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - ear - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - ear, y: rect.maxY - bottom),
                          control: CGPoint(x: rect.maxX - ear, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                          control: CGPoint(x: rect.maxX - ear, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// Native blurred background for floating windows.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}

/// Small animated equalizer shown while music plays.
struct AudioBars: View {
    var playing: Bool
    var color: Color = .white
    var barCount = 4

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10.0, paused: !playing)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<barCount, id: \.self) { index in
                    let phase = Double(index) * 1.7
                    let speed = 5.0 + Double(index) * 1.3
                    let height = playing ? 4 + 10 * abs(sin(t * speed / 2 + phase)) : 3
                    Capsule()
                        .fill(color)
                        .frame(width: 3, height: height)
                        .animation(.easeInOut(duration: 0.1), value: height)
                }
            }
            .frame(height: 16)
        }
    }
}

extension NSImage {
    /// Average colour of the image, used to tint the equalizer to the album art.
    var averageColor: NSColor? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var color = NSColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                            blue: CGFloat(pixel[2]) / 255, alpha: 1)
        // Keep it bright enough to read on black.
        if let hsb = color.usingColorSpace(.deviceRGB) {
            color = NSColor(hue: hsb.hueComponent, saturation: min(1, hsb.saturationComponent * 1.2),
                            brightness: max(0.75, hsb.brightnessComponent), alpha: 1)
        }
        return color
    }
}
