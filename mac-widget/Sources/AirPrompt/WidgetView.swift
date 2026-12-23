import SwiftUI
import AppKit

struct WidgetView: View {
    @EnvironmentObject private var store: WidgetStore
    @StateObject private var drag = WidgetDrag(target: nil, action: nil)

    // Overall widget scale. 0.8 = 20% smaller than the natural layout. Applied
    // once at the root so every icon/font shrinks uniformly.
    private static let scale: CGFloat = 0.8

    // Transparent margin INSIDE the window around the capsule, so the border
    // stroke and the animated glow have room and don't clip at the window edge
    // (otherwise the top edge + right cap of the rotating border get cut off).
    private static let inset: CGFloat = 10

    fileprivate static let capsuleSize = CGSize(width: 188, height: 52)

    var body: some View {
        let base = CGSize(width: Self.capsuleSize.width + Self.inset * 2,
                          height: Self.capsuleSize.height + Self.inset * 2)
        let scaled = CGSize(width: base.width * Self.scale, height: base.height * Self.scale)
        CompactWidgetView(store: store, drag: drag)
            .padding(Self.inset)
            .frame(width: base.width, height: base.height)
            .scaleEffect(Self.scale, anchor: .center)
            .frame(width: scaled.width, height: scaled.height)
            .background(WindowAccessor(size: scaled, drag: drag))
    }
}

// Continuous capsule strokes can leave detached lines at both ends in
// bitmap captures. Share one circular outline across the fill and both borders.
private let widgetOutline = Capsule(style: .circular)

private struct CompactWidgetView: View {
    @ObservedObject var store: WidgetStore
    let drag: WidgetDrag

    var body: some View {
        let success = store.waveformState == .success
        HStack(spacing: 9) {
            signedInContent
        }
        .padding(.vertical, 10)
        .frame(width: WidgetView.capsuleSize.width)
        .background(
            widgetOutline
                .fill(.ultraThinMaterial)
                .overlay(
                    widgetOutline
                        .stroke(success ? Color.mint.opacity(0.55) : Color.white.opacity(0.08), lineWidth: success ? 2 : 1)
                )
                .overlay(SnakeBorder(outline: widgetOutline, active: store.isProcessing))
                .shadow(color: success ? Color.mint.opacity(0.25) : .clear, radius: success ? 5 : 0)
                .animation(.easeInOut(duration: 0.35), value: success)
        )
    }

    @ViewBuilder
    private var signedInContent: some View {
        // The waveform IS the mic button. `.contentShape(Rectangle())` over a
        // slightly wider frame makes the WHOLE area clickable — otherwise SwiftUI
        // only registers taps on the thin opaque bars, so clicks kept missing.
        Button { drag.click { store.toggleRecording() } } label: {
            WaveformIcon(meter: store.meter, state: store.waveformState)
                .scaleEffect(0.8)   // slightly smaller so it matches the copy icons
                .frame(width: 38, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(store.isRecording ? "Stop recording" : (store.cleanupNotice ?? store.fallbackReason ?? "Start recording"))

        // Copy the AI-CLEANED text — clipboard with a "sparkles" (AI) badge
        // overlapping its top-right corner, so it reads as the AI copy vs the
        // plain raw-copy button (no background chip).
        Button { drag.click { store.pasteLast() } } label: {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.mint)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .offset(x: 2, y: 1)
                }
                .opacity((store.lastText.isEmpty || store.isProcessing) ? 0.4 : 1.0)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.lastText.isEmpty || store.isProcessing)
        .help("Paste AI-cleaned text")

        // Copy the RAW transcription — plain outline clipboard, no chip.
        Button { drag.click { store.pasteRaw() } } label: {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(store.lastRawText.isEmpty ? .white.opacity(0.3) : .white.opacity(0.8))
        .disabled(store.lastRawText.isEmpty)
        .help("Paste raw transcript")

        Button { drag.click { store.stopDemo() } } label: {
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
        .help("Hide widget")
    }
}

struct SnakeBorder<Outline: Shape>: View {
    let outline: Outline
    let active: Bool
    var lineWidth: CGFloat = 2.2
    var glowRadius: CGFloat = 6
    var wraps = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let segLen: Double = 0.22
    private let period: Double = 1.4
    private let stroke = Color.mint

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active || reduceMotion)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
            let phase = reduceMotion ? (wraps ? 0 : 0.5) : elapsed.truncatingRemainder(dividingBy: period) / period
            ZStack {
                segment(from: phase, length: segLen)
            }
            .opacity(active ? 1 : 0)
            .shadow(color: stroke.opacity(active ? 0.7 : 0), radius: glowRadius)
            .animation(.easeInOut(duration: 0.25), value: active)
        }
    }

    @ViewBuilder
    private func segment(from start: Double, length: Double) -> some View {
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        if wraps {
            let end = start + length
            outline.trim(from: start, to: min(end, 1)).stroke(stroke, style: style)
            if end > 1 {
                outline.trim(from: 0, to: end - 1).stroke(stroke, style: style)
            }
        } else {
            // Travel one extra segment length so the tail leaves the open
            // path before the next pass begins. Never draw two separate tips.
            let head = start * (1 + length)
            outline.trim(from: max(0, head - length), to: min(head, 1)).stroke(stroke, style: style)
        }
    }
}

enum WaveformState {
    case idle, recording, processing, success, warning

    var color: Color {
        switch self {
        case .idle: return .white
        case .recording, .processing, .success: return .mint
        case .warning: return .orange
        }
    }
}

extension WidgetStore {
    var waveformState: WaveformState {
        if isRecording { return .recording }
        if isFinalizingSpeech || isProcessing { return .processing }
        if cleanupNotice != nil { return .warning }
        return cleanGlow ? .success : .idle
    }
}

struct WaveformIcon: View {
    @ObservedObject var meter: WaveformMeter
    let state: WaveformState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let restingHeight: CGFloat = 22
    private static let restingHeights: [CGFloat] = [5, 14, restingHeight, 12, restingHeight, 12, 5]

    var body: some View {
        let ripple = state == .processing && !reduceMotion
        let glow = state == .success
        let bars = meter.levels.bars
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !ripple)) { context in
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<7, id: \.self) { i in
                    Capsule(style: .continuous)
                        .fill(state.color)
                        .frame(width: 2, height: height(i, level: bars[i], at: ripple ? context.date : nil))
                }
            }
            .frame(width: 32, height: 32)
            .animation(.easeOut(duration: 0.09), value: bars)
        }
        .compositingGroup()
        .shadow(color: .mint.opacity(glow ? 1 : 0), radius: 2)
        .shadow(color: .mint.opacity(glow ? 0.85 : 0), radius: 5)
        .animation(.easeInOut(duration: 0.22), value: state)
    }

    private func height(_ i: Int, level: Float, at date: Date?) -> CGFloat {
        if state == .recording { return 3 + 27 * CGFloat(level) }
        guard let date else { return Self.restingHeights[i] }
        // A smooth crest travels across the seven bars once every 0.9 seconds.
        let phase = date.timeIntervalSinceReferenceDate / 0.9 - Double(i) / 7
        return 14 + 9 * cos(2 * .pi * phase)
    }
}
