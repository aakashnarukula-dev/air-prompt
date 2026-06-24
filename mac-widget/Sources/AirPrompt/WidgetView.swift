import SwiftUI
import AppKit

struct WidgetView: View {
    @EnvironmentObject private var store: WidgetStore

    // Overall widget scale. 0.8 = 20% smaller than the natural layout. Applied
    // once at the root so every icon/font/QR shrinks uniformly; the window is
    // sized to the scaled footprint so there's no empty border.
    private static let scale: CGFloat = 0.8

    private var windowSize: CGSize {
        if store.showQRCode {
            return CGSize(width: 260, height: 224 + 10 + 52)
        }
        return CGSize(width: 260, height: 52)
    }

    var body: some View {
        let scaled = CGSize(width: windowSize.width * Self.scale, height: windowSize.height * Self.scale)
        VStack(spacing: 10) {
            if store.showQRCode {
                PairingWidgetView(store: store)
            }
            CompactWidgetView(store: store)
        }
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
        .frame(width: 260)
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
        WaveformIcon(active: store.isSpeaking)

        Button { store.toggleRecording() } label: {
            Image(systemName: store.isRecording ? "mic.fill" : "mic")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .foregroundStyle(store.isRecording ? Color.red : .white)

        Button { store.pasteLast() } label: {
            Image(systemName: "document.on.clipboard")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .foregroundStyle(store.lastText.isEmpty ? .white.opacity(0.3) : .white)
        .disabled(store.lastText.isEmpty)

        Button { store.toggleQRCode() } label: {
            Image(systemName: "qrcode")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(store.showQRCode ? Color.white.opacity(0.18) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(store.isRecording ? Color.white.opacity(0.3) : (store.showQRCode ? Color(red: 0.45, green: 0.85, blue: 1.0) : .white))
        .disabled(store.isRecording)

        Button { store.stopDemo() } label: {
            ZStack {
                Circle()
                    .fill(Color(red: 1.0, green: 0.37, blue: 0.36))
                    .frame(width: 16, height: 16)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 28, height: 28)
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
                        .fill(Color.white)
                        .frame(width: barWidth, height: barHeight(index: i, phase: phase))
                }
            }
            .frame(width: 32, height: 32)
            .padding(.leading, 2)
        }
    }

    private func barHeight(index: Int, phase: TimeInterval) -> CGFloat {
        let rest = restingHeights[index]
        guard active else { return rest }
        let wave = sin(phase * 8 + Double(index) * 1.1)
        return max(4, rest + CGFloat(wave) * 8)
    }
}
