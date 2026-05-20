import SwiftUI

/// Five-bar waveform driven by an external RMS level.
/// Bars use fixed weights (highest in the middle) plus per-bar jitter
/// and an attack/release envelope to feel organic instead of synthetic.
struct WaveformView: View {
    /// Latest microphone RMS in [0, 1].
    var level: Float

    private static let weights: [Float] = [0.5, 0.8, 1.0, 0.75, 0.55]
    private let barCount = 5
    private let barWidth: CGFloat = 4
    private let barGap: CGFloat = 5
    private let containerHeight: CGFloat = 32

    @State private var current: [Float] = Array(repeating: 0, count: 5)
    @State private var jitter: [Float] = Array(repeating: 0, count: 5)
    @State private var jitterClock: Date = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { _ in
            HStack(spacing: barGap) {
                ForEach(0..<barCount, id: \.self) { i in
                    Capsule()
                        .fill(barColor)
                        .frame(width: barWidth, height: barHeight(i))
                }
            }
            .frame(width: 44, height: containerHeight)
            .onChange(of: level) { _, _ in tick() }
        }
    }

    private var barColor: Color {
        Color.white.opacity(0.92)
    }

    private func tick() {
        // Resample jitter at ~12 Hz so motion is lively but not noisy.
        let now = Date()
        if now.timeIntervalSince(jitterClock) > (1.0 / 12.0) {
            jitterClock = now
            jitter = (0..<barCount).map { _ in Float.random(in: -0.04...0.04) }
        }

        // dB-based normalization so quiet speech (RMS ~0.01) still produces
        // a clearly visible deflection instead of a single pixel.
        // RMS  0.001 ≈ -60 dB → 0
        // RMS  0.01  ≈ -40 dB → 0.5
        // RMS  0.1   ≈ -20 dB → ~0.83
        // RMS  1.0   =    0 dB → 1
        let safe = max(level, 1e-4)
        let dB = 20 * log10f(safe)
        let normalized = (dB + 60) / 60
        let clamped = max(0, min(1, normalized))
        for i in 0..<barCount {
            let target = clamped * Self.weights[i] * (1 + jitter[i])
            let delta = target - current[i]
            let coef: Float = delta > 0 ? 0.40 : 0.15
            current[i] += delta * coef
        }
    }

    private func barHeight(_ i: Int) -> CGFloat {
        let h = CGFloat(max(0, min(1, current[i]))) * containerHeight
        return max(2, h)
    }
}
