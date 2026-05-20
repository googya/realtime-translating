import SwiftUI

/// Floating HUD card. Shows up to N recent translations stacked, plus a
/// "live" row at the bottom that fills as the user speaks.
struct HUDView: View {
    @ObservedObject var state: TranslationState

    private let cardWidth: CGFloat = 520
    private let rowSpacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            ForEach(state.transcript) { entry in
                TranscriptRow(entry: entry)
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
            if state.isListening || !state.sourceText.isEmpty || !state.translatedText.isEmpty {
                LiveRow(state: state)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: cardWidth, alignment: .leading)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: state.transcript)
        .animation(.easeInOut(duration: 0.18), value: state.isListening)
    }
}

// MARK: - Completed entry row

private struct TranscriptRow: View {
    let entry: TranscriptEntry

    private var isTranscribeOnly: Bool {
        entry.translation.isEmpty || entry.translation == entry.source
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                LangChip(text: shortCode(entry.sourceLanguage), tone: isTranscribeOnly ? .target : .source)
                if !isTranscribeOnly {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white.opacity(0.4))
                    LangChip(text: shortCode(entry.targetLanguage), tone: .target)
                }
                Spacer()
                Text(entry.timestamp, style: .time)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundColor(.white.opacity(0.35))
            }
            if isTranscribeOnly {
                Text(entry.source)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(3)
                    .textSelection(.enabled)
            } else {
                Text(entry.source)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(entry.translation)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
        }
    }

    private func shortCode(_ l: Language) -> String {
        switch l {
        case .en:     return "EN"
        case .zhHans: return "中"
        case .zhHant: return "繁"
        case .ja:     return "日"
        case .ko:     return "한"
        case .auto:   return "?"
        }
    }
}

// MARK: - Live (in-progress) row

private struct LiveRow: View {
    @ObservedObject var state: TranslationState
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            WaveformView(level: state.level)
                .frame(width: 44, height: 32)
                .opacity(state.isListening ? 1 : 0.3)
            VStack(alignment: .leading, spacing: 4) {
                if settings.mode == .transcribe {
                    // Transcribe-only: the original IS the primary output.
                    Text(state.sourceText.isEmpty ? placeholder : state.sourceText)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white.opacity(state.sourceText.isEmpty ? 0.4 : 1))
                        .lineLimit(4)
                } else {
                    Text(state.sourceText.isEmpty ? placeholder : state.sourceText)
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(state.sourceText.isEmpty ? 0.35 : 0.7))
                        .lineLimit(2)
                    Text(state.translatedText)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, state.transcript.isEmpty ? 0 : 8)
        .overlay(alignment: .top) {
            if !state.transcript.isEmpty {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 1)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: state.sourceText)
        .animation(.easeInOut(duration: 0.22), value: state.translatedText)
    }

    private var placeholder: String {
        state.isListening ? "Listening…" : ""
    }
}

// MARK: - Small language chip

private struct LangChip: View {
    enum Tone { case source, target }
    let text: String
    let tone: Tone

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundColor(.white.opacity(tone == .source ? 0.55 : 0.9))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(Color.white.opacity(tone == .source ? 0.08 : 0.14))
            )
    }
}
