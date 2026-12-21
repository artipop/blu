import AVFoundation
import Foundation

/// Microphone capture and speech playback in the voice providers' wire format (mono PCM16; speech at 24 kHz).
/// Separate from the short local sounds (`LocalSounds`), which never go through here.
@MainActor
protocol VoiceAudio: AnyObject {
    /// Captured microphone audio, in order, already converted to the wire format.
    var onInput: (@Sendable (Data) -> Void)? { get set }
    /// Called (on the main actor) when everything queued for playback has been played.
    var onPlaybackIdle: (() -> Void)? { get set }
    var isPlaying: Bool { get }
    /// `inputSampleRate`: what the provider takes from the microphone.
    func start(inputSampleRate: Double) throws
    func stop()
    func play(_ pcm: Data)
    /// Drops everything queued for playback right now (barge-in, "be quiet").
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
    private var tapInstalled = false

    func start(inputSampleRate: Double) throws {
        guard !running else { return }
        do {
            try startEngine(inputSampleRate: inputSampleRate)
        } catch {
            // Leave nothing half-built: a tap left on the input node crashes the next start.
            teardown()
            throw error
        }
        running = true
    }

    private func startEngine(inputSampleRate: Double) throws {
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        // Don't make the user's music nearly silent while voice is on.
        input.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: true, duckingLevel: .min)
        let inFormat = input.outputFormat(forBus: 0)
        // Voice processing needs both sides at the same sample rate. The main mixer defaults to 44.1 kHz
        // while the built-in mic runs at 48 kHz, which fails with -10875: pin the mixer to the mic's rate.
        let outChannels = max(engine.outputNode.outputFormat(forBus: 0).channelCount, 1)
        if let mixFormat = AVAudioFormat(standardFormatWithSampleRate: inFormat.sampleRate, channels: outChannels) {
            try engine.connectNode(engine.mainMixerNode, to: engine.outputNode, format: mixFormat)
        }
        engine.attach(player)
        try engine.connectNode(player, to: engine.mainMixerNode, format: playFormat)

        try input.installAudioTap(onBus: 0, bufferSize: AVAudioFrameCount(inFormat.sampleRate / 10),
                                  format: inFormat,
                                  tapProvider: Self.tapBlock(capture: CaptureConverter(from: inFormat, to: inputSampleRate),
                                                             sink: onInput))
        tapInstalled = true
        engine.prepare()
        try engine.start()
        try player.playAudio()
    }

    func stop() {
        guard running else { return }
        teardown()
    }

    private func teardown() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        player.stop()
        engine.stop()
        if player.engine != nil { engine.detach(player) }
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
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                              completionHandler: Self.playedBlock(self, generation: generation))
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

    /// Built outside the main actor: the tap runs on an audio thread, and a main-actor closure would trap there.
    nonisolated private static func tapBlock(capture: CaptureConverter,
                                             sink: (@Sendable (Data) -> Void)?)
        -> @Sendable (AVReadOnlyAudioPCMBuffer, AVAudioTime) -> Void {
        { buffer, _ in
            if let data = capture.convert(buffer), !data.isEmpty { sink?(data) }
        }
    }

    /// Also called on an audio thread: hop to the main actor explicitly.
    nonisolated private static func playedBlock(_ owner: EngineVoiceAudio,
                                                generation: Int) -> @Sendable () -> Void {
        // The owner is main-actor isolated, so it is safe to carry over; the player drops the handler once called.
        return {
            Task { @MainActor in owner.played(generation) }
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

/// Converts microphone buffers (any rate, any channel count) to mono PCM16 at the provider's rate. Runs on the audio
/// thread.
///
/// With voice processing on, a MacBook's input node delivers several channels (7 on macOS 27): the first one is
/// the processed voice, the rest are raw mics and references. Downmixing them all would smear the echo
/// cancellation away, so only the first channel is taken.
nonisolated final class CaptureConverter: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let monoFormat: AVAudioFormat?
    private let outFormat: AVAudioFormat

    init(from format: AVAudioFormat, to sampleRate: Double) {
        outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!
        if format.channelCount > 1, format.commonFormat == .pcmFormatFloat32, !format.isInterleaved {
            monoFormat = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)
        } else {
            monoFormat = nil
        }
        converter = AVAudioConverter(from: monoFormat ?? format, to: outFormat)
        converter?.downmix = true
    }

    /// A microphone tap buffer.
    func convert(_ buffer: AVReadOnlyAudioPCMBuffer) -> Data? {
        firstChannel(of: buffer).flatMap(resample)
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        firstChannel(of: buffer).flatMap(resample)
    }

    private func resample(_ source: AVAudioPCMBuffer) -> Data? {
        guard let converter else { return nil }
        let ratio = outFormat.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 32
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
            return source
        }
        guard error == nil, out.frameLength > 0 else { return nil }
        return Data(bytes: out.int16ChannelData![0], count: Int(out.frameLength) * 2)
    }

    private func firstChannel(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let monoFormat else { return buffer }
        guard let channels = buffer.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength) else { return nil }
        mono.frameLength = buffer.frameLength
        mono.floatChannelData![0].update(from: channels[0], count: Int(buffer.frameLength))
        return mono
    }

    private func firstChannel(of buffer: AVReadOnlyAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let monoFormat else { return AVAudioPCMBuffer(copying: buffer) }
        guard case .float(let samples) = buffer.channelData(0),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(buffer.frameLength))
        else { return nil }
        let count = min(samples.count, buffer.frameLength)
        guard count > 0 else { return nil }
        mono.frameLength = AVAudioFrameCount(count)
        let out = mono.floatChannelData![0]
        samples.withUnsafeBufferPointer { out.update(from: $0.baseAddress!, count: count) }
        return mono
    }

    /// Whole file → wire format (used by the live test with a synthesized phrase).
    static func pcm(fromFile url: URL, sampleRate: Double) throws -> Data {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)) else { return Data() }
        try file.read(into: buffer)
        return CaptureConverter(from: file.processingFormat, to: sampleRate).convert(buffer) ?? Data()
    }
}
