import AVFoundation
import Foundation

/// Microphone capture and speech playback in the GPT-Live wire format (mono PCM16, 24 kHz).
/// Separate from the short local sounds (`LocalSounds`), which never go through here.
@MainActor
protocol VoiceAudio: AnyObject {
    /// Captured microphone audio, in order, already converted to the wire format.
    var onInput: (@Sendable (Data) -> Void)? { get set }
    /// Called (on the main actor) when everything queued for playback has been played.
    var onPlaybackIdle: (() -> Void)? { get set }
    var isPlaying: Bool { get }
    func start() throws
    func stop()
    func play(_ pcm: Data)
    /// Drops everything queued for playback right now (barge-in, "замолчи").
    func flush()
}

/// AVAudioEngine with Apple's voice processing (echo cancellation), so the model does not hear itself
/// through the speakers and full-duplex conversation works without headphones.
@MainActor
final class EngineVoiceAudio: VoiceAudio {
    var onInput: (@Sendable (Data) -> Void)?
    var onPlaybackIdle: (() -> Void)?
    private(set) var isPlaying = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(standardFormatWithSampleRate: LiveProtocol.sampleRate, channels: 1)!
    private var pending = 0
    /// Bumped on flush so completions of dropped buffers are ignored.
    private var generation = 0
    private var running = false

    func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        // Don't make the user's music nearly silent while voice is on.
        input.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: true, duckingLevel: .min)
        engine.attach(player)
        try engine.connectNode(player, to: engine.mainMixerNode, format: playFormat)

        let inFormat = input.outputFormat(forBus: 0)
        let capture = CaptureConverter(from: inFormat)
        let sink = onInput
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(inFormat.sampleRate / 10), format: inFormat) { buffer, _ in
            if let data = capture.convert(buffer), !data.isEmpty { sink?(data) }
        }
        engine.prepare()
        try engine.start()
        try player.playAudio()
        running = true
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        engine.detach(player)
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        running = false
        pending = 0
        isPlaying = false
    }

    func play(_ pcm: Data) {
        guard running, let buffer = Self.floatBuffer(pcm, format: playFormat) else { return }
        pending += 1
        isPlaying = true
        let generation = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.played(generation) }
        }
        if !player.isPlaying { try? player.playAudio() }
    }

    func flush() {
        guard running else { return }
        generation += 1
        player.stop()
        try? player.playAudio()
        pending = 0
        if isPlaying {
            isPlaying = false
            onPlaybackIdle?()
        }
    }

    private func played(_ generation: Int) {
        guard generation == self.generation, pending > 0 else { return }
        pending -= 1
        if pending == 0 {
            isPlaying = false
            onPlaybackIdle?()
        }
    }

    /// PCM16 little-endian mono → float buffer for the player.
    nonisolated static func floatBuffer(_ pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        let out = buffer.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            for i in 0..<frames {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(sample) / 32768
            }
        }
        return buffer
    }
}

/// Converts microphone buffers (any rate, any channel count) to mono PCM16 at 24 kHz. Runs on the audio thread.
nonisolated final class CaptureConverter: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: LiveProtocol.sampleRate,
                                          channels: 1, interleaved: true)!

    init(from format: AVAudioFormat) {
        converter = AVAudioConverter(from: format, to: outFormat)
        converter?.downmix = true
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard let converter else { return nil }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return nil }
        return Data(bytes: out.int16ChannelData![0], count: Int(out.frameLength) * 2)
    }

    /// Whole file → wire format (used by the live test with a synthesized phrase).
    static func pcm(fromFile url: URL) throws -> Data {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)) else { return Data() }
        try file.read(into: buffer)
        return CaptureConverter(from: file.processingFormat).convert(buffer) ?? Data()
    }
}
