import os

/// A colour with channels from 0 to 1.
nonisolated struct RGB: Equatable, Sendable {
    var r: Double
    var g: Double
    var b: Double

    static let black = RGB(r: 0, g: 0, b: 0)

    static func + (a: RGB, b: RGB) -> RGB { RGB(r: a.r + b.r, g: a.g + b.g, b: a.b + b.b) }
    static func - (a: RGB, b: RGB) -> RGB { RGB(r: a.r - b.r, g: a.g - b.g, b: a.b - b.b) }
    static func * (c: RGB, k: Double) -> RGB { RGB(r: c.r * k, g: c.g * k, b: c.b * k) }
    static func += (a: inout RGB, b: RGB) { a = a + b }

    var peak: Double { max(r, g, b) }

    var bytes: RGB8 { RGB8(r: Self.byte(r), g: Self.byte(g), b: Self.byte(b)) }

    private static func byte(_ value: Double) -> UInt8 {
        UInt8((min(max(value, 0), 1) * 255).rounded())
    }
}

/// A perceptual colour space (Björn Ottosson's Oklab), from linear RGB.
nonisolated struct Oklab {
    var l: Double
    var a: Double
    var b: Double

    static let zero = Oklab(l: 0, a: 0, b: 0)

    init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    init(_ c: RGB) {
        let l = cbrt(0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b)
        let m = cbrt(0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b)
        let s = cbrt(0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b)
        self.l = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        self.a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        self.b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    }

    func distance(to other: Oklab) -> Double {
        let dl = l - other.l, da = a - other.a, db = b - other.b
        return (dl * dl + da * da + db * db).squareRoot()
    }

    var rgb: RGB {
        let l = pow(self.l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(self.l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(self.l - 0.0894841775 * a - 1.2914855480 * b, 3)
        func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
        return RGB(
            r: clamp(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
            g: clamp(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
            b: clamp(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
        )
    }
}

extension Duration {
    nonisolated var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}

/// The 0–255 form the strip receives.
nonisolated struct RGB8: Equatable, Sendable {
    let r: UInt8
    let g: UInt8
    let b: UInt8
}

extension Logger {
    nonisolated static let strip = Logger(subsystem: "dev.colorcast.Colorcast", category: "strip")
    nonisolated static let capture = Logger(subsystem: "dev.colorcast.Colorcast", category: "capture")
    nonisolated static let keyboard = Logger(subsystem: "dev.colorcast.Colorcast", category: "keyboard")
}
