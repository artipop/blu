import AppKit

/// Short prepared samples for instant feedback, independent from the voice model's audio (spec §5).
@MainActor
enum LocalSounds {
    /// "Oop-oop": a blob heard that it was called.
    case upup

    private static var cache: [String: NSSound] = [:]

    func play() {
        let name = switch self { case .upup: "upup" }
        let sound = Self.cache[name] ?? Bundle.main.url(forResource: name, withExtension: "wav")
            .flatMap { NSSound(contentsOf: $0, byReference: true) }
        guard let sound else { return }
        Self.cache[name] = sound
        sound.stop()
        sound.play()
    }
}
