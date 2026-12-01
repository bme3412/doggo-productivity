import AVFoundation

/// Short dog sounds synthesized on the fly, so no audio files ship with the app. Off by default.
@MainActor
final class DogSounds {
    enum Sound: CaseIterable {
        case yip, woof

        var duration: Double {
            switch self {
            case .yip: return 0.13
            case .woof: return 0.24
            }
        }
    }

    nonisolated static let sampleRate = 44_100.0
    static let volume: Float = 0.22

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var buffers: [Sound: AVAudioPCMBuffer] = [:]
    private var stopTask: Task<Void, Never>?
    private var connected = false

    /// Samples for a sound in -1...1, with a soft attack and release so it never clicks.
    nonisolated static func samples(for sound: Sound, sampleRate: Double = sampleRate) -> [Float] {
        let count = Int(sound.duration * sampleRate)
        var output = [Float](repeating: 0, count: count)
        var phase = 0.0
        var noise: UInt32 = 0x9E37_79B9
        var filtered = 0.0
        for i in 0..<count {
            let u = Double(i) / Double(count)
            let envelope = min(1, u / 0.08) * pow(1 - u, sound == .yip ? 1.6 : 1.2)
            let value: Double
            switch sound {
            case .yip:
                // A quick upward chirp with a little brightness from the second harmonic.
                let frequency = 900 + 600 * sin(.pi * 0.5 * u)
                phase += 2 * .pi * frequency / sampleRate
                value = sin(phase) + 0.3 * sin(2 * phase)
            case .woof:
                // A low, falling bark: a buzzy tone plus filtered breath noise.
                let frequency = 260 - 100 * u
                phase += 2 * .pi * frequency / sampleRate
                noise = noise &* 1_664_525 &+ 1_013_904_223
                let white = Double(noise) / Double(UInt32.max) * 2 - 1
                filtered += 0.18 * (white - filtered)
                value = 0.7 * tanh(2.5 * sin(phase)) + 0.5 * filtered
            }
            output[i] = Float(value * envelope / 1.3)
        }
        return output
    }

    func play(_ sound: Sound) {
        guard let buffer = buffer(for: sound) else { return }
        if !connected {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            player.volume = Self.volume
            connected = true
        }
        if !engine.isRunning {
            do { try engine.start() } catch { return }
        }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        if !player.isPlaying { player.play() }
        // Let the audio hardware sleep again once the dogs go quiet.
        stopTask?.cancel()
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.player.stop()
            self.engine.stop()
        }
    }

    private func buffer(for sound: Sound) -> AVAudioPCMBuffer? {
        if let cached = buffers[sound] { return cached }
        let samples = Self.samples(for: sound)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffers[sound] = buffer
        return buffer
    }
}
