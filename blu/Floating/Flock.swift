import simd
import SwiftUI

/// How a floating blob looks (D37): one liquid body or a murmuration of small birds.
nonisolated enum BlobStyle: String, CaseIterable, Identifiable, Sendable {
    case liquid, flock
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .liquid: String(localized: "Liquid")
        case .flock: String(localized: "Murmuration")
        }
    }
}

/// A floating blob's window at some size: the blob and its label scale, the label text does not.
struct BlobGeometry {
    let scale: CGFloat
    var home: BlobFrame { BlobFrame(center: CGPoint(x: size.width / 2, y: 148 * scale), radius: 82 * scale) }
    var labelRect: CGRect {
        CGRect(x: size.width / 2 - 100, y: home.center.y + home.radius + 28, width: 200, height: 46)
    }
    var size: CGSize {
        CGSize(width: max(300 * scale, 230), height: (148 + 82 + 28) * scale + 46 + 26)
    }
}

/// "Murmuration": a murmuration instead of the liquid body (D37).
///
/// Every bird owns a fixed slot in a unit disk. The flock's silhouette is that disk bent by slow rotating waves
/// (stretch, fold, a density wave running through it), so the cloud keeps thickening and folding like starlings
/// at dusk. Each bird follows its slot on a slightly underdamped spring with its own wander, which gives the lag
/// and the streaks. Scattered (`spread` → 1), the slots move onto a band around `frame`, each bird leaving with
/// its own delay, and the band keeps slowly circulating.
final class Flock {
    struct Bird {
        var p: SIMD2<Double>
        var v = SIMD2<Double>(0, 0)
        /// Slot in the unit disk (cloud shape).
        var slot: SIMD2<Double>
        /// Position along the frame perimeter, 0…1, and offset across the band, -1…1.
        var rim: Double
        var band: Double
        /// 0…1: when this bird leaves for the frame during a scatter.
        var delay: Double
        /// On the frame: which small flock the bird joins (-1 = the thin line between them), and where in it.
        var cluster: Int
        var clusterOffset: Double
        var seed: Double
        /// The flock grows and thins out (D37): a bird is in it while the population is above its rank.
        var rank: Double
        var presence = 1.0
        /// Where it flies off to while it is out of the flock.
        var away: SIMD2<Double>
        /// 0 dark, 1 base, 2 light.
        var shade: Int
    }

    private(set) var birds: [Bird] = []
    /// How many birds the flock should have, so a bigger blob keeps the same density (D37). Birds beyond it
    /// fly off and are dropped once gone; new ones fade in at random slots.
    var count: Int
    /// Cloud center and radius, in the coordinates of the view that draws the flock (top-left origin).
    var center: SIMD2<Double>
    var radius: Double
    /// The rectangle the scattered flock frames.
    var frame: CGRect = .zero
    /// 0 = cloud, 1 = scattered along `frame`. Set by the owner every frame.
    var spread = 0.0

    /// How this flock moves: its own pace, folds and proportions, so no two blobs move alike.
    private struct Personality {
        var pace: Double, phase0: Double, aspect: Double
        var turn: Double, turnWobble: Double
        var stretchFreq: Double, stretchAmp: Double
        var foldK: Double, foldSpeed: Double, foldAmp: Double
        var waveK: Double, waveSpeed: Double
        var swayX: Double, swayY: Double
        /// Population: two slow waves between `popMin` and everyone.
        var popMin: Double, popF1: Double, popF2: Double
    }

    /// One of the small flocks streaming around the frame when scattered, each with its own character.
    private struct Cluster {
        var start: Double
        /// Perimeter share per second; negative runs the other way.
        var speed: Double
        var length: Double, breath: Double
        var thickness: Double
        /// Now and then the flock lifts off the edge in a plume.
        var plume: Double, plumeFreq: Double
        var churn: Double, phase: Double
    }

    private let personality: Personality
    private let clusters: [Cluster]
    private var phase = 0.0
    private var rimPhase = 0.0
    private var energy = 0.3
    private var time = 0.0
    private var rng: SplitMix

    init(count: Int, center: CGPoint, radius: Double, seed: Double) {
        self.center = SIMD2(Double(center.x), Double(center.y))
        self.radius = radius
        self.count = count
        var rng = SplitMix(seed: UInt64(seed * 1_000_000) &+ 0x9E37_79B9)
        func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * rng.next() }
        personality = Personality(
            pace: range(0.75, 1.35), phase0: range(0, 200), aspect: range(0.8, 1.25),
            turn: range(0.12, 0.34) * (rng.next() < 0.5 ? -1 : 1), turnWobble: range(0.3, 0.9),
            stretchFreq: range(0.24, 0.52), stretchAmp: range(0.14, 0.3),
            foldK: range(1.6, 3.1), foldSpeed: range(0.6, 1.4), foldAmp: range(0.7, 1.4),
            waveK: range(2.4, 4.2), waveSpeed: range(1.0, 2.3),
            swayX: range(0.18, 0.4), swayY: range(0.14, 0.33),
            popMin: range(0.3, 0.55), popF1: range(0.05, 0.11), popF2: range(0.13, 0.24))
        let clusterCount = 3 + Int(rng.next() * 3.99)
        var clusters: [Cluster] = []
        for k in 0..<clusterCount {
            clusters.append(Cluster(
                start: (Double(k) + range(-0.15, 0.15)) / Double(clusterCount),
                speed: range(0.012, 0.05) * (rng.next() < 0.3 ? -1 : 1),
                length: range(0.03, 0.065), breath: range(0.2, 0.55),
                thickness: range(11, 22),
                plume: rng.next() < 0.6 ? range(14, 42) : 0, plumeFreq: range(0.15, 0.4),
                churn: range(0.5, 1.4), phase: range(0, 2 * .pi)))
        }
        self.clusters = clusters
        self.rng = rng
        birds.reserveCapacity(count)
        for i in 0..<count {
            // Sunflower spiral, denser towards the middle (a power above the even-disk 0.5): a dark core.
            let k = Double(i) + 0.5
            let r = pow(k / Double(count), 0.62) * (0.88 + 0.12 * self.rng.next())
            birds.append(makeBird(radius: r, angle: k * 2.399_963, rim: (Double(i) + self.rng.next()) / Double(count)))
        }
    }

    /// A bird at `radius` (0…1) and `angle` in the unit disk, everything else at random.
    private func makeBird(radius r: Double, angle: Double, rim: Double) -> Bird {
        let a = angle + rng.next() * 0.3
        let slot = SIMD2(cos(a), sin(a)) * r
        let shadeRoll = rng.next()
        let line = rng.next() < 0.07
        // Offsets inside a small flock bunch up towards its middle.
        let spreadRoll = rng.next() * 2 - 1
        return Bird(p: center + slot * radius, slot: slot, rim: rim, band: rng.next() * 2 - 1, delay: rng.next(),
                    cluster: line ? -1 : Int(rng.next() * Double(clusters.count)) % clusters.count,
                    clusterOffset: spreadRoll * abs(spreadRoll).squareRoot(), seed: rng.next(),
                    rank: rng.next(), away: SIMD2(cos(a + 0.4), sin(a + 0.4)),
                    shade: shadeRoll < 0.28 ? 0 : shadeRoll < 0.82 ? 1 : 2)
    }

    /// Adds birds up to `count` (they fade in where they belong) and drops the ones past it that have flown off.
    private func matchCount() {
        while birds.count < count {
            // Same density profile as the spiral: radius = u^0.62 for an even u.
            var bird = makeBird(radius: pow(rng.next(), 0.62), angle: rng.next() * 2 * .pi, rim: rng.next())
            bird.presence = 0
            birds.append(bird)
        }
        while birds.count > count, let last = birds.last, last.presence < 0.03 { birds.removeLast() }
    }

    /// Moves every bird (and keeps the shape) by `delta`, when the flock changes windows.
    func translate(by delta: CGPoint) {
        let d = SIMD2(Double(delta.x), Double(delta.y))
        center += d
        for i in birds.indices { birds[i].p += d }
    }

    /// `energy` 0…1 (idle → working), `burst` 0…1 (addressed swell), `jitter` 0…1 (error).
    func step(dt rawDt: Double, energy target: Double, burst: Double, jitter: Double, reduceMotion: Bool) {
        let dt = min(max(rawDt, 0), 1.0 / 20)
        guard dt > 0 else { return }
        matchCount()
        energy += (target - energy) * (1 - exp(-dt * 2))
        let motion = reduceMotion ? 0.35 : 1.0
        time += dt
        let m = personality
        phase += dt * (0.35 + 0.9 * energy) * m.pace * motion
        rimPhase += dt * motion

        // Cloud deformation for this frame: shared by all birds of this flock.
        let t = phase + m.phase0
        let axisAngle = t * m.turn + m.turnWobble * sin(t * 0.11 + m.phase0)
        let axis = SIMD2(cos(axisAngle), sin(axisAngle))
        let perp = SIMD2(-axis.y, axis.x)
        let stretch = m.aspect * (1 + (m.stretchAmp + 0.12 * energy) * sin(t * m.stretchFreq) * motion)
        let fold = (0.16 + 0.1 * energy) * m.foldAmp * motion
        let wave = 0.13 * motion
        let scale = radius * (1 + 0.45 * burst)
        let sway = SIMD2(sin(t * m.swayX), cos(t * m.swayY)) * radius * 0.07 * motion

        // How many birds are in the flock now: more while working, everyone when scattered.
        let wave1: Double = sin(time * m.popF1 + m.phase0)
        let wave2: Double = sin(time * m.popF2 + m.phase0 * 1.7)
        let level: Double = 0.5 + 0.5 * (0.65 * wave1 + 0.35 * wave2)
        var population = m.popMin + (1 - m.popMin) * level + 0.25 * energy
        population += (1 - population) * spread
        let presenceRate = 1 - exp(-dt * 1.4)

        // A spring that overshoots a little; softer while flying between shapes.
        let transit = spread > 0.001 && spread < 0.999
        let stiffness = transit ? 16.0 : 34.0
        let damping = transit ? 4.6 : 7.2
        var wander = (40 + 90 * energy) * motion
        // Scattered birds hold the frame tighter.
        wander *= 1 - 0.5 * spread

        let substeps = dt > 1.0 / 90 ? 2 : 1
        let h = dt / Double(substeps)
        for i in birds.indices {
            var b = birds[i]
            // Cloud target.
            var along: Double = simd_dot(b.slot, axis) * stretch
            var across: Double = simd_dot(b.slot, perp) / stretch.squareRoot()
            let foldArg: Double = along * m.foldK + t * m.foldSpeed + 0.7
            across += fold * sin(foldArg)
            let waveArg: Double = along * m.waveK - t * m.waveSpeed
            along += wave * sin(waveArg)
            let shape: SIMD2<Double> = axis * along + perp * across
            var target: SIMD2<Double> = center + sway + shape * scale
            // Out of the flock: fly off outwards (and fade), come back when the population rises.
            let wanted: Double = i >= count ? 0 : min(max((population - b.rank) / 0.08 + 0.5, 0), 1)
            b.presence += (wanted - b.presence) * presenceRate
            if b.presence < 0.999 {
                target += b.away * ((1 - b.presence) * radius * 0.95)
            }

            // Frame target, blended in with this bird's own delay.
            if spread > 0.001 {
                let k = Self.smoothstep(b.delay * 0.45, b.delay * 0.45 + 0.55, spread)
                if k > 0 {
                    let rimTarget = rimPoint(b, time: t)
                    target = target + (rimTarget - target) * k
                }
            }

            // Each bird wanders on its own, smoothly.
            let s = b.seed * 40
            let nx: Double = sin(time * (1.3 + b.seed) + s) + 0.5 * sin(time * 2.9 + s * 1.7)
            let ny: Double = cos(time * (1.1 + b.seed * 0.7) + s * 0.6) + 0.5 * sin(time * 2.3 + s)
            var accelExtra = SIMD2(nx, ny) * wander
            if jitter > 0.001 {
                let shake = SIMD2(sin(time * 41 + s), cos(time * 37 + s * 1.3))
                accelExtra += shake * (900 * jitter)
            }
            for _ in 0..<substeps {
                let pull: SIMD2<Double> = (target - b.p) * stiffness
                let accel: SIMD2<Double> = pull - b.v * damping + accelExtra
                b.v += accel * h
                b.p += b.v * h
            }
            birds[i] = b
        }
    }

    /// A point on the band around `frame`, circulating slowly.
    private func rimPoint(_ b: Bird, time t: Double) -> SIMD2<Double> {
        let rect = frame
        let w = rect.width, h = rect.height
        let perimeter = 2 * (w + h)
        guard perimeter > 0 else { return center }
        var u: Double, bandWidth: Double, lift = 0.0
        if b.cluster < 0 || b.cluster >= clusters.count {
            u = b.rim + rimPhase * 0.015
            bandWidth = 5
        } else {
            // Each small flock keeps its own pace and direction, so they meet, overtake and pass through
            // each other; its length breathes and the birds churn inside it.
            let c = clusters[b.cluster]
            let time = rimPhase
            let head = c.start + time * c.speed + 0.025 * sin(time * 0.37 + c.phase)
            let length = c.length * (1 + 0.35 * sin(time * c.breath + c.phase))
            let churn = 0.14 * sin(time * c.churn + b.seed * 12)
            u = head + (b.clusterOffset + churn) * length
            // Thick in the middle, thin at the ends.
            let middle = 1 - 0.75 * abs(b.clusterOffset)
            bandWidth = c.thickness * middle * (0.75 + 0.25 * sin(time * 0.9 + c.phase))
            if c.plume > 0 {
                let rise = max(0, sin(time * c.plumeFreq + c.phase))
                lift = c.plume * rise * rise * rise * middle
            }
        }
        u = u.truncatingRemainder(dividingBy: 1)
        if u < 0 { u += 1 }
        let d = u * perimeter
        let point: SIMD2<Double>, normal: SIMD2<Double>
        if d < w {
            point = SIMD2(rect.minX + d, rect.minY); normal = SIMD2(0, -1)
        } else if d < w + h {
            point = SIMD2(rect.maxX, rect.minY + d - w); normal = SIMD2(1, 0)
        } else if d < 2 * w + h {
            point = SIMD2(rect.maxX - (d - w - h), rect.maxY); normal = SIMD2(0, 1)
        } else {
            point = SIMD2(rect.minX, rect.maxY - (d - 2 * w - h)); normal = SIMD2(-1, 0)
        }
        // A band just outside the frame, with a ripple running along it.
        let ripple = 4 * sin(u * 60 + t * 2.1) + 3 * sin(u * 23 - t * 1.3)
        return point + normal * (12 + bandWidth * b.band + ripple + lift)
    }

    /// Draws the birds as short streaks along their velocity, with a soft glow under a gathered cloud.
    func draw(in context: inout GraphicsContext, color: (red: Double, green: Double, blue: Double),
              tint: (red: Double, green: Double, blue: Double)?, tintAmount: Double, glow: Double) {
        let base = SIMD3(color.red, color.green, color.blue)
        if glow > 0.01 {
            let c = CGPoint(x: center.x, y: center.y)
            let r = radius * 1.9
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                         with: .radialGradient(Gradient(colors: [Self.color(base, opacity: 0.30 * glow),
                                                                 Self.color(base, opacity: 0)]),
                                               center: c, startRadius: 0, endRadius: r))
        }
        // 0–2 shades, 3 tint, 4 half faded, 5 almost gone.
        var paths = [Path(), Path(), Path(), Path(), Path(), Path()]
        for b in birds where b.presence > 0.04 {
            let speed = simd_length(b.v)
            let dir = speed > 0.01 ? b.v / speed : SIMD2(1, 0)
            let length = min(max(speed * 0.03, 1.6), 9)
            let tail = b.p - dir * length
            let index = b.presence < 0.35 ? 5 : b.presence < 0.7 ? 4
                : tint != nil && b.seed < tintAmount ? 3 : b.shade
            paths[index].move(to: CGPoint(x: tail.x, y: tail.y))
            paths[index].addLine(to: CGPoint(x: b.p.x, y: b.p.y))
        }
        let shades: [(SIMD3<Double>, Double, CGFloat)] = [
            (base * 0.55, 0.85, 1.8),
            (base, 0.95, 1.6),
            (base + (SIMD3(1, 1, 1) - base) * 0.55, 1, 1.4),
        ]
        for (index, (rgb, opacity, width)) in shades.enumerated() {
            context.stroke(paths[index], with: .color(Self.color(rgb, opacity: opacity)),
                           style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        context.stroke(paths[4], with: .color(Self.color(base, opacity: 0.5)),
                       style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
        context.stroke(paths[5], with: .color(Self.color(base, opacity: 0.2)),
                       style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        if let tint {
            context.stroke(paths[3], with: .color(Color(red: tint.red, green: tint.green, blue: tint.blue)),
                           style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
        }
    }

    private static func color(_ rgb: SIMD3<Double>, opacity: Double) -> Color {
        Color(red: min(rgb.x, 1), green: min(rgb.y, 1), blue: min(rgb.z, 1), opacity: opacity)
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Small deterministic generator, so a project's flock looks the same every launch.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}
