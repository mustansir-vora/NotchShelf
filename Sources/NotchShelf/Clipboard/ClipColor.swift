import AppKit
import SwiftUI

/// A colour written as text: #RGB, #RGBA, #RRGGBB, #RRGGBBAA, rgb()/rgba() or hsl()/hsla(),
/// with commas or CSS's space-and-slash form. Components are 0…1.
struct ClipColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init?(parsing raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("#") {
            guard let color = Self.hex(String(text.dropFirst())) else { return nil }
            self = color
        } else if let open = text.firstIndex(of: "("), text.hasSuffix(")") {
            let function = String(text[..<open])
            let inner = text[text.index(after: open)..<text.index(before: text.endIndex)]
            let parts = inner.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: ",", with: " ")
                .split(separator: " ").map(String.init)
            guard parts.count == 3 || parts.count == 4 else { return nil }
            let alpha = parts.count == 4 ? Self.fraction(parts[3]) : 1
            guard let alpha else { return nil }
            switch function {
            case "rgb", "rgba":
                let channels = parts.prefix(3).map { Self.channel($0) }
                guard let r = channels[0], let g = channels[1], let b = channels[2] else { return nil }
                self.init(red: r, green: g, blue: b, alpha: alpha)
            case "hsl", "hsla":
                guard let hue = Double(parts[0].replacingOccurrences(of: "deg", with: "")),
                      parts[1].hasSuffix("%"), parts[2].hasSuffix("%"),
                      let saturation = Self.fraction(parts[1]), let lightness = Self.fraction(parts[2]) else { return nil }
                let (r, g, b) = Self.rgb(hue: hue, saturation: saturation, lightness: lightness)
                self.init(red: r, green: g, blue: b, alpha: alpha)
            default:
                return nil
            }
        } else {
            return nil
        }
    }

    private static func hex(_ digits: String) -> ClipColor? {
        guard [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        let expanded = digits.count <= 4 ? digits.map { "\($0)\($0)" }.joined() : digits
        guard let value = UInt64(expanded, radix: 16) else { return nil }
        let hasAlpha = expanded.count == 8
        func byte(_ index: Int) -> Double {
            let shift = UInt64((hasAlpha ? 3 - index : 2 - index) * 8)
            return Double((value >> shift) & 0xFF) / 255
        }
        return ClipColor(red: byte(0), green: byte(1), blue: byte(2), alpha: hasAlpha ? byte(3) : 1)
    }

    /// "255" → 1, "50%" → 0.5. Nil when out of range.
    private static func channel(_ text: String) -> Double? {
        if text.hasSuffix("%") { return fraction(text) }
        guard let value = Double(text), (0...255).contains(value) else { return nil }
        return value / 255
    }

    /// "0.5" or "50%" → 0.5. Nil when out of range.
    private static func fraction(_ text: String) -> Double? {
        let value: Double?
        if text.hasSuffix("%") {
            value = Double(text.dropLast()).map { $0 / 100 }
        } else {
            value = Double(text)
        }
        guard let value, (0...1).contains(value) else { return nil }
        return value
    }

    private static func rgb(hue: Double, saturation s: Double, lightness l: Double) -> (Double, Double, Double) {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func component(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        return (component(h + 1 / 3), component(h), component(h - 1 / 3))
    }

    var swiftUI: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

    var hexString: String {
        let bytes = [red, green, blue].map { Int(($0 * 255).rounded()) }
        var text = String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
        if alpha < 1 { text += String(format: "%02X", Int((alpha * 255).rounded())) }
        return text
    }

    var rgbString: String {
        let bytes = [red, green, blue].map { Int(($0 * 255).rounded()) }
        if alpha < 1 {
            return "rgba(\(bytes[0]), \(bytes[1]), \(bytes[2]), \(String(format: "%.2g", alpha)))"
        }
        return "rgb(\(bytes[0]), \(bytes[1]), \(bytes[2]))"
    }
}
