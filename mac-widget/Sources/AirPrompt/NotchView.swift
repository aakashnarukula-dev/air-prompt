import SwiftUI

struct NotchView: View {
    @ObservedObject var store: WidgetStore
    let layout: NotchLayout
    @StateObject private var reactions = BuddyReactions()
    private static let waveformScale: CGFloat = 0.74
    private static let buddyHeight: CGFloat = 24

    var phase: ListeningBuddy.Phase {
        switch store.waveformState {
        case .recording: return .listening
        case .processing: return .thinking
        case .success: return .celebrating
        case .idle, .warning: return .meditating
        }
    }

    private var actionLabel: String {
        if store.isFinalizingSpeech { return "Finishing dictation" }
        if phase == .thinking { return "Cleaning transcript" }
        return store.isRecording ? "Stop recording" : "Start recording"
    }

    private var status: String {
        guard phase == .meditating else { return actionLabel }
        return store.cleanupNotice ?? store.fallbackReason ?? actionLabel
    }

    var body: some View {
        let showingRim = phase == .thinking || phase == .celebrating
        HStack(spacing: 0) {
            Button {
                reactions.tap(recording: store.isRecording)
            } label: {
                ListeningBuddy(meter: store.meter, phase: phase, tap: reactions.current)
                    .frame(width: Self.buddyHeight * 64 / 56, height: Self.buddyHeight)
                    .offset(x: 3)
                    .frame(width: NotchLayout.wing, height: layout.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tap character")
            .onChange(of: store.isRecording) { _, _ in reactions.reset() }
            .onChange(of: phase) { _, next in
                if next == .celebrating { reactions.reset() }
            }
            .onDisappear { reactions.reset() }

            // Keep the entire camera region free of controls.
            Color.clear.frame(width: layout.gap, height: layout.height)

            Button { store.toggleRecording() } label: {
                WaveformIcon(meter: store.meter, state: store.waveformState)
                    .scaleEffect(Self.waveformScale)
                    .offset(x: -3)
                    .frame(width: NotchLayout.wing, height: layout.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(NotchWaveformStyle())
            .disabled(phase == .thinking)
            .accessibilityLabel(actionLabel)
            .help(status)
        }
        .padding(.bottom, showingRim ? layout.rimClearance : 0)
        .background(NotchShape().fill(.black))
        .overlay {
            if showingRim {
                NotchRim(cameraGap: layout.gap, success: phase == .celebrating)
                    .padding(.vertical, NotchLayout.rimWidth / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: layout.frame.height, alignment: .top)
        .ignoresSafeArea()
    }
}

// Keep the processing indicator legible while the button is disabled.
private struct NotchWaveformStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// Start and finish at the edges of the camera. The moving segment wraps
// between them without spending any part of its cycle behind the cutout.
struct NotchShape: Shape {
    var cameraGap: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let lip: CGFloat = 7
        let r = min(13, max(0, h - lip))
        var path = Path()
        path.move(to: CGPoint(x: (w - cameraGap) / 2, y: 0))
        path.addLine(to: .zero)
        path.addQuadCurve(to: CGPoint(x: lip, y: lip), control: CGPoint(x: lip, y: 0))
        path.addLine(to: CGPoint(x: lip, y: h - r))
        path.addQuadCurve(to: CGPoint(x: lip + r, y: h), control: CGPoint(x: lip, y: h))
        path.addLine(to: CGPoint(x: w - lip - r, y: h))
        path.addQuadCurve(to: CGPoint(x: w - lip, y: h - r), control: CGPoint(x: w - lip, y: h))
        path.addLine(to: CGPoint(x: w - lip, y: lip))
        path.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - lip, y: 0))
        path.addLine(to: CGPoint(x: (w + cameraGap) / 2, y: 0))
        if cameraGap == 0 { path.closeSubpath() }
        return path
    }
}

private struct NotchRim: View {
    let cameraGap: CGFloat
    let success: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let outline = NotchShape(cameraGap: cameraGap)
        ZStack {
            if success {
                outline
                    .stroke(Color.mint.opacity(0.85), style: .init(
                        lineWidth: NotchLayout.rimWidth, lineCap: .round, lineJoin: .round))
                    .shadow(color: .mint, radius: 2)
                    .shadow(color: .mint.opacity(0.65), radius: 5)
            } else {
                SnakeBorder(outline: outline, active: true, lineWidth: NotchLayout.rimWidth, glowRadius: 3)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: success)
    }
}
