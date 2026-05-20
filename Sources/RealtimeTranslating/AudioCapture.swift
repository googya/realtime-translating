import AVFoundation

/// Captures microphone audio, forwards raw PCM buffers to consumers,
/// and publishes an RMS level for the waveform.
final class AudioCapture {
    /// Called on the audio thread for every input buffer.
    /// Consumers (SpeechService) should append the buffer to their request.
    var onBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    /// Called on the main thread with the latest RMS level in [0, 1].
    var onLevel: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private var isRunning = false

    func start() throws {
        guard !isRunning else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, when in
            guard let self = self else { return }
            self.onBuffer?(buffer, when)
            let level = AudioCapture.rms(of: buffer)
            DispatchQueue.main.async { self.onLevel?(level) }
        }

        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }

    private static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        if frameCount == 0 { return 0 }

        var sum: Float = 0
        for c in 0..<channelCount {
            let samples = channelData[c]
            for i in 0..<frameCount {
                let s = samples[i]
                sum += s * s
            }
        }
        let mean = sum / Float(frameCount * channelCount)
        return sqrt(mean)
    }
}
