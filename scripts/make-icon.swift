// Draws the app icon and writes an .iconset folder. Usage: swift make-icon.swift <output.iconset>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func drawIcon(pixels: Int) -> Data? {
    let size = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = size * 0.1
    let body = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let squircle = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)

    // Background gradient
    NSGradient(colors: [NSColor(red: 0.16, green: 0.17, blue: 0.24, alpha: 1),
                        NSColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1)])?.draw(in: squircle, angle: -90)

    // The notch at the top edge
    let notchWidth = body.width * 0.42
    let notchHeight = body.height * 0.13
    let notch = NSBezierPath(roundedRect: NSRect(x: body.midX - notchWidth / 2, y: body.maxY - notchHeight,
                                                 width: notchWidth, height: notchHeight * 1.6),
                             xRadius: notchHeight * 0.55, yRadius: notchHeight * 0.55)
    NSGraphicsContext.current?.saveGraphicsState()
    squircle.addClip()
    NSColor.black.setFill()
    notch.fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    // Tray symbol
    let config = NSImage.SymbolConfiguration(pointSize: body.width * 0.42, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let tinted = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            NSGradient(colors: [NSColor(red: 0.45, green: 0.78, blue: 1, alpha: 1),
                                NSColor(red: 0.62, green: 0.45, blue: 1, alpha: 1)])?
                .draw(in: rect, angle: -90)
            return true
        }
        // Use the symbol as a mask for the gradient.
        let masked = NSImage(size: symbol.size, flipped: false) { rect in
            tinted.draw(in: rect)
            symbol.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
        let symbolSize = symbol.size
        let origin = NSPoint(x: body.midX - symbolSize.width / 2, y: body.midY - symbolSize.height / 2 - body.height * 0.05)
        masked.draw(in: NSRect(origin: origin, size: symbolSize))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, pixels) in sizes {
    if let data = drawIcon(pixels: pixels) {
        try data.write(to: output.appendingPathComponent("\(name).png"))
    }
}
