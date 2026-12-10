import Foundation

/// Turns small screen frames into the colour the lights should show. Keeps a little state
/// between frames so the colour doesn't flicker between two similar-sized hues.
nonisolated struct FrameColor: Sendable {
    private static let hueBuckets = 24
    /// Darker than this reads as black, not a colour.
    private static let minLightness = 0.15
    /// Greyer than this reads as white or grey, not a colour.
    private static let minSaturation = 0.25
    /// Colour fades in as its share of the screen grows from `minShare` to `fullShare`,
    /// instead of flipping on at a threshold.
    private static let minShare = 0.02
    private static let fullShare = 0.10
    /// The current hue keeps winning until another one beats it by more than this.
    private static let stickiness = 0.8
    /// RGB LEDs render full white as a cold blue; this warms it up.
    private static let white = RGB(r: 1, g: 0.9, b: 0.78)

    private var lastBucket: Int?

    /// The colour covering most of the frame, ignoring black and grey pixels, blended with a
    /// warm white at the screen's lightness when little of the screen is colourful.
    mutating func ledColor(bgra pixels: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> RGB {
        var weights = [Double](repeating: 0, count: Self.hueBuckets)
        var sums = [RGB](repeating: .black, count: Self.hueBuckets)
        var total = RGB.black
        var colourful = 0

        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let i = row + x * 4
                let pixel = RGB(r: Double(pixels[i + 2]) / 255, g: Double(pixels[i + 1]) / 255, b: Double(pixels[i]) / 255)
                total += pixel

                let peak = pixel.peak
                let floor = min(pixel.r, pixel.g, pixel.b)
                guard peak > Self.minLightness else { continue }
                let saturation = (peak - floor) / peak
                guard saturation > Self.minSaturation else { continue }

                // Vivid pixels count for more than pale ones of the same hue.
                let bucket = Self.hueBucket(pixel, peak: peak, floor: floor)
                weights[bucket] += saturation
                sums[bucket] += pixel * saturation
                colourful += 1
            }
        }

        let count = Double(width * height)
        guard count > 0 else { return .black }
        let average = total * (1 / count)
        let lightness: Double = 0.2126 * average.r + 0.7152 * average.g + 0.0722 * average.b
        let neutral = Self.white * lightness
        let share = Double(colourful) / count
        guard share > Self.minShare else { return neutral }

        // Score each hue with its neighbours, so a colour split across two buckets still wins.
        func neighbourhood(_ i: Int) -> [Int] {
            [(i + Self.hueBuckets - 1) % Self.hueBuckets, i, (i + 1) % Self.hueBuckets]
        }
        let scores = (0..<Self.hueBuckets).map { i in neighbourhood(i).reduce(0) { $0 + weights[$1] } }
        var best = scores.indices.max { scores[$0] < scores[$1] } ?? 0
        if let lastBucket, scores[lastBucket] >= scores[best] * Self.stickiness {
            best = lastBucket
        }
        lastBucket = best

        var weight = 0.0
        var sum = RGB.black
        for i in neighbourhood(best) {
            weight += weights[i]
            sum += sums[i]
        }
        guard weight > 0 else { return neutral }

        let colour = Self.vivid(sum * (1 / weight))
        let t = Self.smoothstep((share - Self.minShare) / (Self.fullShare - Self.minShare))
        return neutral + (colour - neutral) * t
    }

    /// Screens are gamma-encoded and LEDs are linear, so decode first or mid-tones wash out
    /// toward white. Then lift to full strength, keeping some of the on-screen lightness so
    /// dark colours glow softer than bright ones.
    private static func vivid(_ color: RGB) -> RGB {
        let linear = RGB(r: pow(color.r, 2.2), g: pow(color.g, 2.2), b: pow(color.b, 2.2))
        guard linear.peak > 0 else { return .black }
        return linear * ((0.4 + 0.6 * color.peak) / linear.peak)
    }

    private static func smoothstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func hueBucket(_ c: RGB, peak: Double, floor: Double) -> Int {
        let delta = peak - floor
        var hue: Double // 0..<6
        if peak == c.r {
            hue = (c.g - c.b) / delta
            if hue < 0 { hue += 6 }
        } else if peak == c.g {
            hue = (c.b - c.r) / delta + 2
        } else {
            hue = (c.r - c.g) / delta + 4
        }
        return min(Int(hue / 6 * Double(hueBuckets)), hueBuckets - 1)
    }
}
