import SwiftUI
import AppKit

struct WidgetView: View {
    @EnvironmentObject private var store: WidgetStore

    // Overall widget scale. 0.8 = 20% smaller than the natural layout. Applied
    // once at the root so every icon/font/QR shrinks uniformly; the window is
    // sized to the scaled footprint so there's no empty border.
    private static let scale: CGFloat = 0.8

    // Waveform (mic) + AI-copy chip + divider + raw-copy + close.
    private var windowSize: CGSize { CGSize(width: 210, height: 52) }

    var body: some View {
        let scaled = CGSize(width: windowSize.width * Self.scale, height: windowSize.height * Self.scale)
        CompactWidgetView(store: store)
            .frame(width: windowSize.width, height: windowSize.height, alignment: .bottom)
            .scaleEffect(Self.scale, anchor: .bottom)
            .frame(width: scaled.width, height: scaled.height, alignment: .bottom)
            .background(WindowAccessor(size: scaled))
    }
}

private struct CompactWidgetView: View {
    @ObservedObject var store: WidgetStore

    private var isReceiving: Bool {
        store.state == "receiving"
    }

    var body: some View {
        HStack(spacing: 12) {
            signedInContent
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 210)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(store.cleanGlow ? Color(red: 0.45, green: 0.85, blue: 1.0) : Color.white.opacity(0.08), lineWidth: store.cleanGlow ? 2 : 1)
                )
                .overlay(SnakeBorder(active: store.isProcessing))
                .shadow(color: store.cleanGlow ? Color(red: 0.45, green: 0.85, blue: 1.0).opacity(0.7) : .clear, radius: store.cleanGlow ? 14 : 0)
                .animation(.easeInOut(duration: 0.35), value: store.cleanGlow)
                // .background(DragRegion())  // TEMP disabled — may eat button clicks
        )
    }

    @ViewBuilder
    private var signedInContent: some View {
        // The waveform IS the mic button. `.contentShape(Rectangle())` over a
        // slightly wider frame makes the WHOLE area clickable — otherwise SwiftUI
        // only registers taps on the thin opaque bars, so clicks kept missing.
        Button { store.toggleRecording() } label: {
            WaveformIcon(
                active: store.isRecording || store.isSpeaking,
                color: store.isRecording ? Color.red : Color.white
            )
            .frame(width: 40, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(store.isRecording ? "Stop recording" : "Start recording")

        // Copy the AI-CLEANED text — clipboard with a "sparkles" (AI) badge
        // overlapping its top-right corner, on a subtle blue chip, so it clearly
        // reads as the AI copy vs the plain raw-copy button.
        Button { store.pasteLast() } label: {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(red: 0.45, green: 0.85, blue: 1.0))
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .offset(x: 2, y: 1)
                }
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(red: 0.45, green: 0.85, blue: 1.0).opacity(store.lastText.isEmpty ? 0.06 : 0.18))
                )
                .opacity(store.lastText.isEmpty ? 0.4 : 1.0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.lastText.isEmpty)
        .help("Paste AI-cleaned text")

        // Divider — clear separation between the AI copy and the raw copy.
        Rectangle()
            .fill(Color.white.opacity(0.15))
            .frame(width: 1, height: 22)

        // Copy the RAW transcription — plain outline clipboard, no chip.
        Button { store.pasteRaw() } label: {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(store.lastRawText.isEmpty ? .white.opacity(0.3) : .white.opacity(0.8))
        .disabled(store.lastRawText.isEmpty)
        .help("Paste raw transcript")

        Button { store.stopDemo() } label: {
            ZStack {
                Circle()
                    .fill(Color(red: 1.0, green: 0.37, blue: 0.36))
                    .frame(width: 16, height: 16)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PairingWidgetView: View {
    @ObservedObject var store: WidgetStore

    private var qrImage: NSImage? {
        guard !store.joinURL.isEmpty else { return nil }
        return QRCode.make(from: store.joinURL)
    }

    var body: some View {
        Group {
            if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .aspectRatio(1, contentMode: .fill)
                    .frame(width: 224, height: 224)
            } else {
                Color.white.opacity(0.06)
                    .frame(width: 224, height: 224)
                    .overlay(ProgressView().scaleEffect(1.2))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

}

private struct SnakeBorder: View {
    let active: Bool

    private let segLen: Double = 0.22
    private let period: Double = 1.4
    private let stroke = Color(red: 0.45, green: 0.85, blue: 1.0)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !active)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
            ZStack {
                segment(from: phase, length: segLen)
            }
            .opacity(active ? 1 : 0)
            .shadow(color: stroke.opacity(active ? 0.7 : 0), radius: 6)
            .animation(.easeInOut(duration: 0.25), value: active)
        }
    }

    @ViewBuilder
    private func segment(from start: Double, length: Double) -> some View {
        let end = start + length
        if end <= 1.0 {
            Capsule(style: .continuous)
                .trim(from: start, to: end)
                .stroke(stroke, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        } else {
            Capsule(style: .continuous)
                .trim(from: start, to: 1.0)
                .stroke(stroke, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            Capsule(style: .continuous)
                .trim(from: 0.0, to: end - 1.0)
                .stroke(stroke, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        }
    }
}

private struct WaveformIcon: View {
    let active: Bool
    // Bar color — white at rest, red while recording (the waveform doubles as the
    // mic/record toggle now that the separate mic icon is gone).
    var color: Color = .white

    // Heights mimic SF Symbol `waveform` silhouette: tallest in middle, tapering out.
    private let restingHeights: [CGFloat] = [5, 14, 22, 12, 22, 12, 5]
    private let barWidth: CGFloat = 2
    private let spacing: CGFloat = 2.5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<restingHeights.count, id: \.self) { i in
                    Capsule(style: .continuous)
                        .fill(color)
                        .frame(width: barWidth, height: barHeight(index: i, phase: phase))
                }
            }
            .frame(width: 32, height: 32)
            .padding(.leading, 2)
            .animation(.easeInOut(duration: 0.2), value: color)
        }
    }

    private func barHeight(index: Int, phase: TimeInterval) -> CGFloat {
        let rest = restingHeights[index]
        guard active else { return rest }
        let wave = sin(phase * 8 + Double(index) * 1.1)
        return max(4, rest + CGFloat(wave) * 8)
    }
}
