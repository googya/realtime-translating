import AVFoundation

/// Captures microphone audio, forwards raw PCM buffers to consumers,
/// and publishes an RMS level for the waveform.
final class AudioCapture {
    /// Called on the audio thread for every input buffer.
    /// Consumers (SpeechService) should append the buffer to their request.
    var onBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    /// Called on the main thread with the latest RMS level in [0, 1].
    var onLevel: ((Float) -> Void)?
    /// Called once on the main thread if the engine started but no buffer
    /// arrived within ~1.5s, OR if the input format looks invalid (zero channels).
    var onSilentStartup: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var isRunning = false
    private var bufferCount: Int = 0
    private var maxRMSSeen: Float = 0
    private var startTime: CFAbsoluteTime = 0
    private var silentStartupCheck: DispatchWorkItem?

    func start() throws {
        guard !isRunning else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)

        // Diagnostic: dump the chosen format and the system's input device info.
        DebugLog.write("AudioCapture: input format sampleRate=\(format.sampleRate) channels=\(format.channelCount)")
        if format.channelCount == 0 || format.sampleRate == 0 {
            throw NSError(
                domain: "AudioCapture", code: -2,
                userInfo: [NSLocalizedDescriptionKey:
                    "Invalid input format (sampleRate=\(format.sampleRate), channels=\(format.channelCount)). " +
                    "Likely no microphone is available or app lacks permission."]
            )
        }

        bufferCount = 0
        maxRMSSeen = 0
        startTime = CFAbsoluteTimeGetCurrent()

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, when in
            guard let self = self else { return }
            self.bufferCount += 1
            let level = AudioCapture.rms(of: buffer)
            if level > self.maxRMSSeen { self.maxRMSSeen = level }
            if self.bufferCount == 1 {
                DebugLog.write("AudioCapture: first buffer received (frameLength=\(buffer.frameLength), rms=\(level))")
            }
            self.onBuffer?(buffer, when)
            DispatchQueue.main.async { self.onLevel?(level) }
        }

        engine.prepare()
        try engine.start()
        isRunning = true
        DebugLog.write("AudioCapture: engine started")

        // After 1.5s, complain loudly if we never received a buffer or only got silence.
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isRunning else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - self.startTime
            DebugLog.write("AudioCapture: 1.5s elapsed — buffers=\(self.bufferCount), maxRMS=\(self.maxRMSSeen)")
            if self.bufferCount == 0 {
                self.onSilentStartup?("No audio buffers received from the microphone after \(String(format: "%.1f", elapsed))s. Check System Settings → Privacy & Security → Microphone.")
            } else if self.maxRMSSeen < 0.0005 {
                self.onSilentStartup?("Buffers are arriving but the microphone seems muted (max RMS=\(self.maxRMSSeen)). Check your input device + system input level.")
            }
        }
        silentStartupCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func stop() {
        guard isRunning else { return }
        silentStartupCheck?.cancel()
        silentStartupCheck = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        DebugLog.write("AudioCapture: engine stopped after \(bufferCount) buffers (maxRMS=\(maxRMSSeen))")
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
