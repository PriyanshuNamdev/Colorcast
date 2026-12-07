import Foundation

/// Smooths the screen colour adaptively: a "One Euro" filter working in Oklab. While the
/// screen is steady it smooths heavily, so frame-to-frame noise doesn't flicker the lights;
/// when the colour really moves, like a scene cut, it opens up and follows almost at once.
///
/// Tuned in simulation against the old fixed 70 ms fade: scene cuts land in ~50 ms instead
/// of ~170 ms, and flicker from screen noise drops about 3× (about 7× on the strip, which only
/// takes a colour every ~140 ms).
nonisolated struct ColorFilter {
    /// Smoothing while the screen is steady, as a cutoff frequency.
    private static let steadyCutoff = 0.2 // Hz
    /// How strongly real movement opens the filter up.
    private static let beta = 12.0
    /// Smoothing of the speed estimate itself, so noise averages out of it.
    private static let speedCutoff = 0.5 // Hz
    /// Movement slower than this (Oklab units per second) counts as noise.
    private static let noiseSpeed = 0.8

    private var value: Oklab?
    private var velocity = Oklab(l: 0, a: 0, b: 0)

    mutating func update(toward target: RGB, after dt: Double) -> RGB {
        let goal = Oklab(target)
        guard let current = value, dt > 0 else {
            value = goal
            return target
        }

        let speedBlend = Self.blend(cutoff: Self.speedCutoff, dt: dt)
        velocity.l += speedBlend * ((goal.l - current.l) / dt - velocity.l)
        velocity.a += speedBlend * ((goal.a - current.a) / dt - velocity.a)
        velocity.b += speedBlend * ((goal.b - current.b) / dt - velocity.b)
        let speed = (velocity.l * velocity.l + velocity.a * velocity.a + velocity.b * velocity.b).squareRoot()

        let blend = Self.blend(cutoff: Self.steadyCutoff + Self.beta * max(0, speed - Self.noiseSpeed), dt: dt)
        let next = Oklab(
            l: current.l + blend * (goal.l - current.l),
            a: current.a + blend * (goal.a - current.a),
            b: current.b + blend * (goal.b - current.b)
        )
        // Settle exactly once the remaining gap can't be seen, so the output stops changing.
        let gap = abs(goal.l - next.l) + abs(goal.a - next.a) + abs(goal.b - next.b)
        value = gap < 0.001 ? goal : next
        return gap < 0.001 ? target : next.rgb
    }

    /// How far to move this tick for a low-pass filter with the given cutoff.
    private static func blend(cutoff: Double, dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }
}

/// The strip's colour, in Oklab.
/// - A clearly new colour (a scene change) starts an eased blend at once: it eases out of the
///   old colour, crosses, and eases into the new one over about 0.45 s, staying bright with only
///   a slight dip in the middle. Its slow start means a single short flash barely moves it.
/// - Smaller changes follow a calm, critically damped glide.
/// - When the screen flashes (three new colours within a second), everything goes through the
///   calm glide until the screen holds a colour again, so it blends into one steady colour.
///
/// Tuned in simulation at the strip's ~11 colours a second against the previous version: a cut
/// lands in ~0.38 s instead of ~0.48 s, eases in and out instead of jumping first, and stays at
/// ~94% brightness instead of dipping to ~76%.
nonisolated struct StripGlide {
    /// How long the calm glide takes; about 90% there after twice this.
    private static let calmTime = 0.6 // seconds
    /// How long a scene-change blend takes, end to end.
    private static let blendTime = 0.45 // seconds
    /// How far brightness dips in the middle of a blend.
    private static let dipDepth = 0.06
    /// A colour this far (Oklab distance) from where the strip is heading is a scene change.
    private static let newScene = 0.12
    /// The screen counts as holding one colour while it stays within this distance.
    private static let sameColour = 0.08
    /// This many scene changes within the window means the screen is flashing.
    private static let flashingCount = 3
    private static let flashingWindow = 1.0 // seconds
    /// How long the screen has to hold a colour to stop counting as flashing.
    private static let steadyAgain = 0.3 // seconds

    private struct Blend {
        var from: Oklab
        var startVelocity: Oklab
        var to: Oklab
        /// The in-between colours are kept at least as bright as the dimmer end.
        let floor: Double
        var elapsed = 0.0

        /// Where the blend is at progress s (0 to 1), and how fast it's moving: a cubic that
        /// starts with the strip's motion at the time and ends at rest, so it eases out and in.
        func point(at s: Double, over duration: Double) -> (position: Oklab, velocity: Oklab) {
            let s2 = s * s, s3 = s2 * s
            let h00 = 2 * s3 - 3 * s2 + 1, h10 = s3 - 2 * s2 + s, h01 = 3 * s2 - 2 * s3
            let d00 = 6 * s2 - 6 * s, d10 = 3 * s2 - 4 * s + 1, d01 = 6 * s - 6 * s2
            func position(_ f: Double, _ v: Double, _ t: Double) -> Double { h00 * f + h10 * duration * v + h01 * t }
            func speed(_ f: Double, _ v: Double, _ t: Double) -> Double { (d00 * f + d10 * duration * v + d01 * t) / duration }
            return (
                Oklab(l: position(from.l, startVelocity.l, to.l), a: position(from.a, startVelocity.a, to.a), b: position(from.b, startVelocity.b, to.b)),
                Oklab(l: speed(from.l, startVelocity.l, to.l), a: speed(from.a, startVelocity.a, to.a), b: speed(from.b, startVelocity.b, to.b))
            )
        }
    }

    private var value: Oklab?
    private var velocity = Oklab.zero
    /// The colour the screen is currently holding, and for how long.
    private var holding = Oklab.zero
    private var heldFor = 0.0
    private var blend: Blend?
    private var clock = 0.0
    private var recentScenes: [Double] = []
    private var isFlashing = false

    mutating func update(toward target: RGB, after dt: Double) -> RGB {
        let goal = Oklab(target)
        guard var current = value, dt > 0 else {
            value = goal
            holding = goal
            return target
        }
        clock += dt
        if goal.distance(to: holding) > Self.sameColour {
            holding = goal
            heldFor = 0
        } else {
            heldFor += dt
        }
        if isFlashing, heldFor >= Self.steadyAgain {
            isFlashing = false
            recentScenes = []
        }

        if !isFlashing, goal.distance(to: blend?.to ?? current) > Self.newScene {
            recentScenes = recentScenes.filter { clock - $0 < Self.flashingWindow } + [clock]
            if recentScenes.count >= Self.flashingCount {
                isFlashing = true
                blend = nil
            } else {
                // Motion heading away from the new colour is dropped, so turning back from a
                // flash doesn't swing further out first.
                let toward = (goal.l - current.l) * velocity.l + (goal.a - current.a) * velocity.a + (goal.b - current.b) * velocity.b
                blend = Blend(from: current, startVelocity: toward > 0 ? velocity : .zero, to: goal, floor: min(current.rgb.peak, goal.rgb.peak))
            }
        }

        if var running = blend {
            // Follow the new colour's small movements while blending into it.
            if goal.distance(to: running.to) <= Self.sameColour { running.to = goal }
            running.elapsed += dt
            let s = min(running.elapsed / Self.blendTime, 1)
            (current, velocity) = running.point(at: s, over: Self.blendTime)
            if s >= 1 {
                blend = nil
                velocity = .zero
            } else {
                blend = running
            }
            value = current
            var output = current.rgb
            if output.peak > 0, output.peak < running.floor {
                output = output * (running.floor / output.peak)
            }
            let middle = sin(Double.pi * s)
            return output * (1 - Self.dipDepth * middle * middle)
        }

        let w = 2 / Self.calmTime
        let x = w * dt
        let decay = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
        func glide(_ y: Double, _ v: inout Double, to t: Double) -> Double {
            let change = y - t
            let push = (v + w * change) * dt
            v = (v - w * push) * decay
            return t + (change + push) * decay
        }
        current.l = glide(current.l, &velocity.l, to: goal.l)
        current.a = glide(current.a, &velocity.a, to: goal.a)
        current.b = glide(current.b, &velocity.b, to: goal.b)

        // Settle exactly once it's still and the remaining gap can't be seen.
        let speed = abs(velocity.l) + abs(velocity.a) + abs(velocity.b)
        guard current.distance(to: goal) > 0.001 || speed > 0.01 else {
            value = goal
            velocity = .zero
            return target
        }
        value = current
        return current.rgb
    }
}
