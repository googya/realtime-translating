import SwiftUI

/// The capsule HUD: waveform on the left, source + translation text on the right.
struct HUDView: View {
    @ObservedObject var state: TranslationState

    private let minTextWidth: CGFloat = 160
    private let maxTextWidth: CGFloat = 560
    private let height: CGFloat = 56
    private let cornerRadius: CGFloat = 28

    var body: some View {
        HStack(spacing: 12) {
            WaveformView(level: state.level)
                .padding(.leading, 14)

            VStack(alignment: .leading, spacing: 2) {
                Text(state.sourceText.isEmpty ? placeholder : state.sourceText)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(state.translatedText)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: minTextWidth, maxWidth: maxTextWidth, alignment: .leading)
            .padding(.trailing, 18)
            .animation(.easeInOut(duration: 0.25), value: state.sourceText)
            .animation(.easeInOut(duration: 0.25), value: state.translatedText)
        }
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.clear)
        )
    }

    private var placeholder: String {
        state.isListening ? "Listening…" : ""
    }
}
