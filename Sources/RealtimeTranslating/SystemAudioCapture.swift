import AVFoundation
@preconcurrency import ScreenCaptureKit

/// Captures system audio output (everything coming out of the Mac's speakers
/// or virtual output) using ScreenCaptureKit. The mic isn't touched.
///
/// Requires macOS 13+ and the user must grant Screen & System Audio Recording
/// permission (System Settings → Privacy & Security → Screen Recording).
///
/// API mirrors `AudioCapture` so AppController can swap between them.
@available(macOS 13.0, *)
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    var onBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onSilentStartup: ((String) -> Void)?

    private var stream: SCStream?
    private let outputQueue = DispatchQueue(label: "system-audio-capture", qos: .userInitiated)
    private var isRunning = false
    private var bufferCount: Int = 0
    private var maxRMSSeen: Float = 0
    private var startTime: CFAbsoluteTime = 0
    private var silentStartupCheck: DispatchWorkItem?

    func start() async throws {
        guard !isRunning else { return }

        // Find any shareable display — we attach the audio capture to a
        // display filter (ScreenCaptureKit requires *something* to "share"
        // even when we only want audio).
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "SystemAudioCapture", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "No displays available for ScreenCaptureKit."
            ])
        }
        // Exclude our own app from the capture so we never feed our own
        // playback (if any) back in.
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let excludeApps = content.applications.filter { $0.bundleIdentifier == bundleID }
        let filter = SCContentFilter(display: display, excludingApplications: excludeApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        // We don't need video — minimize the cost.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: outputQueue)

        bufferCount = 0
        maxRMSSeen = 0
        startTime = CFAbsoluteTimeGetCurrent()

        try await stream.startCapture()
        self.stream = stream
        isRunning = true
        DebugLog.write("SystemAudioCapture: stream started")

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isRunning else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - self.startTime
            DebugLog.write("SystemAudioCapture: 1.5s elapsed — buffers=\(self.bufferCount), maxRMS=\(self.maxRMSSeen)")
            if self.bufferCount == 0 {
                self.onSilentStartup?("No system audio buffers received after \(String(format: "%.1f", elapsed))s. Check Screen Recording permission and that something is actually playing.")
            }
        }
        silentStartupCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func stop() async {
        guard isRunning, let stream = stream else { return }
        silentStartupCheck?.cancel()
        silentStartupCheck = nil
        try? await stream.stopCapture()
        self.stream = nil
        isRunning = false
        DebugLog.write("SystemAudioCapture: stream stopped after \(bufferCount) buffers (maxRMS=\(maxRMSSeen))")
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard sampleBuffer.isValid, let formatDesc = sampleBuffer.formatDescription else { return }
        guard let asbd = formatDesc.audioStreamBasicDescription else { return }

        // Build an AVAudioFormat matching the incoming buffer.
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let commonFormat: AVAudioCommonFormat = isFloat ? .pcmFormatFloat32 : .pcmFormatInt16
        guard let avFormat = AVAudioFormat(
            commonFormat: commonFormat,
            sampleRate: asbd.mSampleRate,
            channels: AVAudioChannelCount(asbd.mChannelsPerFrame),
            interleaved: (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
        ) else { return }

        // Copy sample data into an AVAudioPCMBuffer so downstream consumers
        // can treat this identically to mic input.
        let numSamples = sampleBuffer.numSamples
        guard let buf = AVAudioPCMBuffer(pcmFormat: avFormat, frameCapacity: AVAudioFrameCount(numSamples)) else { return }
        buf.frameLength = AVAudioFrameCount(numSamples)

        do {
            try sampleBuffer.withAudioBufferList { audioBufferList, _ in
                if let src = audioBufferList.unsafePointer.pointee.mBuffers.mData,
                   let dst = buf.floatChannelData?[0] {
                    let bytes = Int(audioBufferList.unsafePointer.pointee.mBuffers.mDataByteSize)
                    memcpy(dst, src, bytes)
                }
            }
        } catch {
            DebugLog.write("SystemAudioCapture: copy error \(error)")
            return
        }

        bufferCount += 1
        let level = Self.rms(of: buf)
        if level > maxRMSSeen { maxRMSSeen = level }
        if bufferCount == 1 {
            DebugLog.write("SystemAudioCapture: first buffer (frames=\(numSamples), sr=\(asbd.mSampleRate), ch=\(asbd.mChannelsPerFrame), rms=\(level))")
        }

        let when = AVAudioTime(hostTime: mach_absolute_time())
        onBuffer?(buf, when)
        DispatchQueue.main.async { self.onLevel?(level) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DebugLog.write("SystemAudioCapture: stream stopped with error \(error)")
        isRunning = false
        DispatchQueue.main.async {
            self.onSilentStartup?("System audio capture stopped: \(error.localizedDescription)")
        }
    }

    private static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        if frameCount == 0 { return 0 }
        var sum: Float = 0
        for c in 0..<channelCount {
            let samples = channelData[c]
            for i in 0..<frameCount { sum += samples[i] * samples[i] }
        }
        return sqrt(sum / Float(frameCount * channelCount))
    }
}
