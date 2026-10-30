import Foundation
import Testing
@testable import blu

/// The murmuration keeps its density when the blob is resized (D37).
@MainActor
@Suite("Flock")
struct FlockTests {
    private func run(_ flock: Flock, seconds: Double) {
        for _ in 0..<Int(seconds * 60) {
            flock.step(dt: 1.0 / 60, energy: 0.3, burst: 0, jitter: 0, reduceMotion: false)
        }
    }

    @Test func birdCountFollowsBlobArea() {
        #expect(FloatingBlobsController.flockCount(scale: 1) == FloatingBlobsController.flockSize)
        #expect(FloatingBlobsController.flockCount(scale: 1.5) == 2475)
        #expect(FloatingBlobsController.flockCount(scale: 2.6) == FloatingBlobsController.maxFlockSize)
    }

    @Test func growsAtOnceAndShrinksOnceBirdsHaveFlownOff() {
        let flock = Flock(count: 400, center: .zero, radius: 60, seed: 0.42)
        flock.count = 900
        run(flock, seconds: 1 / 60)
        #expect(flock.birds.count == 900)
        // New birds fade in rather than pop up.
        #expect(flock.birds[400...].allSatisfy { $0.presence < 0.1 })

        flock.count = 300
        run(flock, seconds: 1 / 60)
        #expect(flock.birds.count > 300)
        run(flock, seconds: 4)
        #expect(flock.birds.count == 300)
    }
}
