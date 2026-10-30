import Foundation
import SwiftUI

/// What the animator needs to know about one blob for a frame.
struct BlobInput {
    var id: UUID
    var color: BlobColor
    var state: BlobState
    var addressedAt: Date?
}

/// Where a blob is on screen this frame. Hit areas and labels use the same numbers as the shader.
struct BlobFrame {
    var center: CGPoint
    var radius: CGFloat
}

/// Per-blob animation state, integrated over time. A plain (non-observed) reference type so it can be
/// mutated while a view body is evaluated without invalidating anything.
final class BlobAnimator {
    static let stride = 20
    static let maxBlobs = 12

    private struct Anim {
        var seed: Double
        var phase = 0.0
        var breathPhase = 0.0
        var driftPhase = 0.0
        var shimmerPhase = 0.0
        var ringPhase = 0.0
        var speed = 0.35
        var wobble = 0.035
        var glow = 0.35
        var shimmer = 0.0
        var ring = SIMD3<Double>(1, 1, 1)
        var ringAmount = 0.0
        var ringSoft = 0.0
        var hover = 0.0
        var driftAmp = 1.0
        var jitter = 0.0
        var color: SIMD3<Double>
        var position: CGPoint
        var radius: Double
        var state: BlobState = .idle
        var stateSince = 0.0
    }

    private var anims: [UUID: Anim] = [:]
    private var lastTime: Double?
    private(set) var frames: [UUID: BlobFrame] = [:]

    /// Advances all blobs to `time` and returns the shader parameter array.
    /// `fixedHomes` gives every blob its own home (floating mode: one blob per window, local coordinates).
    func update(time: Double, now: Date, area: CGRect, blobs: [BlobInput], reduceMotion: Bool,
                hovered: UUID?, fixedHomes: [UUID: BlobFrame]? = nil) -> [Float] {
        let dt = min(max(time - (lastTime ?? time), 0), 0.1)
        lastTime = time
        let blobs = Array(blobs.prefix(Self.maxBlobs))
        let homes = fixedHomes.map { homes in blobs.map { homes[$0.id] ?? BlobFrame(center: .zero, radius: 1) } }
            ?? Self.layout(count: blobs.count, in: area, seeds: blobs.map { Self.seed(for: $0.id) })

        var values: [Float] = []
        values.reserveCapacity(max(blobs.count, 1) * Self.stride)
        var newFrames: [UUID: BlobFrame] = [:]

        for (index, blob) in blobs.enumerated() {
            let home = homes[index]
            let rgb = blob.color.rgb
            let target = SIMD3(rgb.red, rgb.green, rgb.blue)
            var a = anims[blob.id] ?? Anim(seed: Self.seed(for: blob.id), color: target,
                                           position: home.center, radius: home.radius)
            if a.state != blob.state {
                a.state = blob.state
                a.stateSince = time
            }

            // Targets for the current state.
            let p = Self.params(for: blob.state)
            let motion = reduceMotion ? 0.3 : 1.0
            func ease(_ rate: Double) -> Double { 1 - exp(-dt * rate) }

            a.speed += (p.speed * (reduceMotion ? 0.5 : 1) - a.speed) * ease(3)
            a.wobble += (p.wobble * motion - a.wobble) * ease(4)
            a.glow += (p.glow - a.glow) * ease(4)
            a.shimmer += ((reduceMotion ? p.shimmer * 0.4 : p.shimmer) - a.shimmer) * ease(2.5)
            a.ring += (p.ring - a.ring) * ease(6)
            a.ringSoft += (p.ringSoft - a.ringSoft) * ease(6)
            a.hover += ((hovered == blob.id ? 1 : 0) - a.hover) * ease(10)
            a.driftAmp += ((reduceMotion ? 0 : 1) - a.driftAmp) * ease(2)
            a.jitter += ((blob.state == .error && !reduceMotion ? 1 : 0) - a.jitter) * ease(5)
            a.color += (target - a.color) * ease(5)
            a.position.x += (home.center.x - a.position.x) * ease(4)
            a.position.y += (home.center.y - a.position.y) * ease(4)
            a.radius += (home.radius - a.radius) * ease(4)

            // Phases are integrated, so speed changes never make the shape jump.
            a.phase += dt * a.speed
            a.breathPhase += dt * (0.55 + 0.25 * a.speed)
            a.driftPhase += dt * 0.12
            a.shimmerPhase += dt * (0.6 + 1.4 * a.shimmer)
            a.ringPhase += dt * p.ringPulseSpeed

            // Ring amount, with per-state pulses.
            var ringTarget = p.ringAmount
            switch blob.state {
            case .needsApproval: ringTarget *= 0.55 + 0.45 * sin(a.ringPhase)
            case .resultReady: ringTarget *= 0.65 + 0.35 * sin(a.ringPhase)
            case .error: ringTarget *= 0.8 + 0.2 * sin(a.ringPhase)
            default: break
            }
            a.ringAmount += (ringTarget - a.ringAmount) * ease(8)

            // Size: breathing, acknowledgement double pulse, addressed swell.
            var scale = 1 + 0.028 * motion * sin(a.breathPhase) + 0.04 * a.hover
            if blob.state == .acknowledging {
                let age = time - a.stateSince
                scale += 0.06 * (Self.bump(age, 0, 0.22) + 0.8 * Self.bump(age, 0.3, 0.52))
            }
            var spike = 0.0
            var spikeRing = 1.0
            if let addressed = blob.addressedAt {
                let age = now.timeIntervalSince(addressed)
                if age >= 0, age < 0.6 {
                    // Fast attack (~70 ms), smooth decay over 0.6 s.
                    spike = min(age / 0.07, 1) * pow(1 - age / 0.6, 2)
                }
                if age >= 0, age < 0.8 { spikeRing = age / 0.8 }
            }
            scale += 0.16 * spike * (reduceMotion ? 0.4 : 1)

            // Position: home + slow drift + error jitter.
            let s = a.seed
            var center = a.position
            let drift = 0.10 * a.radius * a.driftAmp
            center.x += drift * (sin(a.driftPhase * 1.0 + s * 6.1) + 0.4 * sin(a.driftPhase * 2.3 + s * 2.9))
            center.y += drift * 0.8 * (cos(a.driftPhase * 0.83 + s * 4.7) + 0.4 * sin(a.driftPhase * 1.9 + s))
            if a.jitter > 0.001 {
                center.x += a.jitter * 1.6 * sin(time * 41 + s * 10) * sin(time * 6.3)
                center.y += a.jitter * 1.2 * sin(time * 37 + s * 7) * sin(time * 5.1 + 1)
            }
            let radius = a.radius * scale

            anims[blob.id] = a
            newFrames[blob.id] = BlobFrame(center: center, radius: radius)

            values += [
                Float(center.x), Float(center.y), Float(radius),
                Float(a.color.x), Float(a.color.y), Float(a.color.z),
                Float(a.wobble + 0.03 * spike), Float(a.phase * 2 * .pi / 3), Float(s * 10),
                Float(a.glow + 0.6 * spike + 0.25 * a.hover),
                Float(a.ring.x), Float(a.ring.y), Float(a.ring.z),
                Float(a.ringAmount), Float(a.ringSoft),
                Float(spikeRing), Float(spike),
                Float(a.shimmer), Float(a.shimmerPhase),
                Float(a.hover),
            ]
        }

        let alive = Set(blobs.map(\.id))
        anims = anims.filter { alive.contains($0.key) }
        frames = newFrames
        if values.isEmpty { values = Array(repeating: 0, count: Self.stride) }
        return values
    }

    /// Moves a blob without animation (its window was resized around it).
    func translate(_ id: UUID, by delta: CGPoint) {
        anims[id]?.position.x += delta.x
        anims[id]?.position.y += delta.y
    }

    // MARK: State parameters

    private struct StateParams {
        var speed: Double
        var wobble: Double
        var glow: Double
        var shimmer = 0.0
        var ring = SIMD3<Double>(1, 1, 1)
        var ringAmount = 0.0
        var ringSoft = 0.0
        var ringPulseSpeed = 1.0
    }

    private static func params(for state: BlobState) -> StateParams {
        switch state {
        case .idle:
            StateParams(speed: 0.4, wobble: 0.05, glow: 0.35)
        case .addressed:
            StateParams(speed: 0.9, wobble: 0.055, glow: 0.75, ring: SIMD3(1, 1, 1), ringAmount: 0.25, ringSoft: 0.6)
        case .acknowledging:
            StateParams(speed: 0.7, wobble: 0.045, glow: 0.6)
        case .working:
            StateParams(speed: 1.5, wobble: 0.075, glow: 0.6, shimmer: 1)
        case .needsApproval:
            StateParams(speed: 0.7, wobble: 0.05, glow: 0.5, ring: SIMD3(1.0, 0.72, 0.18), ringAmount: 1.0,
                        ringSoft: 0, ringPulseSpeed: 3.4)
        case .resultReady:
            StateParams(speed: 0.45, wobble: 0.04, glow: 0.45, ring: SIMD3(1, 1, 1), ringAmount: 0.9,
                        ringSoft: 1, ringPulseSpeed: 1.5)
        case .error:
            StateParams(speed: 0.5, wobble: 0.05, glow: 0.35, ring: SIMD3(1.0, 0.25, 0.22), ringAmount: 0.9,
                        ringSoft: 0.25, ringPulseSpeed: 2.2)
        }
    }

    // MARK: Layout

    /// Home positions: one row up to 4 blobs, two staggered rows up to 8, three rows beyond.
    static func layout(count: Int, in area: CGRect, seeds: [Double]) -> [BlobFrame] {
        guard count > 0, area.width > 0, area.height > 0 else { return [] }
        let rows = count <= 4 ? 1 : count <= 8 ? 2 : 3
        var perRow = Array(repeating: count / rows, count: rows)
        for i in 0..<(count % rows) { perRow[i] += 1 }
        let maxCols = perRow.max() ?? 1
        let colW = area.width / CGFloat(maxCols)
        let rowH = area.height / CGFloat(rows)
        let radius = min(colW * 0.28, rowH * 0.33, 120)

        var result: [BlobFrame] = []
        var index = 0
        for row in 0..<rows {
            let k = perRow[row]
            let rowWidth = colW * CGFloat(k)
            let startX = area.midX - rowWidth / 2
            for i in 0..<k {
                let s = seeds[index]
                let x = startX + colW * (CGFloat(i) + 0.5) + CGFloat(sin(s * 7.3)) * colW * 0.07
                let y = area.minY + rowH * (CGFloat(row) + 0.5) + CGFloat(cos(s * 5.1)) * rowH * 0.08
                let r = radius * CGFloat(0.9 + 0.2 * s)
                result.append(BlobFrame(center: CGPoint(x: x, y: y), radius: r))
                index += 1
            }
        }
        return result
    }

    /// Stable 0…1 seed derived from the project id.
    static func seed(for id: UUID) -> Double {
        let u = id.uuid
        let v = (UInt32(u.0) << 24 | UInt32(u.5) << 16 | UInt32(u.9) << 8 | UInt32(u.15))
        return Double(v) / Double(UInt32.max)
    }

    private static func bump(_ t: Double, _ start: Double, _ end: Double) -> Double {
        guard t > start, t < end else { return 0 }
        return sin(.pi * (t - start) / (end - start))
    }
}
